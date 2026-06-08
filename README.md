# Disaster Recovery S3

Đồ án mô phỏng hệ thống backup/restore cloud-native cho PostgreSQL shards, lưu backup và WAL trên MinIO S3-compatible storage, sau đó restore bằng Point-in-Time Recovery và đo RPO.

## Mục Tiêu

Luồng chính của dự án:

```text
khởi tạo môi trường
-> tạo dữ liệu ban đầu
-> mô phỏng dữ liệu đi vào liên tục
-> tạo physical base backup hằng ngày
-> sync WAL định kỳ lên MinIO
-> mô phỏng lỗi database
-> restore PITR vào restore shards
-> đo RPO
```

## Kiến Trúc

```text
postgres-shard-1           source shard 1, port 5433
postgres-shard-2           source shard 2, port 5434
postgres-restore-shard-1   restore target 1, port 15433
postgres-restore-shard-2   restore target 2, port 15434
minio                      S3-compatible storage, ports 9000/9001
```

Quy tắc phân mảnh:

```text
account_id % 2 = 0 -> shard-1
account_id % 2 = 1 -> shard-2
```

MinIO Console:

```text
http://localhost:9001
```

Thông tin đăng nhập demo nằm trong `config/minio.env`.

## 1. Khởi Động Hệ Thống

```bash
docker compose up -d
bash scripts/env/check_services.sh
```

Khởi tạo schema trên source shards:

```bash
bash scripts/env/init_schema.sh
```

## 2. Tạo Dữ Liệu Ban Đầu

Test nhanh:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 5
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
```

Theo đề bài 500MB:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 500
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
```

## 3. Mô Phỏng Dữ Liệu Vào Liên Tục

Chạy foreground:

```bash
bash scripts/data/continuous_ingest.sh \
  --batch-records 1000 \
  --interval-seconds 10
```

Chạy nền:

```bash
mkdir -p logs
nohup bash scripts/data/continuous_ingest.sh \
  --batch-records 1000 \
  --interval-seconds 10 \
  > logs/continuous_ingest.log 2>&1 &
```

## 4. Chạy Backup Hằng Ngày

Scheduler này tạo physical base backup bằng `pg_basebackup`, verify backup, nén, chia chunk, tạo manifest/checksum và upload lên MinIO.

Chạy foreground:

```bash
bash scripts/backup/daily_backup_scheduler.sh
```

Chạy nền:

```bash
mkdir -p logs
nohup bash scripts/backup/daily_backup_scheduler.sh \
  > logs/daily_backup_scheduler.log 2>&1 &
```

Test tạo một base backup ngay rồi thoát:

```bash
bash scripts/backup/daily_backup_scheduler.sh --once --backup-id-prefix test-base
```

## 5. Sync WAL Định Kỳ

Base backup là mốc nền. Dữ liệu phát sinh sau base backup cần WAL để PITR. Vì vậy cần sync WAL lên MinIO thường xuyên.

Chạy foreground, sync mỗi 60 giây:

```bash
bash scripts/backup/wal_sync_scheduler.sh --interval-seconds 60
```

Chạy nền:

```bash
mkdir -p logs
nohup bash scripts/backup/wal_sync_scheduler.sh \
  --interval-seconds 60 \
  > logs/wal_sync_scheduler.log 2>&1 &
```

Test sync WAL một lần rồi thoát:

```bash
bash scripts/backup/wal_sync_scheduler.sh --once
```

Lưu ý: `wal_sync_scheduler.sh` mặc định gọi `pg_switch_wal()` trước khi sync để ép PostgreSQL đóng WAL segment hiện tại.

## 6. Chuẩn Bị Trước Khi Mô Phỏng Lỗi

Trước khi crash source shards, cần lấy `backup_id`, chọn `target_time`, và lưu snapshot thống kê source để lát nữa đo RPO. Sau khi source đã crash thì script đo RPO không thể query source trực tiếp nữa.

### Lấy `backup_id`

`backup_id` là ID được tạo lúc chạy `backup_base.sh` hoặc `daily_backup_scheduler.sh`.

Xem trong MinIO:

```bash
docker compose run --rm -T --entrypoint /bin/sh minio-init -ec '
  mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
  mc ls "local/$MINIO_BUCKET/shard-1/base/"
'
```

Ví dụ nếu thấy:

```text
test-base-2026-06-08T22-00-00+0700/
```

