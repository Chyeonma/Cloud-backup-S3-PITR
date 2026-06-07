#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
CHUNK_SIZE_MB=64
WORK_DIR="backups/base"
UPLOAD=1
CHUNK_PREFIX="base_backup.tar.gz.part-"
ARCHIVE_FILE="base_backup.tar.gz"

usage() {
  cat <<USAGE
Usage: bash scripts/backup/backup_base.sh [options]

Options:
  --backup-id <id>        Base backup id. Default: current UTC timestamp.
  --chunk-size-mb <mb>    Chunk size in MiB. Default: 64.
  --work-dir <dir>        Local staging directory. Default: backups/base.
  --no-upload             Create local base backup only, do not upload to MinIO.
  -h, --help              Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id)
      BACKUP_ID="$2"
      shift 2
      ;;
    --chunk-size-mb)
      CHUNK_SIZE_MB="$2"
      shift 2
      ;;
    --work-dir)
      WORK_DIR="$2"
      shift 2
      ;;
    --no-upload)
      UPLOAD=0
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
  require_command sha256sum
  require_command split

  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

query_shard_metadata() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -F '|' -c "
    SELECT
      COUNT(*),
      COALESCE(MIN(created_at)::text, ''),
      COALESCE(MAX(created_at)::text, ''),
      pg_walfile_name(pg_current_wal_lsn()),
      current_setting('server_version'),
      current_setting('archive_mode'),
      current_setting('archive_timeout')
    FROM financial_logs;
  "
}

create_physical_base_backup() {
  local source_service="$1"
  local env_file="$2"
  local shard_dir="$3"
  local abs_shard_dir

  load_env "$env_file"
  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Creating physical base backup from $source_service"
  compose run --rm -T --no-deps \
    -e SOURCE_HOST="$source_service" \
    -e PGPASSWORD="$POSTGRES_PASSWORD" \
    -e POSTGRES_USER="$POSTGRES_USER" \
    -e ARCHIVE_FILE="$ARCHIVE_FILE" \
    -v "$abs_shard_dir:/backup" \
    --entrypoint /bin/sh \
    postgres-tools \
    -ec '
      rm -rf /backup/base "/backup/$ARCHIVE_FILE"
      mkdir -p /backup/base
      pg_basebackup \
        -h "$SOURCE_HOST" \
        -p 5432 \
        -U "$POSTGRES_USER" \
        -D /backup/base \
        -Fp \
        -X stream \
        -c fast \
        --manifest-checksums=SHA256 \
        --progress
      pg_verifybackup /backup/base
      tar -C /backup/base -czf "/backup/$ARCHIVE_FILE" .
    '
  echo "[OK] Physical base backup archived: $shard_dir/$ARCHIVE_FILE"
}

