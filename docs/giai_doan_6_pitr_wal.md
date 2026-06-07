# Giai Đoạn 6: PITR Đúng Nghĩa Bằng WAL

## 1. Mục tiêu

Giai đoạn 6 nâng cấp hệ thống từ mô hình `full backup only` ở Giai đoạn 5 sang Point-in-Time Recovery đúng nghĩa bằng PostgreSQL WAL.

Kết quả cần đạt:

- Bật WAL archiving trên từng source shard.
- Tạo physical base backup bằng `pg_basebackup`.
- Chia base backup thành chunk và upload lên MinIO.
- Upload WAL archive mới lên MinIO.
- Restore từng shard từ base backup và replay WAL tới `recovery_target_time`.
- Đo RPO sau PITR và so sánh với Giai đoạn 5.

## 2. Khác biệt với Giai đoạn 5

Giai đoạn 5 dùng full backup logic bằng `pg_dump`, sau đó restore backup gần nhất để đo lượng dữ liệu mất. Cách đó đo được RPO của chiến lược full backup only, nhưng chưa phải PITR vật lý.

Giai đoạn 6 dùng:

```text
physical base backup + continuous WAL archive
```

Khi restore, PostgreSQL khôi phục data directory từ base backup rồi đọc WAL archive qua `restore_command` tới thời điểm quản trị viên chọn.

## 3. Cấu hình mới

Source shards trong `docker-compose.yml` được bật:

```text
wal_level=replica
archive_mode=on
archive_timeout=60s
max_wal_senders=5
archive_command=copy WAL segment vào /wal-archive
```

Mỗi shard có thư mục WAL archive riêng:

```text
wal-archive/shard-1
wal-archive/shard-2
```

Restore shards mount thư mục WAL restore riêng:

```text
wal-restore/shard-1
wal-restore/shard-2
```

File `config/pg_hba-pitr.conf` cho phép `pg_basebackup` kết nối replication từ container tools.

## 4. Object layout trên MinIO

Cấu trúc mới:

```text
disaster-recovery-backups/
├── shard-1/
│   ├── full/
│   ├── base/
│   │   └── <backup_id>/
│   │       ├── base_backup.tar.gz.part-0000
│   │       └── manifest.json
│   └── wal/
│       ├── 000000010000000000000001
│       └── ...
└── shard-2/
    ├── full/
    ├── base/
    └── wal/
```

`full/` là nhánh backup logic cũ. `base/` và `wal/` là nhánh phục vụ PITR.

## 5. Script mới

```text
scripts/backup/backup_base.sh
scripts/backup/sync_wal_to_minio.sh
scripts/restore/restore_pitr.sh
scripts/experiments/measure_rpo_wal.sh
scripts/data/continuous_ingest.sh
scripts/backup/daily_backup_scheduler.sh
```

Vai trò:

- `backup_base.sh`: chạy `pg_basebackup`, `pg_verifybackup`, nén, chia chunk, tạo manifest và upload MinIO.
- `sync_wal_to_minio.sh`: upload WAL archive mới từ `wal-archive/` lên MinIO.
- `restore_pitr.sh`: tải base backup + WAL, ghi `recovery.signal`, đặt `restore_command` và `recovery_target_time`.
- `measure_rpo_wal.sh`: chạy kịch bản tạo base backup, append delta, sync WAL, crash source, restore PITR và ghi report.
- `continuous_ingest.sh`: sinh batch dữ liệu liên tục và append vào source shards để mô phỏng workload thực tế.
- `daily_backup_scheduler.sh`: chạy `backup_base.sh` tự động lúc 00:00 hằng ngày.

## 6. Quy trình vận hành

Khởi động lại source shards để nhận cấu hình WAL:

```bash
docker compose up -d postgres-shard-1 postgres-shard-2 minio
bash scripts/env/check_services.sh
```

Tạo physical base backup:

```bash
bash scripts/backup/backup_base.sh --backup-id base-demo-001
```

Sau khi hệ thống phát sinh dữ liệu mới, ép đóng WAL segment và upload WAL:

```bash
bash scripts/backup/sync_wal_to_minio.sh --scope all --switch-wal
```

Mô phỏng crash source database:

```bash
bash scripts/experiments/simulate_db_failure.sh --scope all --mode crash
```

Restore về thời điểm quản trị viên chọn:

```bash
bash scripts/restore/restore_pitr.sh \
  --backup-id base-demo-001 \
  --target-time "2026-06-06 12:30:00+00"
```

Chạy thí nghiệm tự động:

```bash
bash scripts/experiments/measure_rpo_wal.sh --delta-records 10000
```

Mô phỏng hệ thống phát sinh dữ liệu liên tục:

```bash
bash scripts/data/continuous_ingest.sh --batch-records 1000 --interval-seconds 10
```

Tự động tạo physical base backup lúc 00:00 hằng ngày:

```bash
bash scripts/backup/daily_backup_scheduler.sh
```

## 7. Lưu ý về recovery target

`recovery_target_time` là thời gian commit/replay trong WAL của PostgreSQL, không phải cột `created_at` trong dataset giả lập.

Trong script `measure_rpo_wal.sh`, target time được lấy từ PostgreSQL sau khi import delta:

```sql
SELECT clock_timestamp();
```

Sau đó script tạo một boundary transaction sau target time trên cả hai shard, rồi ép `pg_switch_wal()` và upload WAL. Boundary transaction giúp PostgreSQL có một mốc WAL sau target để dừng recovery đúng thời điểm. Transaction này tạo rồi xóa một bảng tạm cùng trong một transaction, nên không để lại dữ liệu nghiệp vụ.

## 8. RPO kỳ vọng

Nếu WAL archive đầy đủ tới target time:

```text
Lost records ≈ 0
```

Nếu WAL mới chưa kịp archive lên MinIO:

```text
Lost records > 0
```

Do `archive_command` chỉ chạy khi WAL segment hoàn tất, RPO thực tế phụ thuộc vào:

- `archive_timeout`
- tần suất `pg_switch_wal()`
- độ trễ upload WAL lên MinIO
- việc WAL archive có lỗi hay không

## 9. Giới hạn

- Hệ thống có 2 shard độc lập, không có distributed transaction coordinator.
- Khi restore toàn hệ, cần dùng cùng một `recovery_target_time` cho cả hai shard.
- Demo tập trung vào disaster recovery/PITR, không thay thế cho high availability tự động.
