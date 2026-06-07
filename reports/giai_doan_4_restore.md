# Báo Cáo Giai Đoạn 4: Restore

## 1. Mục tiêu kiểm tra

Giai đoạn 4 cần xác nhận backup trên MinIO có thể restore thành công vào các PostgreSQL restore shard riêng.

Các yêu cầu kiểm tra:

- Tải `manifest.json` và chunks từ MinIO.
- Kiểm tra checksum từng chunk.
- Ghép chunks thành `backup.dump`.
- Kiểm tra SHA-256 của dump ghép lại với `dump_sha256` trong manifest.
- Restore vào `postgres-restore-shard-1` và `postgres-restore-shard-2`.
- Kiểm tra số lượng bản ghi, timestamp và quy tắc phân mảnh sau restore.

## 2. Lệnh đã chạy

Do phiên Codex hiện tại chưa nhận trực tiếp group `docker`, các lệnh Docker được chạy qua `sg docker -c`.

```bash
sg docker -c 'bash scripts/restore/restore_full.sh --backup-id 2026-05-28T05-44-48Z --clean-work'
sg docker -c 'bash scripts/restore/check_restore.sh --backup-id 2026-05-28T05-44-48Z'
```

Backup id:

```text
2026-05-28T05-44-48Z
```

## 3. Kết quả restore shard-1

Restore target:

```text
postgres-restore-shard-1
```

Kết quả kiểm tra:

```text
expected_records=1977334
actual_records=1977334
invalid_records=0
expected_min_created_at=2026-01-01 00:00:01+00
actual_min_created_at=2026-01-01 00:00:01+00
expected_max_created_at=2026-02-15 18:18:59+00
actual_max_created_at=2026-02-15 18:18:59+00
```

Kết luận:

- Số bản ghi khớp manifest.
- Không có bản ghi sai shard.
- Timestamp nhỏ nhất/lớn nhất khớp manifest.

## 4. Kết quả restore shard-2

Restore target:

```text
postgres-restore-shard-2
```

Kết quả kiểm tra:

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

- Số bản ghi khớp manifest.
- Không có bản ghi sai shard.
- Timestamp nhỏ nhất/lớn nhất khớp manifest.

## 5. Trạng thái containers sau restore

Các service đang chạy:

```text
minio: running
postgres-shard-1: running, healthy
postgres-shard-2: running, healthy
postgres-restore-shard-1: running, healthy
postgres-restore-shard-2: running, healthy
```

Các restore shards dùng port host:

```text
postgres-restore-shard-1: 15433 -> 5432
postgres-restore-shard-2: 15434 -> 5432
```

## 6. Dung lượng

Restore staging:

```text
restore-work/full/2026-05-28T05-44-48Z = 355M
```

Docker sau restore:

```text
Images: 721.4MB
Local Volumes: 4.558GB
```

Ổ đĩa sau restore:

```text
Avail: 16G
Use%: 91%
```

## 7. Kết luận

Giai đoạn 4 đã hoàn thành theo tiêu chí:

- Backup từ MinIO restore thành công vào 2 restore shards.
- Checksum chunks và dump ghép lại hợp lệ.
- Dữ liệu sau restore khớp manifest.
- Quy tắc phân mảnh vẫn đúng sau restore.
- Dữ liệu gốc trên `postgres-shard-1` và `postgres-shard-2` không bị ghi đè.

Kết quả này là nền để Giai đoạn 5 kiểm thử PITR/RPO.
