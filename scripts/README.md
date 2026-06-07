# Scripts

Thư mục `scripts/` được chia theo nhóm công việc để dễ tìm lệnh khi vận hành demo.

## Cấu Trúc

```text
scripts/
  env/          kiểm tra service và khởi tạo schema
  data/         sinh, import và kiểm tra dữ liệu trên shards
  backup/       tạo backup, chia chunk, sync WAL, backup tự động
  restore/      restore full backup và PITR vào restore shards
  experiments/  mô phỏng crash và đo RPO
```

## Nhóm Lệnh Chính

### `env/`

Dùng khi mới khởi động hệ thống hoặc cần khởi tạo lại schema:

```bash
bash scripts/env/check_services.sh
bash scripts/env/init_schema.sh
```

### `data/`

Dùng để tạo dataset, import vào 2 source shards, kiểm tra số lượng bản ghi, hoặc giả lập workload liên tục:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 500
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
bash scripts/data/continuous_ingest.sh --batch-records 1000 --interval-seconds 10
```

### `backup/`

Dùng để tạo backup. `backup_full.sh` là logical backup cũ; `backup_base.sh` là physical base backup dùng cho PITR bằng WAL:

```bash
bash scripts/backup/backup_full.sh
bash scripts/backup/backup_base.sh --backup-id base-demo-001
bash scripts/backup/sync_wal_to_minio.sh --scope all --switch-wal
bash scripts/backup/daily_backup_scheduler.sh
```

### `restore/`

Dùng để restore vào 2 restore shards riêng, không ghi đè trực tiếp lên source shards:

```bash
bash scripts/restore/restore_full.sh --backup-id <backup-id> --clean-work
bash scripts/restore/check_restore.sh --backup-id <backup-id>
bash scripts/restore/restore_pitr.sh --backup-id <backup-id> --target-time "<timestamp>" --clean-work
```

### `experiments/`

Dùng cho demo crash/RPO:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope all --mode crash
bash scripts/experiments/measure_rpo.sh --backup-id <backup-id>
bash scripts/experiments/measure_rpo_wal.sh --delta-records 10000
```

## Ghi Chú

- Tất cả shell script đều tự động `cd` về root của dự án, nên có thể gọi từ root bằng các lệnh như trong README.
- Các lệnh destructive như crash/restore chỉ nên chạy khi đang demo hoặc thực nghiệm.
- Với PITR đúng nghĩa, luồng quan trọng nhất là `backup/backup_base.sh` + `backup/sync_wal_to_minio.sh` + `restore/restore_pitr.sh`.
