#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

DATA_DIR="data/generated"
TRUNCATE=0
CSV_COLUMNS="transaction_id,account_id,region,amount,currency,transaction_type,status,created_at,updated_at"

usage() {
  cat <<USAGE
Usage: bash scripts/data/import_financial_logs.sh [--truncate] [data_dir]

Options:
  --truncate    Clear financial_logs on both shards before importing.
  data_dir      Directory containing financial_logs_shard_1.csv and financial_logs_shard_2.csv.
                Default: data/generated
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --truncate)
      TRUNCATE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      DATA_DIR="$1"
      shift
      ;;
  esac
done

load_env() {
  local env_file="$1"
  if [[ ! -f "$env_file" ]]; then
    echo "[ERROR] Missing env file: $env_file" >&2
    exit 1
  fi

  set -a
  # shellcheck disable=SC1090
  . "$env_file"
  set +a
}

compose() {
  docker compose "$@"
}

require_docker_compose() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

wait_for_postgres() {
  local service="$1"
  local max_attempts=30

  for attempt in $(seq 1 "$max_attempts"); do
    if compose exec -T "$service" pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1; then
      return
    fi

    echo "[INFO] Waiting for $service ($attempt/$max_attempts)"
    sleep 2
  done

  echo "[ERROR] $service is not ready after $max_attempts attempts" >&2
  exit 1
}

import_shard() {
  local service="$1"
  local env_file="$2"
  local csv_file="$3"

  if [[ ! -f "$csv_file" ]]; then
    echo "[ERROR] Missing CSV file: $csv_file" >&2
    exit 1
  fi

  load_env "$env_file"
  wait_for_postgres "$service"

  if [[ "$TRUNCATE" -eq 1 ]]; then
    echo "[INFO] Truncating financial_logs on $service"
    compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
      -c "TRUNCATE TABLE financial_logs RESTART IDENTITY;"
  fi

  echo "[INFO] Importing $csv_file into $service"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    -c "\\copy financial_logs ($CSV_COLUMNS) FROM STDIN WITH (FORMAT csv, HEADER true)" < "$csv_file"

  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    -c "ANALYZE financial_logs;" >/dev/null
  echo "[OK] Imported data into $service"
}

require_docker_compose
import_shard postgres-shard-1 config/postgres-shard-1.env "$DATA_DIR/financial_logs_shard_1.csv"
import_shard postgres-shard-2 config/postgres-shard-2.env "$DATA_DIR/financial_logs_shard_2.csv"

echo "[OK] Data import completed"
