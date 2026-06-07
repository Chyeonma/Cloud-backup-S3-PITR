# Tổng Kết Tiến Độ Hiện Tại

Thời điểm tổng kết: 2026-05-28.

File này ghi lại trạng thái đã kiểm tra sau khi hoàn thành Giai đoạn 1 đến Giai đoạn 4 của đồ án `Cloud-Native Backup/Restore: Disaster Recovery S3`.

## 1. Phạm vi đã hoàn thành

Đã hoàn thành:

- Giai đoạn 1: khởi tạo môi trường Docker Compose.
- Giai đoạn 2: sinh dữ liệu `Financial_Logs` khoảng 500MB và phân mảnh vào 2 shard.
- Giai đoạn 3: backup full từng shard, chia chunk, tạo manifest/checksum và upload lên MinIO.
- Giai đoạn 4: restore backup từ MinIO vào restore shards riêng và kiểm tra dữ liệu sau restore.
- Giai đoạn 5: mô phỏng crash sau full backup và đo RPO/lost records.

Chưa làm:

- WAL archiving và PITR vật lý đúng nghĩa. Đây là hướng mở rộng nếu cần RPO thấp hơn full backup.

## 2. Thành phần hệ thống hiện tại

Docker services:

```text
minio
postgres-shard-1
postgres-shard-2
postgres-restore-shard-1
postgres-restore-shard-2
minio-init
```

Trạng thái kiểm tra:

```text
minio: running
postgres-shard-1: running, healthy
postgres-shard-2: running, healthy
postgres-restore-shard-1: running, healthy
postgres-restore-shard-2: running, healthy
```

Ports:

```text
MinIO API: 9000
MinIO Console: 9001
postgres-shard-1: 5433
postgres-shard-2: 5434
postgres-restore-shard-1: 15433
postgres-restore-shard-2: 15434
```

## 3. Cấu trúc chính đã tạo

Tài liệu:

```text
tong_quan.md
README.md
docs/giai_doan_1_khoi_tao_moi_truong.md
docs/giai_doan_2_du_lieu_va_phan_manh.md
docs/giai_doan_3_backup_phan_tan.md
docs/giai_doan_4_restore.md
docs/giai_doan_5_pitr_va_rpo.md
```

Reports:

```text
reports/giai_doan_2_du_lieu_va_phan_manh.md
reports/giai_doan_3_backup_phan_tan.md
reports/giai_doan_4_restore.md
reports/tong_ket_tien_do_hien_tai.md
reports/giai_doan_5_rpo_rpo-full-backup-10000.md
```

Scripts:

```text
scripts/env/check_services.sh
scripts/env/init_schema.sh
scripts/data/generate_financial_logs.py
scripts/data/import_financial_logs.sh
scripts/data/check_shards.sh
scripts/backup/backup_full.sh
scripts/backup/split_chunks.sh
scripts/restore/restore_full.sh
scripts/restore/check_restore.sh
scripts/experiments/measure_rpo.sh
```

Config:

```text
config/minio.env
config/postgres-shard-1.env
config/postgres-shard-2.env
config/postgres-restore-shard-1.env
config/postgres-restore-shard-2.env
```

Database:

```text
database/schema.sql
database/shard_strategy.md
```

## 4. Kết quả Giai đoạn 1

Môi trường Docker Compose đã có:

- 2 PostgreSQL shard gốc.
- 2 PostgreSQL restore shard.
- 1 MinIO object storage.
- 1 `minio-init` utility container để tạo bucket và thao tác với MinIO.

Bucket MinIO đã kiểm tra tồn tại:

```text
disaster-recovery-backups
```

Schema `financial_logs` tồn tại trên các shard liên quan.

## 5. Kết quả Giai đoạn 2

Dataset đã sinh:

```text
data/generated = 501M
```

Manifest:

```text
data/generated/financial_logs_manifest.json
```

Thông tin dataset:

```text
total_records=3953940
total_size_bytes=524288098
```

Phân bố theo shard:

```text
shard-1 records=1977334
shard-2 records=1976606
```

Kiểm tra shard gốc:

