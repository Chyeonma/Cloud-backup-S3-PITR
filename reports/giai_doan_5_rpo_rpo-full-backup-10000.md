# Báo Cáo Giai Đoạn 5: RPO Với Full Backup

## 1. Thông tin thí nghiệm

```text
experiment_id=rpo-full-backup-10000
backup_id=2026-05-28T05-44-48Z
delta_records_requested=10000
delta_dir=data/rpo/rpo-full-backup-10000
start_created_at=2026-02-15T18:19:00+00:00
```

## 2. Delta records đã sinh

```text
total_records=10000
total_size_bytes=1326270
shard-1_records=4960
shard-2_records=5040
```

## 3. Trạng thái tại thời điểm crash mô phỏng

Shard gốc sau khi append delta:

```text
postgres-shard-1:
  total_records=1982294
  invalid_records=0
  min_created_at=2026-01-01 00:00:01+00
  max_created_at=2026-02-15 21:05:39+00

postgres-shard-2:
  total_records=1981646
  invalid_records=0
  min_created_at=2026-01-01 00:00:00+00
  max_created_at=2026-02-15 21:05:38+00
```

Crash mô phỏng:

```text
T_crash=2026-02-15T21:05:39+00:00
source_records_at_crash=3963940
```

## 4. Trạng thái sau restore từ full backup

Restore shards:

```text
postgres-restore-shard-1:
  total_records=1977334
  invalid_records=0
  min_created_at=2026-01-01 00:00:01+00
  max_created_at=2026-02-15 18:18:59+00

postgres-restore-shard-2:
  total_records=1976606
  invalid_records=0
  min_created_at=2026-01-01 00:00:00+00
  max_created_at=2026-02-15 18:18:57+00
```

Latest recovered data:

```text
T_latest_recovered_data=2026-02-15T18:18:59+00:00
restored_records=3953940
```

## 5. Kết quả RPO

Theo số bản ghi:

```text
Lost records = source_records_at_crash - restored_records
Lost records = 3963940 - 3953940
Lost records = 10000
```

Theo thời gian:

```text
RPO = T_crash - T_latest_recovered_data
RPO seconds = 10000
RPO human = 2h 46m 40s
```

## 6. Nhận xét

- Đây là RPO của chiến lược full backup only.
- Dữ liệu sinh sau full backup bị mất khi restore từ backup gần nhất.
- Muốn RPO nhỏ hơn cần tăng tần suất backup hoặc bổ sung WAL archiving/PITR đúng nghĩa.
