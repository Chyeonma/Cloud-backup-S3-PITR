#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BATCH_RECORDS=1000
INTERVAL_SECONDS=10
MAX_BATCHES=0
OUTPUT_ROOT="data/stream"
RUN_ID="stream-$(date -u +%Y-%m-%dT%H-%M-%SZ)"
SEED="$(date -u +%s)"
INITIAL_CREATED_AT="2026-01-01T00:00:00+00:00"
CHECK_EACH_BATCH=0

usage() {
  cat <<USAGE
Usage: bash scripts/data/continuous_ingest.sh [options]

Continuously generate Financial_Logs batches and append them into the source
database shards.

Options:
  --batch-records <n>       Records generated per batch. Default: 1000.
  --interval-seconds <n>    Seconds to sleep between batches. Default: 10.
  --max-batches <n>         Stop after N batches. Default: 0, meaning forever.
  --output-root <dir>       Root directory for generated batch CSV files.
                             Default: data/stream.
  --run-id <id>             Run id used under output-root. Default: timestamp.
  --seed <n>                Base random seed. Each batch uses seed+n.
                             Default: current Unix timestamp.
  --initial-created-at <ts> Timestamp used when source shards are empty.
                             Default: 2026-01-01T00:00:00+00:00.
  --check-each-batch        Run scripts/data/check_shards.sh after each import.
  -h, --help                Show this help message.

Examples:
  bash scripts/data/continuous_ingest.sh --batch-records 500 --interval-seconds 5
  bash scripts/data/continuous_ingest.sh --batch-records 10 --max-batches 3 --check-each-batch
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --batch-records)
      BATCH_RECORDS="$2"
      shift 2
      ;;
    --interval-seconds)
      INTERVAL_SECONDS="$2"
      shift 2
      ;;
    --max-batches)
      MAX_BATCHES="$2"
      shift 2
      ;;
    --output-root)
      OUTPUT_ROOT="$2"
      shift 2
      ;;
    --run-id)
      RUN_ID="$2"
      shift 2
      ;;
    --seed)
      SEED="$2"
      shift 2
      ;;
    --initial-created-at)
      INITIAL_CREATED_AT="$2"
      shift 2
      ;;
    --check-each-batch)
      CHECK_EACH_BATCH=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

for numeric in BATCH_RECORDS INTERVAL_SECONDS MAX_BATCHES SEED; do
  value="${!numeric}"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "[ERROR] --${numeric,,} must be a non-negative integer" >&2
    exit 1
  fi
done

if [[ "$BATCH_RECORDS" -le 0 ]]; then
  echo "[ERROR] --batch-records must be greater than 0" >&2
  exit 1
fi

compose() {
  docker compose "$@"
}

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

require_runtime() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "[ERROR] python3 is required." >&2
    exit 1
  fi
}

query_max_created_at() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "
    SELECT COALESCE(MAX(created_at)::text, '') FROM financial_logs;
  "
}

next_created_at() {
  local max_1 max_2
  max_1="$(query_max_created_at postgres-shard-1 config/postgres-shard-1.env)"
  max_2="$(query_max_created_at postgres-shard-2 config/postgres-shard-2.env)"

  MAX_1="$max_1" \
  MAX_2="$max_2" \
  INITIAL_CREATED_AT="$INITIAL_CREATED_AT" \
  python3 - <<'PY'
import os
from datetime import datetime, timedelta, timezone


def parse_dt(value):
    value = value.strip()
    if not value:
        return None
    return datetime.fromisoformat(value.replace(" ", "T").replace("Z", "+00:00")).astimezone(timezone.utc)


values = [parse_dt(os.environ["MAX_1"]), parse_dt(os.environ["MAX_2"])]
values = [value for value in values if value is not None]
if values:
    start = max(values) + timedelta(seconds=1)
else:
    start = parse_dt(os.environ["INITIAL_CREATED_AT"])
    if start is None:
        raise SystemExit("[ERROR] Invalid INITIAL_CREATED_AT")

print(start.isoformat(timespec="seconds"))
PY
}

run_batch() {
  local batch="$1"
  local batch_seed="$2"
  local batch_label batch_dir start_created_at

  batch_label="$(printf "batch-%06d" "$batch")"
  batch_dir="$OUTPUT_ROOT/$RUN_ID/$batch_label"
  start_created_at="$(next_created_at)"

  echo "[INFO] Generating $batch_label records=$BATCH_RECORDS seed=$batch_seed start_created_at=$start_created_at"
  python3 scripts/data/generate_financial_logs.py \
    --record-count "$BATCH_RECORDS" \
    --output-dir "$batch_dir" \
    --seed "$batch_seed" \
    --start-created-at "$start_created_at" \
    --progress-interval "$BATCH_RECORDS"

  echo "[INFO] Importing $batch_label into source shards"
  bash scripts/data/import_financial_logs.sh "$batch_dir"

  if [[ "$CHECK_EACH_BATCH" -eq 1 ]]; then
    bash scripts/data/check_shards.sh
  fi

  echo "[OK] Imported $batch_label"
}

require_runtime
bash scripts/env/check_services.sh

mkdir -p "$OUTPUT_ROOT/$RUN_ID"

echo "[INFO] Starting continuous ingest: run_id=$RUN_ID batch_records=$BATCH_RECORDS interval_seconds=$INTERVAL_SECONDS max_batches=$MAX_BATCHES"
echo "[INFO] Press Ctrl+C to stop."

batch=1
while true; do
  run_batch "$batch" "$((SEED + batch - 1))"

  if [[ "$MAX_BATCHES" -gt 0 && "$batch" -ge "$MAX_BATCHES" ]]; then
    echo "[OK] Reached max batches: $MAX_BATCHES"
    break
  fi

  batch="$((batch + 1))"
  echo "[INFO] Sleeping $INTERVAL_SECONDS seconds before next batch"
  sleep "$INTERVAL_SECONDS"
done
