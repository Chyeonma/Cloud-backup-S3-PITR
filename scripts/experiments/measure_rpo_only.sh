#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

EXPERIMENT_ID="$(date -u +rpo-only-%Y-%m-%dT%H-%M-%SZ)"
REPORT_FILE=""
SOURCE_STATS_FILE=""
CAPTURE_SOURCE=0

usage() {
  cat <<USAGE
Usage: bash scripts/experiments/measure_rpo_only.sh [options]

Measure RPO from source shard stats and current restore shards only.
This script does not create backups, append data, crash services, or restore data.

Options:
  --experiment-id <id>       Measurement id. Default: current UTC timestamp.
  --report-file <file>       Optional Markdown report output path.
  --capture-source           Save current source shard stats and exit.
  --source-stats-file <file> Read/write source stats snapshot file.
  -h, --help                 Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --experiment-id)
      EXPERIMENT_ID="$2"
      shift 2
      ;;
    --report-file)
      REPORT_FILE="$2"
      shift 2
      ;;
    --capture-source)
      CAPTURE_SOURCE=1
      shift
      ;;
    --source-stats-file)
      SOURCE_STATS_FILE="$2"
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
  if ! command -v python3 >/dev/null 2>&1; then
    echo "[ERROR] python3 is required." >&2
    exit 1
  fi
}

query_stats() {
  local service="$1"
  local env_file="$2"
  local expected_mod="$3"
  local table_exists

  load_env "$env_file"
  table_exists="$(compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -c "SELECT to_regclass('public.financial_logs') IS NOT NULL;")"
  if [[ "$table_exists" != "t" ]]; then
    echo "[ERROR] $service does not contain public.financial_logs. Restore data before measuring RPO only." >&2
    exit 1
  fi

  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -F '|' -c "
    SELECT
      COUNT(*),
      COUNT(*) FILTER (WHERE account_id % 2 <> $expected_mod),
      COALESCE(MIN(created_at)::text, ''),
      COALESCE(MAX(created_at)::text, '')
    FROM financial_logs;
  "
}

write_source_stats_file() {
  local file="$1"
  local source_s1="$2"
  local source_s2="$3"

  SOURCE_S1="$source_s1" \
  SOURCE_S2="$source_s2" \
  EXPERIMENT_ID="$EXPERIMENT_ID" \
  SOURCE_STATS_FILE="$file" \
  python3 - <<'PY'
import json
import os
from datetime import datetime, timezone
from pathlib import Path


path = Path(os.environ["SOURCE_STATS_FILE"])
path.parent.mkdir(parents=True, exist_ok=True)
payload = {
    "experiment_id": os.environ["EXPERIMENT_ID"],
    "captured_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    "source_shard_1": os.environ["SOURCE_S1"],
    "source_shard_2": os.environ["SOURCE_S2"],
}
path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
print(path)
PY
}

read_source_stats_file() {
  local file="$1"
  local key="$2"

  python3 - "$file" "$key" <<'PY'
import json
import sys
from pathlib import Path


path = Path(sys.argv[1])
key = sys.argv[2]
if not path.exists():
    raise SystemExit(f"[ERROR] Missing source stats file: {path}")
payload = json.loads(path.read_text(encoding="utf-8"))
print(payload[key])
PY
}

