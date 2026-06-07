#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BACKUP_ID=""
DELTA_RECORDS=10000
SEED=9125
EXPERIMENT_ID="$(date -u +rpo-%Y-%m-%dT%H-%M-%SZ)"
DELTA_DIR=""
REPORT_FILE=""
RESTORE=1

usage() {
  cat <<USAGE
Usage: bash scripts/experiments/measure_rpo.sh --backup-id <id> [options]

Options:
  --backup-id <id>       Full backup id to restore from.
  --delta-records <n>    Number of records to append after backup. Default: 10000.
  --seed <n>             Random seed for generated delta records. Default: 9125.
  --experiment-id <id>   Experiment id. Default: current UTC timestamp.
  --delta-dir <dir>      Directory for generated delta CSV files.
  --report-file <file>   Markdown report output path.
  --skip-restore         Do not run restore_full.sh; only measure against existing restore shards.
  -h, --help             Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-id)
      BACKUP_ID="$2"
      shift 2
      ;;
    --delta-records)
      DELTA_RECORDS="$2"
      shift 2
      ;;
    --seed)
      SEED="$2"
      shift 2
      ;;
    --experiment-id)
      EXPERIMENT_ID="$2"
      shift 2
      ;;
    --delta-dir)
      DELTA_DIR="$2"
      shift 2
      ;;
    --report-file)
      REPORT_FILE="$2"
      shift 2
      ;;
    --skip-restore)
      RESTORE=0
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

if ! [[ "$DELTA_RECORDS" =~ ^[0-9]+$ ]] || [[ "$DELTA_RECORDS" -le 0 ]]; then
  echo "[ERROR] --delta-records must be a positive integer" >&2
  exit 1
fi

if [[ -z "$DELTA_DIR" ]]; then
  DELTA_DIR="data/rpo/$EXPERIMENT_ID"
fi

if [[ -z "$REPORT_FILE" ]]; then
  REPORT_FILE="reports/giai_doan_5_rpo_${EXPERIMENT_ID}.md"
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

query_stats() {
  local service="$1"
  local env_file="$2"
  local expected_mod="$3"

  load_env "$env_file"
  compose exec -T "$service" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -F '|' -c "
    SELECT
      COUNT(*),
      COUNT(*) FILTER (WHERE account_id % 2 <> $expected_mod),
      COALESCE(MIN(created_at)::text, ''),
      COALESCE(MAX(created_at)::text, '')
    FROM financial_logs;
  "
}

