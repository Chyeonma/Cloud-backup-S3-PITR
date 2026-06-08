#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

SCOPE="all"
INTERVAL_SECONDS=60
WAIT_SECONDS=3
SWITCH_WAL=1
ONCE=0

usage() {
  cat <<USAGE
Usage: bash scripts/backup/wal_sync_scheduler.sh [options]

Run WAL sync to MinIO on a fixed interval.

Options:
  --scope <target>        Source shard to sync: shard-1, shard-2, or all.
                          Default: all.
  --interval-seconds <n>  Seconds between WAL sync runs. Default: 60.
  --wait-seconds <n>      Seconds to wait after pg_switch_wal(). Default: 3.
  --no-switch-wal         Do not force pg_switch_wal() before syncing.
  --once                  Run one WAL sync now and exit.
  -h, --help              Show this help message.

Examples:
  bash scripts/backup/wal_sync_scheduler.sh
  bash scripts/backup/wal_sync_scheduler.sh --interval-seconds 300
  bash scripts/backup/wal_sync_scheduler.sh --once --scope shard-1
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scope)
      SCOPE="$2"
      shift 2
      ;;
    --interval-seconds)
      INTERVAL_SECONDS="$2"
      shift 2
      ;;
    --wait-seconds)
      WAIT_SECONDS="$2"
      shift 2
      ;;
    --no-switch-wal)
      SWITCH_WAL=0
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

case "$SCOPE" in
  shard-1|shard-2|all)
    ;;
  *)
    echo "[ERROR] --scope must be shard-1, shard-2, or all" >&2
    exit 1
    ;;
esac

for numeric in INTERVAL_SECONDS WAIT_SECONDS; do
  value="${!numeric}"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "[ERROR] --${numeric,,} must be a non-negative integer" >&2
    exit 1
  fi
done

if [[ "$INTERVAL_SECONDS" -le 0 ]]; then
  echo "[ERROR] --interval-seconds must be greater than 0" >&2
  exit 1
fi

require_runtime() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

services_for_scope() {
  case "$SCOPE" in
    shard-1)
      echo "postgres-shard-1 minio"
      ;;
    shard-2)
      echo "postgres-shard-2 minio"
      ;;
    all)
      echo "postgres-shard-1 postgres-shard-2 minio"
      ;;
  esac
}

run_sync() {
  local command_args
  command_args=(--scope "$SCOPE" --wait-seconds "$WAIT_SECONDS")

  if [[ "$SWITCH_WAL" -eq 1 ]]; then
    command_args+=(--switch-wal)
  fi

  echo "[INFO] Starting WAL sync: scope=$SCOPE switch_wal=$SWITCH_WAL wait_seconds=$WAIT_SECONDS"
  docker compose up -d $(services_for_scope) >/dev/null
  bash scripts/backup/sync_wal_to_minio.sh "${command_args[@]}"
  echo "[OK] WAL sync run completed"
}

require_runtime

if [[ "$ONCE" -eq 1 ]]; then
  run_sync
  exit 0
fi

echo "[INFO] WAL sync scheduler started: scope=$SCOPE interval_seconds=$INTERVAL_SECONDS switch_wal=$SWITCH_WAL"
echo "[INFO] Press Ctrl+C to stop."

while true; do
  run_sync
  echo "[INFO] Sleeping $INTERVAL_SECONDS seconds before next WAL sync"
  sleep "$INTERVAL_SECONDS"
done
