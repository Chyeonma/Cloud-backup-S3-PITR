#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

SCHEMA_FILE="database/schema.sql"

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

require_schema_file() {
  if [[ ! -f "$SCHEMA_FILE" ]]; then
    echo "[ERROR] Missing schema file: $SCHEMA_FILE" >&2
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

run_schema() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  wait_for_postgres "$service"
  echo "[INFO] Initializing schema on $service"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" < "$SCHEMA_FILE"
  echo "[OK] Schema initialized on $service"
}

require_docker_compose
require_schema_file
run_schema postgres-shard-1 config/postgres-shard-1.env
run_schema postgres-shard-2 config/postgres-shard-2.env

echo "[OK] Schema initialization completed"