write_stats_file() {
  local file="$1"
  local source_s1="$2"
  local source_s2="$3"
  local restore_s1="$4"
  local restore_s2="$5"
  local start_created_at="$6"
  local delta_manifest="$7"

  SOURCE_S1="$source_s1" \
  SOURCE_S2="$source_s2" \
  RESTORE_S1="$restore_s1" \
  RESTORE_S2="$restore_s2" \
  START_CREATED_AT="$start_created_at" \
  DELTA_MANIFEST="$delta_manifest" \
  BACKUP_ID="$BACKUP_ID" \
  EXPERIMENT_ID="$EXPERIMENT_ID" \
  DELTA_RECORDS="$DELTA_RECORDS" \
  DELTA_DIR="$DELTA_DIR" \
  REPORT_FILE="$file" \
  python3 - <<'PY'
import json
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
    return datetime.fromisoformat(value.replace(" ", "T")).astimezone(timezone.utc)


def fmt_duration(seconds):
    seconds = int(seconds)
    hours, rem = divmod(seconds, 3600)
    minutes, secs = divmod(rem, 60)
    return f"{hours}h {minutes}m {secs}s"


source_s1, source_s2 = parse_stats(os.environ["SOURCE_S1"]), parse_stats(os.environ["SOURCE_S2"])
restore_s1, restore_s2 = parse_stats(os.environ["RESTORE_S1"]), parse_stats(os.environ["RESTORE_S2"])
delta_manifest = json.loads(Path(os.environ["DELTA_MANIFEST"]).read_text(encoding="utf-8"))

source_total = source_s1["total"] + source_s2["total"]
restore_total = restore_s1["total"] + restore_s2["total"]
lost_records = source_total - restore_total

crash_time = max(parse_dt(source_s1["max_created_at"]), parse_dt(source_s2["max_created_at"]))
latest_recovered = max(parse_dt(restore_s1["max_created_at"]), parse_dt(restore_s2["max_created_at"]))
rpo_seconds = int((crash_time - latest_recovered).total_seconds())

report = f"""# Báo Cáo Giai Đoạn 5: RPO Với Full Backup

## 1. Thông tin thí nghiệm

```text
experiment_id={os.environ["EXPERIMENT_ID"]}
backup_id={os.environ["BACKUP_ID"]}
delta_records_requested={os.environ["DELTA_RECORDS"]}
delta_dir={os.environ["DELTA_DIR"]}
start_created_at={os.environ["START_CREATED_AT"]}
```

## 2. Delta records đã sinh

```text
total_records={delta_manifest["total_records"]}
total_size_bytes={delta_manifest["total_size_bytes"]}
shard-1_records={delta_manifest["shards"]["shard-1"]["records"]}
shard-2_records={delta_manifest["shards"]["shard-2"]["records"]}
```

## 3. Trạng thái tại thời điểm crash mô phỏng

Shard gốc sau khi append delta:

```text
postgres-shard-1:
  total_records={source_s1["total"]}
  invalid_records={source_s1["invalid"]}
  min_created_at={source_s1["min_created_at"]}
  max_created_at={source_s1["max_created_at"]}

postgres-shard-2:
  total_records={source_s2["total"]}
  invalid_records={source_s2["invalid"]}
  min_created_at={source_s2["min_created_at"]}
  max_created_at={source_s2["max_created_at"]}
```

Crash mô phỏng:

```text
T_crash={crash_time.isoformat(timespec="seconds")}
source_records_at_crash={source_total}
```

## 4. Trạng thái sau restore từ full backup

Restore shards:

```text
postgres-restore-shard-1:
  total_records={restore_s1["total"]}
  invalid_records={restore_s1["invalid"]}
  min_created_at={restore_s1["min_created_at"]}
  max_created_at={restore_s1["max_created_at"]}

postgres-restore-shard-2:
  total_records={restore_s2["total"]}
  invalid_records={restore_s2["invalid"]}
  min_created_at={restore_s2["min_created_at"]}
  max_created_at={restore_s2["max_created_at"]}
```

Latest recovered data:

```text
T_latest_recovered_data={latest_recovered.isoformat(timespec="seconds")}
restored_records={restore_total}
```

## 5. Kết quả RPO

Theo số bản ghi:

```text
Lost records = source_records_at_crash - restored_records
Lost records = {source_total} - {restore_total}
Lost records = {lost_records}
```

Theo thời gian:

```text
RPO = T_crash - T_latest_recovered_data
RPO seconds = {rpo_seconds}
RPO human = {fmt_duration(rpo_seconds)}
```

## 6. Nhận xét

- Đây là RPO của chiến lược full backup only.
- Dữ liệu sinh sau full backup bị mất khi restore từ backup gần nhất.
- Muốn RPO nhỏ hơn cần tăng tần suất backup hoặc bổ sung WAL archiving/PITR đúng nghĩa.
"""

Path(os.environ["REPORT_FILE"]).write_text(report, encoding="utf-8")
print(os.environ["REPORT_FILE"])
PY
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

latest_max_created_at() {
  local stats_1="$1"
  local stats_2="$2"
  STATS_1="$stats_1" STATS_2="$stats_2" python3 - <<'PY'
import os
from datetime import datetime, timedelta, timezone


def max_created(stats):
    return stats.split("|")[3]


def parse_dt(value):
    return datetime.fromisoformat(value.replace(" ", "T")).astimezone(timezone.utc)


latest = max(parse_dt(max_created(os.environ["STATS_1"])), parse_dt(max_created(os.environ["STATS_2"])))
print((latest + timedelta(seconds=1)).isoformat(timespec="seconds"))
PY
}

require_runtime

echo "[INFO] Running RPO experiment: experiment_id=$EXPERIMENT_ID backup_id=$BACKUP_ID delta_records=$DELTA_RECORDS"
bash scripts/env/check_services.sh

source_before_1="$(query_stats postgres-shard-1 config/postgres-shard-1.env 0)"
source_before_2="$(query_stats postgres-shard-2 config/postgres-shard-2.env 1)"
start_created_at="$(latest_max_created_at "$source_before_1" "$source_before_2")"

echo "[INFO] Generating delta records from $start_created_at"
python3 scripts/data/generate_financial_logs.py \
  --record-count "$DELTA_RECORDS" \
  --output-dir "$DELTA_DIR" \
  --seed "$SEED" \
  --start-created-at "$start_created_at" \
  --progress-interval 2500

echo "[INFO] Appending delta records into source shards"
bash scripts/data/import_financial_logs.sh "$DELTA_DIR"
bash scripts/data/check_shards.sh

source_after_1="$(query_stats postgres-shard-1 config/postgres-shard-1.env 0)"
source_after_2="$(query_stats postgres-shard-2 config/postgres-shard-2.env 1)"

if [[ "$RESTORE" -eq 1 ]]; then
  echo "[INFO] Restoring full backup for RPO comparison"
  bash scripts/restore/restore_full.sh --backup-id "$BACKUP_ID" --clean-work
fi
bash scripts/restore/check_restore.sh --backup-id "$BACKUP_ID"

restore_1="$(query_stats postgres-restore-shard-1 config/postgres-restore-shard-1.env 0)"
restore_2="$(query_stats postgres-restore-shard-2 config/postgres-restore-shard-2.env 1)"

mkdir -p "$(dirname "$REPORT_FILE")"
report_path="$(write_stats_file "$REPORT_FILE" "$source_after_1" "$source_after_2" "$restore_1" "$restore_2" "$start_created_at" "$DELTA_DIR/financial_logs_manifest.json")"

echo "[OK] RPO experiment completed"
echo "[OK] Report: $report_path"
