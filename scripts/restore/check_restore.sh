#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID=""
WORK_DIR="restore-work/full"

usage() {
  cat <<USAGE
Usage: bash scripts/restore/check_restore.sh --backup-id <id> [--work-dir <dir>]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id)
      BACKUP_ID="$2"
      shift 2
      ;;
    --work-dir)
      WORK_DIR="$2"
      shift 2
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

if [[ -z "$BACKUP_ID" ]]; then
  echo "[ERROR] --backup-id is required" >&2
  usage >&2
  exit 1
fi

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

manifest_value() {
  local manifest_file="$1"
  local key="$2"
  python3 - "$manifest_file" "$key" <<'PY'
import json
import sys
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
value = manifest[sys.argv[2]]
print("" if value is None else value)
PY
}

check_one() {
  local shard="$1"
  local service="$2"
  local env_file="$3"
  local expected_mod="$4"
  local manifest_file="$WORK_DIR/$BACKUP_ID/$shard/manifest.json"
  local expected_count expected_min expected_max result total invalid min_created_at max_created_at

  if [[ ! -f "$manifest_file" ]]; then
    echo "[ERROR] Missing manifest file: $manifest_file" >&2
    exit 1
  fi

  expected_count="$(manifest_value "$manifest_file" record_count)"
  expected_min="$(manifest_value "$manifest_file" min_created_at)"
  expected_max="$(manifest_value "$manifest_file" max_created_at)"

  load_env "$env_file"
  result="$(compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -F '|' -c "
    SELECT
      COUNT(*),
      COUNT(*) FILTER (WHERE account_id % 2 <> $expected_mod),
      COALESCE(MIN(created_at)::text, ''),
      COALESCE(MAX(created_at)::text, '')
    FROM financial_logs;
  ")"

  IFS='|' read -r total invalid min_created_at max_created_at <<< "$result"

  echo "service=$service"
  echo "backup_id=$BACKUP_ID"
  echo "expected_records=$expected_count"
  echo "actual_records=$total"
  echo "invalid_records=$invalid"
  echo "expected_min_created_at=$expected_min"
  echo "actual_min_created_at=$min_created_at"
  echo "expected_max_created_at=$expected_max"
  echo "actual_max_created_at=$max_created_at"

  if [[ "$total" != "$expected_count" ]]; then
    echo "[ERROR] Record count mismatch on $service" >&2
    exit 1
  fi
  if [[ "$invalid" != "0" ]]; then
    echo "[ERROR] $service contains $invalid records in the wrong shard" >&2
    exit 1
  fi
  if [[ "$min_created_at" != "$expected_min" ]]; then
    echo "[ERROR] min_created_at mismatch on $service" >&2
    exit 1
  fi
  if [[ "$max_created_at" != "$expected_max" ]]; then
    echo "[ERROR] max_created_at mismatch on $service" >&2
    exit 1
  fi

  echo "[OK] Restore validation passed for $service"
}

check_one "shard-1" "postgres-restore-shard-1" "config/postgres-restore-shard-1.env" 0
check_one "shard-2" "postgres-restore-shard-2" "config/postgres-restore-shard-2.env" 1

echo "[OK] Restore validation completed"
