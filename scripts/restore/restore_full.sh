#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID=""
WORK_DIR="restore-work/full"
KEEP_WORK=1

usage() {
  cat <<USAGE
Usage: bash scripts/restore/restore_full.sh --backup-id <id> [options]

Options:
  --backup-id <id>   Backup id to restore, for example 2026-05-28T05-44-48Z.
  --work-dir <dir>   Local restore staging directory. Default: restore-work/full.
  --clean-work       Remove existing local restore work directory for this backup id before downloading.
  -h, --help         Show this help message.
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
    --clean-work)
      KEEP_WORK=0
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

require_command() {
  local command_name="$1"
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "[ERROR] Missing required command: $command_name" >&2
    exit 1
  fi
}

require_runtime() {
  require_command docker
  require_command python3

  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

wait_for_postgres() {
  local service="$1"
  local max_attempts=30

  for attempt in $(seq 1 "$max_attempts"); do
    if compose exec -T "$service" pg_isready -U "$POSTGRES_USER" >/dev/null 2>&1; then
      return
    fi

    echo "[INFO] Waiting for $service ($attempt/$max_attempts)"
    sleep 2
  done

  echo "[ERROR] $service is not ready after $max_attempts attempts" >&2
  exit 1
}

download_shard_backup() {
  local shard="$1"
  local shard_dir="$2"
  local s3_prefix="$shard/full/$BACKUP_ID"
  local abs_shard_dir

  mkdir -p "$shard_dir"
  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Downloading s3://$MINIO_BUCKET/$s3_prefix"
  compose run --rm -T \
    -e S3_PREFIX="$s3_prefix" \
    -v "$abs_shard_dir:/restore" \
    --entrypoint /bin/sh \
    minio-init \
    -ec '
      mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
      mc cp --recursive "local/$MINIO_BUCKET/$S3_PREFIX/" /restore/
      ls -lh /restore
    '
}

verify_and_recompose() {
  local shard_dir="$1"

  SHARD_DIR="$shard_dir" python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path


def sha256(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


shard_dir = Path(os.environ["SHARD_DIR"])
manifest_path = shard_dir / "manifest.json"
if not manifest_path.exists():
    raise SystemExit(f"[ERROR] Missing manifest: {manifest_path}")

manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
dump_path = shard_dir / manifest["dump_file"]

with dump_path.open("wb") as out:
    for chunk in manifest["chunks"]:
        chunk_path = shard_dir / chunk["name"]
        if not chunk_path.exists():
            raise SystemExit(f"[ERROR] Missing chunk: {chunk_path}")
        actual = sha256(chunk_path)
        if actual != chunk["checksum_sha256"]:
            raise SystemExit(
                f"[ERROR] Chunk checksum mismatch: {chunk_path.name} expected={chunk['checksum_sha256']} actual={actual}"
            )
        with chunk_path.open("rb") as f:
            for block in iter(lambda: f.read(1024 * 1024), b""):
                out.write(block)

actual_dump = sha256(dump_path)
if actual_dump != manifest["dump_sha256"]:
    raise SystemExit(
        f"[ERROR] Dump checksum mismatch: expected={manifest['dump_sha256']} actual={actual_dump}"
    )

print(f"[OK] Verified chunks and recomposed dump: {dump_path}")
PY
}

ensure_restore_database() {
  local service="$1"
  local exists

  exists="$(compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres -At -c "SELECT 1 FROM pg_database WHERE datname = '$POSTGRES_DB';")"
  if [[ "$exists" != "1" ]]; then
    echo "[INFO] Creating restore database $POSTGRES_DB on $service"
    compose exec -T "$service" createdb -U "$POSTGRES_USER" "$POSTGRES_DB"
  fi
}

reset_restore_database() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  wait_for_postgres "$service"
  ensure_restore_database "$service"

  echo "[INFO] Resetting restore database on $service"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" <<'SQL'
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
GRANT ALL ON SCHEMA public TO postgres;
GRANT ALL ON SCHEMA public TO public;
SQL
}

restore_shard() {
  local shard="$1"
  local service="$2"
  local env_file="$3"
  local shard_dir="$4"
  local dump_file="$shard_dir/backup.dump"

  load_env "$env_file"
  echo "[INFO] Restoring $shard into $service"
  compose exec -T "$service" pg_restore \
    -U "$POSTGRES_USER" \
    -d "$POSTGRES_DB" \
    --no-owner \
    --no-privileges \
    --exit-on-error \
    < "$dump_file"
  echo "[OK] Restored $shard into $service"
}

restore_one() {
  local shard="$1"
  local service="$2"
  local env_file="$3"
  local shard_dir="$WORK_DIR/$BACKUP_ID/$shard"

  download_shard_backup "$shard" "$shard_dir"
  verify_and_recompose "$shard_dir"
  reset_restore_database "$service" "$env_file"
  restore_shard "$shard" "$service" "$env_file" "$shard_dir"
}

require_runtime
load_env config/minio.env

if [[ "$KEEP_WORK" -eq 0 ]]; then
  rm -rf "$WORK_DIR/$BACKUP_ID"
fi

echo "[INFO] Starting full restore: backup_id=$BACKUP_ID"
compose up -d postgres-restore-shard-1 postgres-restore-shard-2 minio

restore_one "shard-1" "postgres-restore-shard-1" "config/postgres-restore-shard-1.env"
restore_one "shard-2" "postgres-restore-shard-2" "config/postgres-restore-shard-2.env"

echo "[OK] Full restore completed: $WORK_DIR/$BACKUP_ID"
