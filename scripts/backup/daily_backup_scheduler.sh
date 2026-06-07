#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

TIMEZONE="Asia/Ho_Chi_Minh"
BACKUP_ID_PREFIX="daily-base"
CHUNK_SIZE_MB=64
RUN_IMMEDIATELY=0
ONCE=0

usage() {
  cat <<USAGE
Usage: bash scripts/backup/daily_backup_scheduler.sh [options]

Run a physical base backup automatically at 00:00 every day.

Options:
  --timezone <tz>          Timezone used to calculate midnight.
                           Default: Asia/Ho_Chi_Minh.
  --backup-id-prefix <p>   Prefix for generated backup ids.
                           Default: daily-base.
  --chunk-size-mb <mb>     Chunk size passed to backup_base.sh. Default: 64.
  --run-immediately        Run one backup now, then continue waiting for
                           the next midnight.
  --once                   Run one backup now and exit.
  -h, --help               Show this help message.

Examples:
  bash scripts/backup/daily_backup_scheduler.sh
  bash scripts/backup/daily_backup_scheduler.sh --run-immediately
  bash scripts/backup/daily_backup_scheduler.sh --once --backup-id-prefix test-base
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --timezone)
      TIMEZONE="$2"
      shift 2
      ;;
    --backup-id-prefix)
      BACKUP_ID_PREFIX="$2"
      shift 2
      ;;
    --chunk-size-mb)
      CHUNK_SIZE_MB="$2"
      shift 2
      ;;
    --run-immediately)
      RUN_IMMEDIATELY=1
      shift
      ;;
    --once)
      ONCE=1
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

if ! [[ "$CHUNK_SIZE_MB" =~ ^[0-9]+$ ]] || [[ "$CHUNK_SIZE_MB" -le 0 ]]; then
  echo "[ERROR] --chunk-size-mb must be a positive integer" >&2
  exit 1
fi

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

backup_id_now() {
  TZ="$TIMEZONE" date +"$BACKUP_ID_PREFIX-%Y-%m-%dT%H-%M-%S%z"
}

seconds_until_next_midnight() {
  TIMEZONE="$TIMEZONE" python3 - <<'PY'
import os
from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo


tz = ZoneInfo(os.environ["TIMEZONE"])
now = datetime.now(tz)
tomorrow = now.date() + timedelta(days=1)
next_midnight = datetime.combine(tomorrow, time.min, tzinfo=tz)
print(max(1, int((next_midnight - now).total_seconds())))
PY
}

human_next_midnight() {
  TIMEZONE="$TIMEZONE" python3 - <<'PY'
import os
from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo


tz = ZoneInfo(os.environ["TIMEZONE"])
now = datetime.now(tz)
tomorrow = now.date() + timedelta(days=1)
next_midnight = datetime.combine(tomorrow, time.min, tzinfo=tz)
print(next_midnight.isoformat(timespec="seconds"))
PY
}

run_backup() {
  local backup_id
  backup_id="$(backup_id_now)"

  echo "[INFO] Starting scheduled physical base backup: backup_id=$backup_id timezone=$TIMEZONE"
  docker compose up -d postgres-shard-1 postgres-shard-2 minio >/dev/null
  bash scripts/backup/backup_base.sh --backup-id "$backup_id" --chunk-size-mb "$CHUNK_SIZE_MB"
  echo "[OK] Scheduled physical base backup completed: backup_id=$backup_id"
}

require_runtime

if [[ "$ONCE" -eq 1 ]]; then
  run_backup
  exit 0
fi

echo "[INFO] Daily backup scheduler started: timezone=$TIMEZONE chunk_size_mb=$CHUNK_SIZE_MB"
echo "[INFO] Press Ctrl+C to stop."

if [[ "$RUN_IMMEDIATELY" -eq 1 ]]; then
  run_backup
fi

while true; do
  sleep_seconds="$(seconds_until_next_midnight)"
  next_midnight="$(human_next_midnight)"
  echo "[INFO] Next backup at $next_midnight ($sleep_seconds seconds)"
  sleep "$sleep_seconds"
  run_backup
done
