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

check_shard() {
  local service="$1"
  local env_file="$2"
  local expected_mod="$3"
  local result total invalid min_created_at max_created_at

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
  echo "expected_account_id_mod=$expected_mod"
  echo "total_records=$total"
  echo "invalid_records=$invalid"
  echo "min_created_at=${min_created_at:-NULL}"
  echo "max_created_at=${max_created_at:-NULL}"

  if [[ "$invalid" != "0" ]]; then
    echo "[ERROR] $service contains $invalid records in the wrong shard" >&2
    return 1
  fi

  echo "[OK] $service shard rule is valid"
}

require_docker_compose

check_shard postgres-shard-1 config/postgres-shard-1.env 0
check_shard postgres-shard-2 config/postgres-shard-2.env 1

echo "[OK] Shard validation completed"
