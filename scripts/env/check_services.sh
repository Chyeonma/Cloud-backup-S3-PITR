#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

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

require_docker_compose() {
  if ! docker compose version >/dev/null 2>&1; then
    echo "[ERROR] Docker Compose is not available." >&2
    exit 1
  fi
}

require_running_service() {
  local service="$1"
  if compose ps --status running --services | grep -qx "$service"; then
    echo "[OK] $service is running"
    return
  fi

  echo "[ERROR] $service is not running" >&2
  exit 1
}

check_postgres() {
  local service="$1"
  local env_file="$2"

  load_env "$env_file"
  compose exec -T "$service" pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null
  echo "[OK] $service accepts PostgreSQL connections"
}

check_minio_bucket() {
  load_env config/minio.env
  compose run --rm --entrypoint /bin/sh minio-init -c \
    'mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null && mc ls "local/$MINIO_BUCKET" >/dev/null'
  echo "[OK] MinIO bucket exists: $MINIO_BUCKET"
}

require_docker_compose

require_running_service postgres-shard-1
require_running_service postgres-shard-2
require_running_service minio

check_postgres postgres-shard-1 config/postgres-shard-1.env
check_postgres postgres-shard-2 config/postgres-shard-2.env
check_minio_bucket

echo "[OK] Environment check completed"
