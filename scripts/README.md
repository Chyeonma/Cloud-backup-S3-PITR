# Scripts

Thư mục `scripts/` chứa các lệnh vận hành cho luồng PITR chính của dự án.

## Luồng Chính

```text
khởi tạo môi trường
-> sinh/import dữ liệu ban đầu
-> mô phỏng dữ liệu vào liên tục
-> backup base hằng ngày
-> sync WAL định kỳ
-> mô phỏng lỗi
-> restore PITR
-> đo RPO
```

## `env/`

```bash
bash scripts/env/check_services.sh
bash scripts/env/init_schema.sh
```

- `check_services.sh`: kiểm tra source shards và MinIO.
- `init_schema.sh`: tạo schema `financial_logs` trên source shards.

## `data/`

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 500
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
bash scripts/data/continuous_ingest.sh --batch-records 1000 --interval-seconds 10
```

- `generate_financial_logs.py`: sinh CSV dữ liệu và chia shard theo `account_id % 2`.
- `import_financial_logs.sh`: import CSV vào 2 source shards.
- `check_shards.sh`: kiểm tra dữ liệu có nằm đúng shard không.
- `continuous_ingest.sh`: mô phỏng dữ liệu mới đi vào liên tục.

## `backup/`

```bash
bash scripts/backup/backup_base.sh --backup-id base-demo-001
bash scripts/backup/daily_backup_scheduler.sh
bash scripts/backup/sync_wal_to_minio.sh --scope all --switch-wal
bash scripts/backup/wal_sync_scheduler.sh --interval-seconds 60
```

- `backup_base.sh`: tạo physical base backup bằng `pg_basebackup`, chia chunk, tạo manifest và upload MinIO.
- `daily_backup_scheduler.sh`: tự động chạy `backup_base.sh` hằng ngày lúc 00:00.
- `sync_wal_to_minio.sh`: sync WAL archive local lên MinIO.
- `wal_sync_scheduler.sh`: tự động chạy WAL sync theo chu kỳ.
- `split_chunks.sh`: helper chia file backup thành chunks, được gọi bởi backup scripts.

## `restore/`

```bash
bash scripts/restore/restore_pitr.sh \
  --backup-id <backup-id> \
  --target-time "<timestamp>" \
  --clean-work
```

- `restore_pitr.sh`: restore base backup vào restore shards và replay WAL tới `target_time`.

## `experiments/`

```bash
bash scripts/experiments/measure_rpo_only.sh \
  --capture-source \
  --source-stats-file reports/source_before_crash.json
bash scripts/experiments/simulate_db_failure.sh --scope all --mode crash
bash scripts/experiments/measure_rpo_only.sh \
  --source-stats-file reports/source_before_crash.json \
  --report-file reports/rpo_only.md
```

- `simulate_db_failure.sh`: mô phỏng source shard bị crash hoặc stop.
- `measure_rpo_only.sh`: lưu source stats trước crash hoặc đo RPO sau restore.

## Legacy

Các script sau thuộc nhánh full logical backup hoặc demo tự động cũ, không nằm trong luồng chính hiện tại:

```text
scripts/backup/backup_full.sh
scripts/restore/restore_full.sh
scripts/restore/check_restore.sh
scripts/experiments/measure_rpo.sh
scripts/experiments/measure_rpo_wal.sh
```

Giữ lại để tham khảo hoặc so sánh, nhưng không cần chạy trong workflow PITR hiện tại.
