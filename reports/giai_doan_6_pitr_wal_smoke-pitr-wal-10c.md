# Báo Cáo Giai Đoạn 6: PITR Bằng WAL

## 1. Thông tin thí nghiệm

```text
experiment_id=smoke-pitr-wal-10c
backup_id=smoke-pitr-wal-10b
delta_records_requested=10
delta_dir=data/rpo/smoke-pitr-wal-10c
start_created_at=2026-02-15T18:19:10+00:00
recovery_target_time=2026-06-06 15:09:47+00
source_crashed=0
```

## 2. Delta records đã sinh

```text
total_records=10
total_size_bytes=1518
shard-1_records=5
shard-2_records=5
```

## 3. Trạng thái source tại thời điểm crash mô phỏng

```text
postgres-shard-1:
  total_records=1977343
  invalid_records=0
  min_created_at=2026-01-01 00:00:01+00
  max_created_at=2026-02-15 18:19:19+00

postgres-shard-2:
  total_records=1976617
  invalid_records=0
  min_created_at=2026-01-01 00:00:00+00
  max_created_at=2026-02-15 18:19:16+00

source_records_at_crash=3953960
```

## 4. Trạng thái sau PITR restore

```text
postgres-restore-shard-1:
  total_records=1977343
  invalid_records=0
  min_created_at=2026-01-01 00:00:01+00
  max_created_at=2026-02-15 18:19:19+00

postgres-restore-shard-2:
  total_records=1976617
  invalid_records=0
  min_created_at=2026-01-01 00:00:00+00
  max_created_at=2026-02-15 18:19:16+00

restored_records=3953960
```

## 5. Kết quả RPO

Theo số bản ghi:

```text
Lost records = source_records_at_crash - restored_records
Lost records = 3953960 - 3953960
Lost records = 0
```

Theo timestamp dữ liệu:

```text
Source latest data = 2026-02-15T18:19:19+00:00
Restore latest data = 2026-02-15T18:19:19+00:00
Logical RPO seconds = 0
Logical RPO human = 0h 0m 0s
```

## 6. Nhận xét

- Đây là PITR đúng nghĩa bằng physical base backup và WAL archive.
- `recovery_target_time` là thời gian commit/replay trong WAL, không phải cột `created_at` của dữ liệu giả lập.
- Nếu WAL archive đầy đủ tới target time, `Lost records` lý tưởng bằng 0.