create_manifest() {
  local manifest_file="$1"
  local shard="$2"
  local service="$3"
  local database="$4"
  local record_count="$5"
  local min_created_at="$6"
  local max_created_at="$7"
  local current_wal_file="$8"
  local server_version="$9"
  local archive_mode="${10}"
  local archive_timeout="${11}"
  local archive_file="${12}"
  local shard_dir="${13}"
  local s3_bucket="${14}"
  local s3_prefix="${15}"

  BACKUP_ID="$BACKUP_ID" \
  CHUNK_SIZE_MB="$CHUNK_SIZE_MB" \
  CHUNK_PREFIX="$CHUNK_PREFIX" \
  SHARD="$shard" \
  SERVICE="$service" \
  DATABASE="$database" \
  RECORD_COUNT="$record_count" \
  MIN_CREATED_AT="$min_created_at" \
  MAX_CREATED_AT="$max_created_at" \
  CURRENT_WAL_FILE="$current_wal_file" \
  SERVER_VERSION="$server_version" \
  ARCHIVE_MODE="$archive_mode" \
  ARCHIVE_TIMEOUT="$archive_timeout" \
  ARCHIVE_FILE="$archive_file" \
  SHARD_DIR="$shard_dir" \
  S3_BUCKET="$s3_bucket" \
  S3_PREFIX="$s3_prefix" \
  WAL_S3_PREFIX="$shard/wal" \
  MANIFEST_FILE="$manifest_file" \
  python3 - <<'PY'
import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path


def sha256(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


chunk_prefix = os.environ["CHUNK_PREFIX"]
shard_dir = Path(os.environ["SHARD_DIR"])
archive_file = shard_dir / os.environ["ARCHIVE_FILE"]
manifest_file = Path(os.environ["MANIFEST_FILE"])

chunks = []
for path in sorted(shard_dir.glob(f"{chunk_prefix}*")):
    chunks.append(
        {
            "name": path.name,
            "size_bytes": path.stat().st_size,
            "checksum_sha256": sha256(path),
        }
    )

manifest = {
    "backup_id": os.environ["BACKUP_ID"],
    "backup_type": "physical_base",
    "created_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    "tool": "pg_basebackup",
    "format": "plain_directory_tar_gz",
    "wal_method": "stream",
    "verify_tool": "pg_verifybackup",
    "shard": os.environ["SHARD"],
    "service": os.environ["SERVICE"],
    "database": os.environ["DATABASE"],
    "record_count": int(os.environ["RECORD_COUNT"]),
    "min_created_at": os.environ["MIN_CREATED_AT"] or None,
    "max_created_at": os.environ["MAX_CREATED_AT"] or None,
    "current_wal_file": os.environ["CURRENT_WAL_FILE"],
    "server_version": os.environ["SERVER_VERSION"],
    "archive_mode": os.environ["ARCHIVE_MODE"],
    "archive_timeout": os.environ["ARCHIVE_TIMEOUT"],
    "archive_file": archive_file.name,
    "archive_size_bytes": archive_file.stat().st_size,
    "archive_sha256": sha256(archive_file),
    "chunk_size_mb": int(os.environ["CHUNK_SIZE_MB"]),
    "chunk_count": len(chunks),
    "chunks": chunks,
    "s3_bucket": os.environ["S3_BUCKET"],
    "s3_prefix": os.environ["S3_PREFIX"],
    "wal_s3_prefix": os.environ["WAL_S3_PREFIX"],
}

manifest_file.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
print(f"[OK] Manifest created: {manifest_file}")
PY
}

upload_shard_base_backup() {
  local shard_dir="$1"
  local s3_prefix="$2"
  local abs_shard_dir

  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Uploading $shard_dir to s3://$MINIO_BUCKET/$s3_prefix"
  compose run --rm -T \
    -e S3_PREFIX="$s3_prefix" \
    -e CHUNK_PREFIX="$CHUNK_PREFIX" \
    -v "$abs_shard_dir:/backup:ro" \
    --entrypoint /bin/sh \
    minio-init \
    -ec '
      mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
      mc mb --ignore-existing "local/$MINIO_BUCKET" >/dev/null
      mc cp /backup/manifest.json "local/$MINIO_BUCKET/$S3_PREFIX/manifest.json"
      for chunk in /backup/${CHUNK_PREFIX}*; do
        [ -f "$chunk" ] || continue
        mc cp "$chunk" "local/$MINIO_BUCKET/$S3_PREFIX/$(basename "$chunk")"
      done
      mc ls --recursive "local/$MINIO_BUCKET/$S3_PREFIX"
    '
}

backup_shard() {
  local shard="$1"
  local service="$2"
  local env_file="$3"
  local expected_mod="$4"
  local backup_root="$WORK_DIR/$BACKUP_ID"
  local shard_dir="$backup_root/$shard"
  local manifest_file="$shard_dir/manifest.json"
  local archive_file="$shard_dir/$ARCHIVE_FILE"
  local s3_prefix="$shard/base/$BACKUP_ID"
  local metadata record_count min_created_at max_created_at current_wal_file server_version archive_mode archive_timeout database invalid_records

  mkdir -p "$shard_dir"
  load_env "$env_file"
  database="$POSTGRES_DB"

  echo "[INFO] Validating shard rule for $shard"
  invalid_records="$(compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "SELECT COUNT(*) FROM financial_logs WHERE account_id % 2 <> $expected_mod;")"
  if [[ "$invalid_records" != "0" ]]; then
    echo "[ERROR] $shard has $invalid_records records in the wrong shard" >&2
    exit 1
  fi

  metadata="$(query_shard_metadata "$service" "$env_file")"
  IFS='|' read -r record_count min_created_at max_created_at current_wal_file server_version archive_mode archive_timeout <<< "$metadata"

  if [[ "$archive_mode" == "off" ]]; then
    echo "[ERROR] $service has archive_mode=off. Restart it with the PITR docker-compose settings first." >&2
    exit 1
  fi

  create_physical_base_backup "$service" "$env_file" "$shard_dir"
  bash scripts/backup/split_chunks.sh "$archive_file" "$shard_dir" "$CHUNK_SIZE_MB" "$CHUNK_PREFIX"
  create_manifest "$manifest_file" "$shard" "$service" "$database" "$record_count" "$min_created_at" "$max_created_at" "$current_wal_file" "$server_version" "$archive_mode" "$archive_timeout" "$ARCHIVE_FILE" "$shard_dir" "$MINIO_BUCKET" "$s3_prefix"

  if [[ "$UPLOAD" -eq 1 ]]; then
    upload_shard_base_backup "$shard_dir" "$s3_prefix"
  else
    echo "[INFO] Upload skipped for $shard"
  fi
}

require_runtime
load_env config/minio.env

echo "[INFO] Running physical base backup: backup_id=$BACKUP_ID chunk_size_mb=$CHUNK_SIZE_MB upload=$UPLOAD"
bash scripts/env/check_services.sh

backup_shard "shard-1" "postgres-shard-1" "config/postgres-shard-1.env" 0
backup_shard "shard-2" "postgres-shard-2" "config/postgres-shard-2.env" 1

if [[ "$UPLOAD" -eq 1 ]]; then
  bash scripts/backup/sync_wal_to_minio.sh --scope all
fi

echo "[OK] Physical base backup completed: $WORK_DIR/$BACKUP_ID"
