#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

SCOPE="all"
MODE="crash"

usage() {
  cat <<USAGE
Usage: bash scripts/experiments/simulate_db_failure.sh [options]

Options:
  --scope <target>   Target source shard to fail: shard-1, shard-2, or all.
                     Default: all.
  --mode <mode>      Failure mode: crash or stop.
                     crash = docker compose kill -s SIGKILL
                     stop  = docker compose stop
                     Default: crash.
  -h, --help         Show this help message.

Examples:
  bash scripts/experiments/simulate_db_failure.sh --scope shard-1 --mode crash
  bash scripts/experiments/simulate_db_failure.sh --scope all --mode stop
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scope)
      SCOPE="$2"
      shift 2
      ;;
    --mode)
      MODE="$2"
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

case "$MODE" in
  crash|stop)
    ;;
  *)
    echo "[ERROR] --mode must be crash or stop" >&2
    exit 1
    ;;
esac

compose() {
  docker compose "$@"
}

require_docker_compose() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

resolve_services() {
  case "$SCOPE" in
    shard-1)
      echo "postgres-shard-1"
      ;;
    shard-2)
      echo "postgres-shard-2"
      ;;
    all)
      echo "postgres-shard-1 postgres-shard-2"
      ;;
    *)
      echo "[ERROR] --scope must be shard-1, shard-2, or all" >&2
      exit 1
      ;;
  esac
}

is_running() {
  local service="$1"
  compose ps --status running --services | grep -qx "$service"
}

fail_service() {
  local service="$1"

  if ! is_running "$service"; then
    echo "[INFO] $service is not running; skipping"
    return
  fi

  case "$MODE" in
    crash)
      echo "[INFO] Crashing $service with SIGKILL"
      compose kill -s SIGKILL "$service" >/dev/null
      ;;
    stop)
      echo "[INFO] Stopping $service gracefully"
      compose stop "$service" >/dev/null
      ;;
  esac
}

require_docker_compose

read -r -a services <<< "$(resolve_services)"

echo "[INFO] Simulating database failure: scope=$SCOPE mode=$MODE"
for service in "${services[@]}"; do
  fail_service "$service"
done

echo "[INFO] Source shard status after failure simulation:"
compose ps postgres-shard-1 postgres-shard-2

cat <<'NOTE'
[OK] Failure simulation completed.

Next steps for a PITR experiment:
  1. Do not start the failed source shards automatically while choosing a restore target.
  2. Pick a recovery target timestamp.
  3. Restore into the restore shards or another isolated PostgreSQL target.
  4. Validate restored data before switching traffic or replacing the failed source.
NOTE
