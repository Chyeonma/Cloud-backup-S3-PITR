# Disaster Recovery S3

Đồ án môn Cơ Sở Dữ Liệu Phân Tán: demo một hệ thống backup/restore cloud-native cho PostgreSQL shards, lưu backup trên MinIO S3-compatible storage và kiểm thử Point-in-Time Recovery.

## Dự Án Này Là Gì?

Hệ thống mô phỏng một database tài chính phân tán:

- Dataset chính: `Financial_Logs`, khoảng 500MB.
- Dữ liệu được chia ngang trên 2 PostgreSQL shards.
- Backup được chia thành nhiều chunks và upload lên MinIO.
- Restore luôn chạy vào restore shards riêng, không ghi đè dữ liệu gốc.
- Giai đoạn nâng cấp mới hỗ trợ PITR đúng nghĩa bằng physical base backup và WAL archive.

Mục tiêu cuối cùng là trả lời câu hỏi: nếu database bị crash giữa các lần backup, hệ thống khôi phục được đến đâu và mất bao nhiêu dữ liệu?

## Một Số Khái Niệm Nhanh

```text
Shard
  Một node database giữ một phần dữ liệu.

MinIO
  Object storage tương thích S3, dùng để lưu backup chunks, manifest và WAL.

Full logical backup
  Backup bằng pg_dump. Dễ restore logic, nhưng không replay WAL để PITR đúng nghĩa.

Physical base backup
  Backup nguyên data directory bằng pg_basebackup. Đây là nền để PITR bằng WAL.

WAL
  Write-Ahead Log của PostgreSQL. Mọi thay đổi dữ liệu được ghi vào WAL.

PITR
  Point-in-Time Recovery: restore database về một thời điểm cụ thể.

RPO
  Recovery Point Objective: lượng dữ liệu bị mất sau restore.
```

## Kiến Trúc

```text
                    +-------------------+
                    |       MinIO       |
                    | S3-compatible     |
                    +---------+---------+
                              ^
                              |
       backup chunks + manifest + WAL archive
                              |
+-----------------------------+-----------------------------+
|                                                           |
+----------+----------+                         +----------+----------+
| postgres-shard-1    |                         | postgres-shard-2    |
| account_id % 2 = 0  |                         | account_id % 2 = 1  |
+----------+----------+                         +----------+----------+
           |                                               |
           | restore / PITR                                | restore / PITR
           v                                               v
+----------+----------+                         +----------+----------+
| restore-shard-1     |                         | restore-shard-2     |
+---------------------+                         +---------------------+
```

Docker services chính:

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

## Yêu Cầu

- Docker Engine.
- Docker Compose plugin, dùng được lệnh `docker compose`.
- User hiện tại chạy được `docker info` không bị `permission denied`.
- Python 3 để sinh dataset.

MinIO Console:

```text
http://localhost:9001
```

Thông tin đăng nhập demo nằm trong `config/minio.env`.

## Chạy Nhanh

Khởi động hệ thống:

```bash
docker compose up -d
bash scripts/env/check_services.sh
```

Khởi tạo schema trên source shards:

```bash
bash scripts/env/init_schema.sh
```

Sinh dataset 500MB và import vào 2 shards:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 500
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
```

Nếu chỉ muốn test nhanh:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 5
bash scripts/data/import_financial_logs.sh --truncate
bash scripts/data/check_shards.sh
```

## Hai Cách Backup/Restore

Dự án có 2 nhánh backup để so sánh RPO.

### Cách 1: Full Logical Backup

Nhánh này dùng `pg_dump`.

Luồng:

```text
pg_dump từng shard
-> chia dump thành chunks
-> tạo manifest/checksum
-> upload MinIO
-> restore bằng pg_restore
```

Chạy backup:

```bash
bash scripts/backup/backup_full.sh
```

Restore từ backup mẫu:

```bash
bash scripts/restore/restore_full.sh --backup-id 2026-05-28T05-44-48Z --clean-work
bash scripts/restore/check_restore.sh --backup-id 2026-05-28T05-44-48Z
```