measure_rpo() {
  local source_s1="$1"
  local source_s2="$2"
  local restore_s1="$3"
  local restore_s2="$4"

  SOURCE_S1="$source_s1" \
  SOURCE_S2="$source_s2" \
  RESTORE_S1="$restore_s1" \
  RESTORE_S2="$restore_s2" \
  EXPERIMENT_ID="$EXPERIMENT_ID" \
  REPORT_FILE="$REPORT_FILE" \
  SOURCE_STATS_FILE="$SOURCE_STATS_FILE" \
  python3 - <<'PY'
import os
from datetime import datetime, timezone
from pathlib import Path


def parse_stats(value):
    total, invalid, min_created, max_created = value.split("|")
    return {
        "total": int(total),
        "invalid": int(invalid),
        "min_created_at": min_created,
        "max_created_at": max_created,
    }


def parse_dt(value):
    value = value.strip()
    if not value:
        return None
    return datetime.fromisoformat(value.replace(" ", "T")).astimezone(timezone.utc)


def fmt_dt(value):
    return value.isoformat(timespec="seconds") if value else "NULL"


def fmt_duration(seconds):
    seconds = max(0, int(seconds))
    hours, rem = divmod(seconds, 3600)
    minutes, secs = divmod(rem, 60)
    return f"{hours}h {minutes}m {secs}s"


source_s1 = parse_stats(os.environ["SOURCE_S1"])
source_s2 = parse_stats(os.environ["SOURCE_S2"])
restore_s1 = parse_stats(os.environ["RESTORE_S1"])
restore_s2 = parse_stats(os.environ["RESTORE_S2"])

source_total = source_s1["total"] + source_s2["total"]
restore_total = restore_s1["total"] + restore_s2["total"]
lost_records = source_total - restore_total

source_times = [
    parse_dt(source_s1["max_created_at"]),
    parse_dt(source_s2["max_created_at"]),
]
restore_times = [
    parse_dt(restore_s1["max_created_at"]),
    parse_dt(restore_s2["max_created_at"]),
]
source_times = [value for value in source_times if value is not None]
restore_times = [value for value in restore_times if value is not None]

source_latest = max(source_times) if source_times else None
restore_latest = max(restore_times) if restore_times else None

if source_latest and restore_latest:
    raw_gap_seconds = int((source_latest - restore_latest).total_seconds())
    logical_rpo_seconds = max(0, raw_gap_seconds)
else:
    raw_gap_seconds = None
    logical_rpo_seconds = None

lines = [
    f"experiment_id={os.environ['EXPERIMENT_ID']}",
    f"source_records={source_total}",
    f"restored_records={restore_total}",
    f"lost_records={lost_records}",
    f"source_latest_data={fmt_dt(source_latest)}",
    f"restore_latest_data={fmt_dt(restore_latest)}",
]

if logical_rpo_seconds is None:
    lines.extend(
        [
            "logical_rpo_seconds=NULL",
            "logical_rpo_human=NULL",
        ]
    )
else:
    lines.extend(
        [
            f"logical_rpo_seconds={logical_rpo_seconds}",
            f"logical_rpo_human={fmt_duration(logical_rpo_seconds)}",
        ]
    )

lines.extend(
    [
        f"source_shard_1_invalid_records={source_s1['invalid']}",
        f"source_shard_2_invalid_records={source_s2['invalid']}",
        f"restore_shard_1_invalid_records={restore_s1['invalid']}",
        f"restore_shard_2_invalid_records={restore_s2['invalid']}",
    ]
)

print("\n".join(lines))

report_file = os.environ["REPORT_FILE"].strip()
if report_file:
    source_stats_file = os.environ["SOURCE_STATS_FILE"].strip()
    source_mode = "source-stats-file" if source_stats_file else "current-source-shards"
    report = f"""# RPO Measurement Only

## 1. Scope

```text
experiment_id={os.environ["EXPERIMENT_ID"]}
mode={source_mode}
source_stats_file={source_stats_file or "NULL"}
```

This report compares source shard stats with the current restore shards.
It does not run backup, restore, crash simulation, or data generation.

## 2. Source shards

```text
postgres-shard-1:
  total_records={source_s1["total"]}
  invalid_records={source_s1["invalid"]}
  min_created_at={source_s1["min_created_at"] or "NULL"}
  max_created_at={source_s1["max_created_at"] or "NULL"}

postgres-shard-2:
  total_records={source_s2["total"]}
  invalid_records={source_s2["invalid"]}
  min_created_at={source_s2["min_created_at"] or "NULL"}
  max_created_at={source_s2["max_created_at"] or "NULL"}

source_records={source_total}
source_latest_data={fmt_dt(source_latest)}
```

## 3. Restore shards

```text
postgres-restore-shard-1:
  total_records={restore_s1["total"]}
  invalid_records={restore_s1["invalid"]}
  min_created_at={restore_s1["min_created_at"] or "NULL"}
  max_created_at={restore_s1["max_created_at"] or "NULL"}

postgres-restore-shard-2:
  total_records={restore_s2["total"]}
  invalid_records={restore_s2["invalid"]}
  min_created_at={restore_s2["min_created_at"] or "NULL"}
  max_created_at={restore_s2["max_created_at"] or "NULL"}

restored_records={restore_total}
restore_latest_data={fmt_dt(restore_latest)}
```

## 4. RPO result

```text
Lost records = source_records - restored_records
Lost records = {source_total} - {restore_total}
Lost records = {lost_records}
```

```text
Logical RPO seconds = {"NULL" if logical_rpo_seconds is None else logical_rpo_seconds}
Logical RPO human = {"NULL" if logical_rpo_seconds is None else fmt_duration(logical_rpo_seconds)}
```

If `lost_records` is negative, the restore shards currently contain more records
than the source shards, so the two sides are not in a normal disaster-recovery
comparison state.
"""
    path = Path(report_file)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(report, encoding="utf-8")
    print(f"report_file={path}")
PY
}

require_runtime

if [[ "$CAPTURE_SOURCE" -eq 1 && -z "$SOURCE_STATS_FILE" ]]; then
  SOURCE_STATS_FILE="reports/${EXPERIMENT_ID}_source_stats.json"
fi

if [[ "$CAPTURE_SOURCE" -eq 1 ]]; then
  echo "[INFO] Capturing source shard stats: experiment_id=$EXPERIMENT_ID"
  source_1="$(query_stats postgres-shard-1 config/postgres-shard-1.env 0)"
  source_2="$(query_stats postgres-shard-2 config/postgres-shard-2.env 1)"
  source_stats_path="$(write_source_stats_file "$SOURCE_STATS_FILE" "$source_1" "$source_2")"
  echo "[OK] Source stats captured: $source_stats_path"
  exit 0
fi

echo "[INFO] Measuring RPO only: experiment_id=$EXPERIMENT_ID"

if [[ -n "$SOURCE_STATS_FILE" ]]; then
  source_1="$(read_source_stats_file "$SOURCE_STATS_FILE" source_shard_1)"
  source_2="$(read_source_stats_file "$SOURCE_STATS_FILE" source_shard_2)"
else
  source_1="$(query_stats postgres-shard-1 config/postgres-shard-1.env 0)"
  source_2="$(query_stats postgres-shard-2 config/postgres-shard-2.env 1)"
fi

restore_1="$(query_stats postgres-restore-shard-1 config/postgres-restore-shard-1.env 0)"
restore_2="$(query_stats postgres-restore-shard-2 config/postgres-restore-shard-2.env 1)"

measure_rpo "$source_1" "$source_2" "$restore_1" "$restore_2"

echo "[OK] RPO-only measurement completed"