```text
postgres-shard-1:
  total_records=1977334
  invalid_records=0
  min_created_at=2026-01-01 00:00:01+00
  max_created_at=2026-02-15 18:18:59+00

postgres-shard-2:
  total_records=1976606
  invalid_records=0
  min_created_at=2026-01-01 00:00:00+00
  max_created_at=2026-02-15 18:18:57+00
```

Kết luận:

- Dữ liệu đã được import thành công vào 2 shard.
- Không có bản ghi sai quy tắc `account_id % 2`.

## 6. Kết quả Giai đoạn 3

Backup id:

```text
2026-05-28T05-44-48Z
```

Backup local:

```text
backups/full/2026-05-28T05-44-48Z = 355M
```

Kết quả backup `shard-1`:

```text
record_count=1977334
dump_size_bytes=93054760
chunk_count=2
s3_prefix=shard-1/full/2026-05-28T05-44-48Z
```

Chunks `shard-1`:

```text
backup.dump.part-0000 = 67108864 bytes
backup.dump.part-0001 = 25945896 bytes
manifest.json
```

Kết quả backup `shard-2`:

```text
record_count=1976606
dump_size_bytes=93027339
chunk_count=2
s3_prefix=shard-2/full/2026-05-28T05-44-48Z
```

Chunks `shard-2`:

```text
backup.dump.part-0000 = 67108864 bytes
backup.dump.part-0001 = 25918475 bytes
manifest.json
```

Object trên MinIO:

```text
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/backup.dump.part-0000
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/backup.dump.part-0001
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/manifest.json
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/backup.dump.part-0000
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/backup.dump.part-0001
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/manifest.json
```

Integrity:

```text
shard-1: recomposed_sha256=OK
shard-2: recomposed_sha256=OK
```

Kết luận:

- Backup full đã hoàn thành.
- Backup đã được chia chunk.
- Manifest và checksum đã được tạo.
- Chunks và manifest đã upload lên MinIO.

## 7. Kết quả Giai đoạn 4

Restore staging:

```text
restore-work/full/2026-05-28T05-44-48Z = 355M
```

Restore target:

```text
postgres-restore-shard-1
postgres-restore-shard-2
```

Kết quả restore `shard-1`:

```text
expected_records=1977334
actual_records=1977334
invalid_records=0
expected_min_created_at=2026-01-01 00:00:01+00
actual_min_created_at=2026-01-01 00:00:01+00
expected_max_created_at=2026-02-15 18:18:59+00
actual_max_created_at=2026-02-15 18:18:59+00
```

Kết quả restore `shard-2`:

```text
expected_records=1976606
actual_records=1976606
invalid_records=0
expected_min_created_at=2026-01-01 00:00:00+00
actual_min_created_at=2026-01-01 00:00:00+00
expected_max_created_at=2026-02-15 18:18:57+00
actual_max_created_at=2026-02-15 18:18:57+00
```

Kết luận:

- Restore từ MinIO thành công.
- Dữ liệu restore khớp manifest.
- Không có bản ghi sai shard sau restore.
- Dữ liệu gốc trên `postgres-shard-1` và `postgres-shard-2` không bị ghi đè.

## 8. Kiểm tra kỹ thuật đã chạy

Đã kiểm tra:

```text
docker-compose.yml: YAML OK
docker compose config --quiet: OK
find scripts -name '*.sh' -print0 | xargs -0 -I{} bash -n {}: OK
bash scripts/env/check_services.sh: OK
bash scripts/data/check_shards.sh: OK
bash scripts/restore/check_restore.sh --backup-id 2026-05-28T05-44-48Z: OK
```

Lưu ý:

- Trong phiên Codex hiện tại, lệnh Docker được chạy qua `sg docker -c` do session chưa nhận trực tiếp group `docker`.
- Nếu terminal của người dùng đã nhận group `docker`, có thể chạy trực tiếp `docker ...` và `bash scripts/...`.

## 9. Dung lượng hiện tại

Dung lượng dữ liệu local:

```text
data/generated = 501M
backups/full/2026-05-28T05-44-48Z = 355M
restore-work/full/2026-05-28T05-44-48Z = 355M
```