Đo RPO của full backup only:

```bash
bash scripts/experiments/measure_rpo.sh \
  --backup-id 2026-05-28T05-44-48Z \
  --delta-records 10000
```

Report mẫu:

```text
reports/giai_doan_5_rpo_rpo-full-backup-10000.md
```

Kết quả mẫu: restore từ full backup làm mất `10,000` records phát sinh sau backup.

### Cách 2: PITR Bằng WAL

Nhánh này là phần nâng cấp mới, dùng `pg_basebackup` và WAL archive.

Luồng:

```text
physical base backup bằng pg_basebackup
-> nén, chia chunk, tạo manifest
-> upload base backup lên MinIO
-> PostgreSQL archive WAL vào wal-archive/
-> sync WAL mới lên MinIO
-> restore base backup vào restore shards
-> replay WAL tới recovery_target_time
```

Tạo physical base backup:

```bash
bash scripts/backup/backup_base.sh --backup-id base-demo-001
```

Đẩy WAL mới lên MinIO:

```bash
bash scripts/backup/sync_wal_to_minio.sh --scope all --switch-wal
```

Restore về thời điểm quản trị viên chọn:

```bash
bash scripts/restore/restore_pitr.sh \
  --backup-id base-demo-001 \
  --target-time "2026-06-06 15:09:47+00" \
  --clean-work
```

Chạy thí nghiệm PITR/RPO tự động:

```bash
bash scripts/experiments/measure_rpo_wal.sh --delta-records 10000
```

Smoke test đã chạy:

```text
reports/giai_doan_6_pitr_wal_smoke-pitr-wal-10c.md
```

Kết quả smoke test:

```text
Lost records = 0
Logical RPO seconds = 0
```

Lưu ý: `recovery_target_time` là thời gian commit/replay trong WAL, không phải cột `created_at` của dataset giả lập.

## Workload Liên Tục Và Backup Tự Động

Để giả lập hệ thống đang chạy thực tế, có thể bật script sinh dữ liệu liên tục vào 2 source shards:

```bash
bash scripts/data/continuous_ingest.sh \
  --batch-records 1000 \
  --interval-seconds 10
```

Script này sẽ lặp vô hạn:

```text
1. đọc max(created_at) hiện tại trên 2 source shards
2. sinh batch records mới bắt đầu từ max(created_at) + 1 giây
3. route records theo account_id % 2
4. import CSV vào postgres-shard-1 và postgres-shard-2
5. ngủ theo interval rồi tiếp tục batch kế tiếp
```

Chạy thử 3 batch nhỏ:

```bash
bash scripts/data/continuous_ingest.sh \
  --batch-records 10 \
  --interval-seconds 2 \
  --max-batches 3 \
  --check-each-batch
```

Chạy nền và ghi log:

```bash
mkdir -p logs
nohup bash scripts/data/continuous_ingest.sh \
  --batch-records 1000 \
  --interval-seconds 10 \
  > logs/continuous_ingest.log 2>&1 &
```

Tự động tạo physical base backup lúc 00:00 hằng ngày:

```bash
bash scripts/backup/daily_backup_scheduler.sh
```

Scheduler này sẽ chờ đến 00:00 theo timezone `Asia/Ho_Chi_Minh`, sau đó chạy:

```text
scripts/backup/backup_base.sh
```

Backup hằng ngày bao gồm:

```text
pg_basebackup từng source shard
pg_verifybackup
nén backup
chia chunk
tạo manifest/checksum
upload MinIO
sync WAL hiện có lên MinIO
```

Test scheduler bằng cách backup ngay một lần rồi thoát:

```bash
bash scripts/backup/daily_backup_scheduler.sh --once --backup-id-prefix test-base
```

Chạy scheduler nền:

```bash
mkdir -p logs
nohup bash scripts/backup/daily_backup_scheduler.sh \
  > logs/daily_backup_scheduler.log 2>&1 &
```