thì `backup_id` là:

```text
test-base-2026-06-08T22-00-00+0700
```

### Lưu source stats trước crash

```bash
bash scripts/experiments/measure_rpo_only.sh \
  --capture-source \
  --source-stats-file reports/source_before_crash.json
```

File này lưu số record và timestamp mới nhất của source shards tại thời điểm chuẩn bị crash.

### Chọn `target_time`

`target_time` là thời điểm muốn restore tới, thường là ngay trước thời điểm lỗi.

Lấy giờ UTC hiện tại từ database trước khi crash:

```bash
docker compose exec -T postgres-shard-1 psql \
  -U postgres \
  -d financial_logs_db \
  -At -c "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS') || '+00';"
```

Ví dụ kết quả:

```text
2026-06-08 15:00:00+00
```

Dùng giá trị đó cho `--target-time`.

## 7. Mô Phỏng Lỗi Database

Crash cả hai source shards:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope all --mode crash
```

Crash một shard:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope shard-1 --mode crash
```

Khi demo PITR, không nên khởi động lại source shards ngay. Hãy restore vào restore shards riêng trước, kiểm tra dữ liệu, rồi mới quyết định chuyển traffic hoặc thay thế source.

## 8. Restore PITR

```bash
bash scripts/restore/restore_pitr.sh \
  --backup-id <backup-id> \
  --target-time "<target-time>" \
  --clean-work
```

Ví dụ:

```bash
bash scripts/restore/restore_pitr.sh \
  --backup-id test-base-2026-06-08T22-00-00+0700 \
  --target-time "2026-06-08 15:00:00+00" \
  --clean-work
```

Restore luôn chạy vào:

```text
postgres-restore-shard-1
postgres-restore-shard-2
```

không ghi đè trực tiếp lên source shards.

## 9. Đo RPO Sau Restore

```bash
bash scripts/experiments/measure_rpo_only.sh \
  --source-stats-file reports/source_before_crash.json \
  --report-file reports/rpo_only.md
```

Script này chỉ đo RPO, không backup, không restore và không crash database. Khi source đã crash, dùng `--source-stats-file` để so sánh restore shards với snapshot source đã lưu trước lỗi.

Kết quả chính:

```text
source_records
restored_records
lost_records
source_latest_data
restore_latest_data
logical_rpo_seconds
```

## Luồng Chạy Gợi Ý Khi Demo

Mở các tiến trình nền:

```bash
mkdir -p logs

nohup bash scripts/data/continuous_ingest.sh \
  --batch-records 1000 \
  --interval-seconds 10 \
  > logs/continuous_ingest.log 2>&1 &

nohup bash scripts/backup/daily_backup_scheduler.sh \
  > logs/daily_backup_scheduler.log 2>&1 &

nohup bash scripts/backup/wal_sync_scheduler.sh \
  --interval-seconds 60 \
  > logs/wal_sync_scheduler.log 2>&1 &
```

Sau đó dùng terminal chính để:

```text
1. kiểm tra backup_id trên MinIO
2. lưu source stats bằng measure_rpo_only.sh --capture-source
3. lấy target_time
4. mô phỏng crash
5. restore_pitr.sh
6. measure_rpo_only.sh --source-stats-file
```

## Script Chính

```text
scripts/env/check_services.sh
scripts/env/init_schema.sh
scripts/data/generate_financial_logs.py
scripts/data/import_financial_logs.sh
scripts/data/check_shards.sh
scripts/data/continuous_ingest.sh
scripts/backup/backup_base.sh
scripts/backup/daily_backup_scheduler.sh
scripts/backup/sync_wal_to_minio.sh
scripts/backup/wal_sync_scheduler.sh
scripts/backup/split_chunks.sh
scripts/restore/restore_pitr.sh
scripts/experiments/simulate_db_failure.sh
scripts/experiments/measure_rpo_only.sh
```

## Thư Mục Dữ Liệu

```text
data/generated/  CSV dữ liệu ban đầu
data/stream/     batch do continuous_ingest.sh sinh ra
backups/         staging local cho base backup
restore-work/    staging local cho restore
wal-archive/     WAL archive local của source shards
wal-restore/     WAL tải về để restore PITR
logs/            log khi chạy script nền
reports/         kết quả đo RPO
```

Các thư mục dữ liệu lớn đã được ignore khỏi Git.
