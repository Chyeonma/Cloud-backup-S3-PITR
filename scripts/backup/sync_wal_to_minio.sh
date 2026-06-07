#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

SCOPE="all"
SWITCH_WAL=0
WAIT_SECONDS=3
WAL_ROOT="wal-archive"

usage() {
  cat <<USAGE
Usage: bash scripts/backup/sync_wal_to_minio.sh [options]

Options:
  --scope <target>      Source shard to sync: shard-1, shard-2, or all.
                        Default: all.
  --switch-wal          Run pg_switch_wal() before syncing, forcing PostgreSQL
                        to finish the current WAL segment.
  --wait-seconds <n>    Seconds to wait after pg_switch_wal(). Default: 3.
  --wal-root <dir>      Local WAL archive root. Default: wal-archive.
  -h, --help            Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scope)
      SCOPE="$2"
      shift 2
      ;;
    --switch-wal)
      SWITCH_WAL=1
      shift
      ;;
    --wait-seconds)
      WAIT_SECONDS="$2"
      shift 2
      ;;
    --wal-root)
      WAL_ROOT="$2"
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

if ! [[ "$WAIT_SECONDS" =~ ^[0-9]+$ ]]; then
  echo "[ERROR] --wait-seconds must be a non-negative integer" >&2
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

require_runtime() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

resolve_services() {
  case "$SCOPE" in
    shard-1)
      echo "shard-1:postgres-shard-1:config/postgres-shard-1.env"
      ;;
    shard-2)
      echo "shard-2:postgres-shard-2:config/postgres-shard-2.env"
      ;;
    all)
      echo "shard-1:postgres-shard-1:config/postgres-shard-1.env shard-2:postgres-shard-2:config/postgres-shard-2.env"
      ;;
    *)
      echo "[ERROR] --scope must be shard-1, shard-2, or all" >&2
      exit 1
      ;;
  esac
}

switch_wal() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  echo "[INFO] Switching WAL on $service"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    -At -c "SELECT pg_switch_wal();" >/dev/null
}

sync_one() {
  local shard="$1"
  local wal_dir="$WAL_ROOT/$shard"
  local abs_wal_dir
  local s3_prefix="$shard/wal"

  mkdir -p "$wal_dir"
  abs_wal_dir="$(readlink -f "$wal_dir")"

  echo "[INFO] Syncing WAL files: $wal_dir -> s3://$MINIO_BUCKET/$s3_prefix"
  compose run --rm -T \
    -e S3_PREFIX="$s3_prefix" \
    -v "$abs_wal_dir:/wal:ro" \
    --entrypoint /bin/sh \
    minio-init \
    -ec '
      mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
      mc mb --ignore-existing "local/$MINIO_BUCKET" >/dev/null
      mc mirror /wal/ "local/$MINIO_BUCKET/$S3_PREFIX/"
      mc ls "local/$MINIO_BUCKET/$S3_PREFIX/" >/dev/null || true
    '
  echo "[OK] WAL sync completed for $shard"
}

require_runtime
load_env config/minio.env

read -r -a targets <<< "$(resolve_services)"

if [[ "$SWITCH_WAL" -eq 1 ]]; then
  for target in "${targets[@]}"; do
    IFS=':' read -r _ service env_file <<< "$target"
    switch_wal "$service" "$env_file"
  done

  if [[ "$WAIT_SECONDS" -gt 0 ]]; then
    echo "[INFO] Waiting $WAIT_SECONDS seconds for archive_command"
    sleep "$WAIT_SECONDS"
  fi
fi

for target in "${targets[@]}"; do
  IFS=':' read -r shard _ _ <<< "$target"
  sync_one "$shard"
done

echo "[OK] WAL sync to MinIO completed"
