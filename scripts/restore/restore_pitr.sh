#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID=""
TARGET_TIME=""
WORK_DIR="restore-work/pitr"
WAL_RESTORE_ROOT="wal-restore"
KEEP_WORK=1

usage() {
  cat <<USAGE
Usage: bash scripts/restore/restore_pitr.sh --backup-id <id> --target-time <timestamp> [options]

Options:
  --backup-id <id>        Physical base backup id.
  --target-time <time>    PostgreSQL recovery_target_time, for example
                          "2026-06-06 12:30:00+00".
  --work-dir <dir>        Local restore staging directory. Default: restore-work/pitr.
  --wal-restore-root <d>  Local WAL restore root mounted into restore shards.
                          Default: wal-restore.
  --clean-work            Remove existing local restore work directory for this backup id.
  -h, --help              Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id)
      BACKUP_ID="$2"
      shift 2
      ;;
    --target-time)
      TARGET_TIME="$2"
      shift 2
      ;;
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    --wal-restore-root)
      WAL_RESTORE_ROOT="$2"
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

if [[ -z "$TARGET_TIME" ]]; then
  echo "[ERROR] --target-time is required" >&2
  usage >&2
  exit 1
fi

if [[ "$TARGET_TIME" == *"'"* ]]; then
  echo "[ERROR] --target-time must not contain a single quote" >&2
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
  local env_file="$2"
  local max_attempts=60

  load_env "$env_file"
  for attempt in $(seq 1 "$max_attempts"); do
    if compose exec -T "$service" pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1; then
      return
    fi

    echo "[INFO] Waiting for $service after PITR ($attempt/$max_attempts)"
    sleep 2
  done

  echo "[ERROR] $service is not ready after PITR" >&2
  compose logs --tail=80 "$service" >&2 || true
  exit 1
}

download_base_backup() {
  local shard="$1"
  local shard_dir="$2"
  local s3_prefix="$shard/base/$BACKUP_ID"
  local abs_shard_dir

  mkdir -p "$shard_dir"
  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Downloading base backup: s3://$MINIO_BUCKET/$s3_prefix"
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

download_wal_archive() {
  local shard="$1"
  local wal_dir="$WAL_RESTORE_ROOT/$shard"
  local abs_wal_dir
  local s3_prefix="$shard/wal"

  rm -rf "$wal_dir"
  mkdir -p "$wal_dir"
  abs_wal_dir="$(readlink -f "$wal_dir")"

  echo "[INFO] Downloading WAL archive: s3://$MINIO_BUCKET/$s3_prefix"
  compose run --rm -T \
    -e S3_PREFIX="$s3_prefix" \
    -v "$abs_wal_dir:/wal" \
    --entrypoint /bin/sh \
    minio-init \
    -ec '
      mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
      mc cp --recursive "local/$MINIO_BUCKET/$S3_PREFIX/" /wal/
      ls -lh /wal | tail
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
if manifest.get("backup_type") != "physical_base":
    raise SystemExit(f"[ERROR] Not a physical base backup manifest: {manifest_path}")

archive_path = shard_dir / manifest["archive_file"]
with archive_path.open("wb") as out:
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

actual_archive = sha256(archive_path)
if actual_archive != manifest["archive_sha256"]:
    raise SystemExit(
        f"[ERROR] Base archive checksum mismatch: expected={manifest['archive_sha256']} actual={actual_archive}"
    )

print(f"[OK] Verified chunks and recomposed base archive: {archive_path}")
PY
}

stop_restore_service() {
  local service="$1"

  echo "[INFO] Stopping $service before physical restore"
  compose stop "$service" >/dev/null || true
}

prepare_restore_pgdata() {
  local service="$1"
  local shard_dir="$2"
  local abs_shard_dir

  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Preparing PGDATA for $service"
  compose run --rm -T --no-deps \
    -e TARGET_TIME="$TARGET_TIME" \
    -v "$abs_shard_dir:/base:ro" \
    --entrypoint /bin/sh \
    "$service" \
    -ec '
      find "$PGDATA" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
      tar -xzf /base/base_backup.tar.gz -C "$PGDATA"
      rm -f "$PGDATA/postmaster.pid" "$PGDATA/standby.signal"
      rm -f "$PGDATA/backup_label.old"
      touch "$PGDATA/recovery.signal"
      cat >> "$PGDATA/postgresql.auto.conf" <<EOF
restore_command = '\''cp /wal-restore/%f %p'\''
recovery_target_time = '\''$TARGET_TIME'\''
recovery_target_inclusive = on
recovery_target_action = '\''promote'\''
EOF
      chown -R postgres:postgres "$PGDATA"
      chmod 700 "$PGDATA"
    '
}

query_restore_stats() {
  local service="$1"
  local env_file="$2"
  local expected_mod="$3"

  load_env "$env_file"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -F '|' -c "
    SELECT
      COUNT(*),
      COUNT(*) FILTER (WHERE account_id % 2 <> $expected_mod),
      COALESCE(MIN(created_at)::text, ''),
      COALESCE(MAX(created_at)::text, ''),
      pg_is_in_recovery()::text
    FROM financial_logs;
  "
}

restore_one() {
  local shard="$1"
  local service="$2"
  local env_file="$3"
  local expected_mod="$4"
  local shard_dir="$WORK_DIR/$BACKUP_ID/$shard"
  local stats total invalid min_created_at max_created_at in_recovery

  download_base_backup "$shard" "$shard_dir"
  verify_and_recompose "$shard_dir"
  download_wal_archive "$shard"
  stop_restore_service "$service"
  prepare_restore_pgdata "$service" "$shard_dir"

  echo "[INFO] Starting $service for PITR replay"
  compose up -d "$service" >/dev/null
  wait_for_postgres "$service" "$env_file"

  stats="$(query_restore_stats "$service" "$env_file" "$expected_mod")"
  IFS='|' read -r total invalid min_created_at max_created_at in_recovery <<< "$stats"

  echo "service=$service"
  echo "backup_id=$BACKUP_ID"
  echo "target_time=$TARGET_TIME"
  echo "total_records=$total"
  echo "invalid_records=$invalid"
  echo "min_created_at=${min_created_at:-NULL}"
  echo "max_created_at=${max_created_at:-NULL}"
  echo "pg_is_in_recovery=$in_recovery"

  if [[ "$invalid" != "0" ]]; then
    echo "[ERROR] $service contains $invalid records in the wrong shard after PITR" >&2
    exit 1
  fi

  echo "[OK] PITR restore completed for $service"
}

require_runtime
load_env config/minio.env

if [[ "$KEEP_WORK" -eq 0 ]]; then
  rm -rf "$WORK_DIR/$BACKUP_ID"
fi

mkdir -p "$WAL_RESTORE_ROOT/shard-1" "$WAL_RESTORE_ROOT/shard-2"

echo "[INFO] Starting PITR restore: backup_id=$BACKUP_ID target_time=$TARGET_TIME"
compose up -d minio >/dev/null

restore_one "shard-1" "postgres-restore-shard-1" "config/postgres-restore-shard-1.env" 0
restore_one "shard-2" "postgres-restore-shard-2" "config/postgres-restore-shard-2.env" 1

echo "[OK] PITR restore completed for all restore shards"