Dung lượng ổ đĩa:

```text
filesystem=/dev/nvme0n1p3
size=177G
used=152G
available=16G
use_percent=91%
```

## 10. Kết quả Giai đoạn 5

Thí nghiệm RPO đã chạy với full backup gần nhất.

Thông tin thí nghiệm:

```text
experiment_id=rpo-full-backup-10000
backup_id=2026-05-28T05-44-48Z
delta_records_requested=10000
delta_dir=data/rpo/rpo-full-backup-10000
start_created_at=2026-02-15T18:19:00+00:00
```

Delta records đã sinh:

```text
total_records=10000
total_size_bytes=1326270
shard-1_records=4960
shard-2_records=5040
```

Trạng thái tại thời điểm crash mô phỏng:

```text
T_crash=2026-02-15T21:05:39+00:00
source_records_at_crash=3963940
```

Trạng thái sau restore từ full backup:

```text
T_latest_recovered_data=2026-02-15T18:18:59+00:00
restored_records=3953940
```

Kết quả RPO:

```text
Lost records = 10000
RPO seconds = 10000
RPO human = 2h 46m 40s
```

Report chi tiết:

```text
reports/giai_doan_5_rpo_rpo-full-backup-10000.md
```

Kết luận:

- Chiến lược full backup only làm mất toàn bộ dữ liệu phát sinh sau backup nếu crash xảy ra trước backup kế tiếp.
- Với thí nghiệm này, hệ thống mất 10.000 records sau restore.
- RPO đo được là 10.000 giây.
- Nếu muốn RPO nhỏ hơn, cần tăng tần suất full backup hoặc bổ sung WAL archiving/PITR.

## 11. Trạng thái sau Giai đoạn 5

Hệ thống hiện có đầy đủ:

- Dataset gốc 500MB trên 2 shard.
- Full backup trên MinIO.
- Restore path đã kiểm chứng.
- Restore shards riêng để kiểm thử.
- Thí nghiệm RPO với full backup đã có số liệu cụ thể.

Phần còn lại nếu muốn nâng cấp:

- WAL archiving.
- Restore đến timestamp cụ thể bằng WAL replay.
- So sánh RPO full backup với RPO khi có WAL/PITR.

## 12. Cập nhật Giai đoạn 6

Đã bổ sung mã nguồn cho Giai đoạn 6: PITR đúng nghĩa bằng physical base backup và WAL archive.

Thay đổi chính:

```text
config/pg_hba-pitr.conf
docs/giai_doan_6_pitr_wal.md
scripts/backup/backup_base.sh
scripts/backup/sync_wal_to_minio.sh
scripts/restore/restore_pitr.sh
scripts/experiments/measure_rpo_wal.sh
```

Docker Compose đã được cập nhật để source shards bật:

```text
wal_level=replica
archive_mode=on
archive_timeout=60s
max_wal_senders=5
archive_command=copy WAL segment vào /wal-archive
```

Luồng mới:

```text
pg_basebackup -> chunk -> MinIO
WAL archive -> MinIO
restore base backup -> recovery.signal -> replay WAL tới recovery_target_time
```

Lưu ý:

- Phần Giai đoạn 6 cần chạy thí nghiệm bằng `scripts/experiments/measure_rpo_wal.sh` để tạo report số liệu riêng.
- `recovery_target_time` là thời gian commit/replay trong WAL, không phải cột `created_at` của dataset giả lập.
- Script đo RPO bằng WAL tạo thêm boundary transaction sau target time để PostgreSQL có thể dừng recovery đúng mốc.
- Giai đoạn 5 vẫn giữ vai trò baseline full backup only để so sánh với PITR bằng WAL.

Smoke test đã chạy:

```text
experiment_id=smoke-pitr-wal-10c
backup_id=smoke-pitr-wal-10b
delta_records_requested=10
source_crashed=0
source_records_at_crash=3953960
restored_records=3953960
Lost records = 0
Logical RPO seconds = 0
```

Report chi tiết:

```text
reports/giai_doan_6_pitr_wal_smoke-pitr-wal-10c.md
```