Lưu ý: PostgreSQL tự archive WAL vào `wal-archive/` nhờ `archive_mode=on`. Scheduler hằng ngày tạo base backup định kỳ; nếu muốn RPO thấp hơn trong thực tế, nên chạy thêm `scripts/backup/sync_wal_to_minio.sh --scope all --switch-wal` thường xuyên bằng cron hoặc một scheduler riêng.

## Mô Phỏng Database Crash

Crash một source shard:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope shard-1 --mode crash
```

Crash cả hai source shards:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope all --mode crash
```

Đóng sạch thay vì crash mạnh:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope all --mode stop
```

Khi làm demo PITR, không nên tự khởi động lại source shards ngay. Quy trình an toàn là giữ source ở trạng thái lỗi, chọn `recovery_target_time`, restore vào restore shards riêng, kiểm tra dữ liệu rồi mới quyết định chuyển traffic hoặc thay thế source.

## Kịch Bản Demo Gợi Ý

Demo ngắn nhất cho Giai đoạn 6:

```bash
docker compose up -d
bash scripts/env/check_services.sh
bash scripts/data/check_shards.sh
bash scripts/experiments/measure_rpo_wal.sh --delta-records 10000
```

Script `measure_rpo_wal.sh` sẽ tự:

```text
1. tạo physical base backup
2. sinh thêm delta records
3. import delta vào source shards
4. chọn recovery_target_time
5. tạo boundary transaction sau target time
6. switch WAL và upload WAL lên MinIO
7. crash source shards
8. restore PITR vào restore shards
9. tính lost records và RPO
10. ghi report vào reports/
```

Nếu chỉ muốn test mà không crash source shards:

```bash
bash scripts/experiments/measure_rpo_wal.sh --delta-records 10000 --skip-crash
```

## Cấu Trúc Thư Mục Chính

```text
config/       biến môi trường và pg_hba cho PITR
database/     schema và chiến lược phân mảnh
data/         dữ liệu CSV sinh ra
data/stream/  dữ liệu batch do continuous_ingest.sh sinh ra
scripts/      script vận hành, chia theo env/data/backup/restore/experiments
docs/         tài liệu từng giai đoạn
reports/      kết quả thí nghiệm
logs/         log khi chạy script nền bằng nohup
backups/      staging local cho backup
restore-work/ staging local cho restore
wal-archive/  WAL archive local của source shards
wal-restore/  WAL tải về để restore PITR
```

Các thư mục dữ liệu lớn như `data/generated`, `data/stream`, `backups`, `restore-work`, `wal-archive`, `wal-restore`, `logs` được ignore khỏi Git.

## Tài Liệu Chi Tiết

- Tổng quan: `tong_quan.md`
- Giai đoạn 1: `docs/giai_doan_1_khoi_tao_moi_truong.md`
- Giai đoạn 2: `docs/giai_doan_2_du_lieu_va_phan_manh.md`
- Giai đoạn 3: `docs/giai_doan_3_backup_phan_tan.md`
- Giai đoạn 4: `docs/giai_doan_4_restore.md`
- Giai đoạn 5: `docs/giai_doan_5_pitr_va_rpo.md`
- Giai đoạn 6: `docs/giai_doan_6_pitr_wal.md`
- Chiến lược phân mảnh: `database/shard_strategy.md`
- Bản đồ script: `scripts/README.md`
- Báo cáo tổng kết: `reports/tong_ket_tien_do_hien_tai.md`

## Trạng Thái Hiện Tại

Dự án đã triển khai đến Giai đoạn 6:

- Giai đoạn 1: dựng môi trường Docker Compose.
- Giai đoạn 2: sinh/import dataset `Financial_Logs` khoảng 500MB.
- Giai đoạn 3: full backup từng shard, chia chunk, upload MinIO.
- Giai đoạn 4: restore full backup vào restore shards.
- Giai đoạn 5: đo RPO với full backup only.
- Giai đoạn 6: PITR đúng nghĩa bằng physical base backup và WAL archive.
