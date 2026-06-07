#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
CHUNK_SIZE_MB=64
WORK_DIR="backups/full"
UPLOAD=1
CHUNK_PREFIX="backup.dump.part-"

usage() {
  cat <<USAGE
Usage: bash scripts/backup/backup_full.sh [options]

Options:
  --backup-id <id>        Backup id. Default: current UTC timestamp.
  --chunk-size-mb <mb>    Chunk size in MiB. Default: 64.
  --work-dir <dir>        Local staging directory. Default: backups/full.
  --no-upload             Create local backup only, do not upload to MinIO.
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
      COALESCE(MAX(created_at)::text, '')
    FROM financial_logs;
  "
}

create_dump() {
  local service="$1"
  local env_file="$2"
  local dump_file="$3"

  load_env "$env_file"
  echo "[INFO] Creating pg_dump for $service"
  compose exec -T "$service" pg_dump \
    -U "$POSTGRES_USER" \
    -d "$POSTGRES_DB" \
    --format=custom \
    --compress=6 \
    --no-owner \
    --no-privileges \
    > "$dump_file"
  echo "[OK] Dump created: $dump_file"
}

create_manifest() {
  local manifest_file="$1"
  local shard="$2"
  local service="$3"
  local database="$4"
  local record_count="$5"
  local min_created_at="$6"
  local max_created_at="$7"
  local dump_file="$8"
  local shard_dir="$9"
  local s3_bucket="${10}"
  local s3_prefix="${11}"

  BACKUP_ID="$BACKUP_ID" \
  CHUNK_SIZE_MB="$CHUNK_SIZE_MB" \
  CHUNK_PREFIX="$CHUNK_PREFIX" \
  SHARD="$shard" \
  SERVICE="$service" \
  DATABASE="$database" \
  RECORD_COUNT="$record_count" \
  MIN_CREATED_AT="$min_created_at" \
  MAX_CREATED_AT="$max_created_at" \
  DUMP_FILE="$dump_file" \
  SHARD_DIR="$shard_dir" \
  S3_BUCKET="$s3_bucket" \
  S3_PREFIX="$s3_prefix" \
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


backup_id = os.environ["BACKUP_ID"]
chunk_prefix = os.environ["CHUNK_PREFIX"]
dump_file = Path(os.environ["DUMP_FILE"])
shard_dir = Path(os.environ["SHARD_DIR"])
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
    "backup_id": backup_id,
    "backup_type": "full",
    "created_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    "tool": "pg_dump",
    "format": "custom",
    "compression": "pg_dump --compress=6",
    "shard": os.environ["SHARD"],
    "service": os.environ["SERVICE"],
    "database": os.environ["DATABASE"],
    "record_count": int(os.environ["RECORD_COUNT"]),
    "min_created_at": os.environ["MIN_CREATED_AT"] or None,
    "max_created_at": os.environ["MAX_CREATED_AT"] or None,
    "dump_file": dump_file.name,
    "dump_size_bytes": dump_file.stat().st_size,
    "dump_sha256": sha256(dump_file),
    "chunk_size_mb": int(os.environ["CHUNK_SIZE_MB"]),
    "chunk_count": len(chunks),
    "chunks": chunks,
    "s3_bucket": os.environ["S3_BUCKET"],
    "s3_prefix": os.environ["S3_PREFIX"],
}

manifest_file.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
print(f"[OK] Manifest created: {manifest_file}")
PY
}

upload_shard_backup() {
  local shard_dir="$1"
  local s3_prefix="$2"

  local abs_shard_dir
  abs_shard_dir="$(readlink -f "$shard_dir")"

  echo "[INFO] Uploading $shard_dir to s3://$MINIO_BUCKET/$s3_prefix"
  compose run --rm -T \
    -e S3_PREFIX="$s3_prefix" \
    -v "$abs_shard_dir:/backup:ro" \
    --entrypoint /bin/sh \
    minio-init \
    -ec '
      mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
      mc cp /backup/manifest.json "local/$MINIO_BUCKET/$S3_PREFIX/manifest.json"
      for chunk in /backup/backup.dump.part-*; do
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
  local dump_file="$shard_dir/backup.dump"
  local manifest_file="$shard_dir/manifest.json"
  local s3_prefix="$shard/full/$BACKUP_ID"
  local metadata record_count min_created_at max_created_at database invalid_records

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
  IFS='|' read -r record_count min_created_at max_created_at <<< "$metadata"

  create_dump "$service" "$env_file" "$dump_file"
  bash scripts/backup/split_chunks.sh "$dump_file" "$shard_dir" "$CHUNK_SIZE_MB" "$CHUNK_PREFIX"
  create_manifest "$manifest_file" "$shard" "$service" "$database" "$record_count" "$min_created_at" "$max_created_at" "$dump_file" "$shard_dir" "$MINIO_BUCKET" "$s3_prefix"

  if [[ "$UPLOAD" -eq 1 ]]; then
    upload_shard_backup "$shard_dir" "$s3_prefix"
  else
    echo "[INFO] Upload skipped for $shard"
  fi
}

require_runtime
load_env config/minio.env

echo "[INFO] Running full backup: backup_id=$BACKUP_ID chunk_size_mb=$CHUNK_SIZE_MB upload=$UPLOAD"
bash scripts/env/check_services.sh

backup_shard "shard-1" "postgres-shard-1" "config/postgres-shard-1.env" 0
backup_shard "shard-2" "postgres-shard-2" "config/postgres-shard-2.env" 1

echo "[OK] Full backup completed: $WORK_DIR/$BACKUP_ID"
