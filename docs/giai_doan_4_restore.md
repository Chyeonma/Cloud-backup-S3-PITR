# Giai Đoạn 4: Restore

## 1. Mục tiêu

Giai đoạn 4 kiểm chứng rằng backup đã upload lên MinIO ở Giai đoạn 3 có thể được tải xuống, kiểm tra checksum, ghép lại và restore thành công.

Kết quả cần đạt:

- Tải `manifest.json` và chunks của từng shard từ MinIO.
- Kiểm tra SHA-256 checksum của từng chunk.
- Ghép chunks thành `backup.dump`.
- Kiểm tra SHA-256 của dump ghép lại với `dump_sha256` trong manifest.
- Restore dump vào các PostgreSQL restore shard riêng.
- Kiểm tra số lượng bản ghi, timestamp và quy tắc phân mảnh sau restore.

## 2. Thiết kế an toàn

Restore không ghi đè vào 2 shard gốc.

Hai service restore riêng được dùng:

```text
postgres-restore-shard-1
postgres-restore-shard-2
```

Lý do:

- Tránh phá dữ liệu gốc đã sinh/import ở Giai đoạn 2.
- Có thể so sánh restore result với manifest backup.
- Dễ chạy lại restore nhiều lần.

## 3. File và thư mục liên quan

```text
scripts/
├── restore_full.sh
└── check_restore.sh
restore-work/
└── full/
    └── <backup_id>/
        ├── shard-1/
        │   ├── manifest.json
        │   ├── backup.dump.part-0000
        │   ├── backup.dump.part-0001
        │   └── backup.dump
        └── shard-2/
            ├── manifest.json
            ├── backup.dump.part-0000
            ├── backup.dump.part-0001
            └── backup.dump
```

`restore-work/` là thư mục staging local và đã được ignore bởi Git.

## 4. Quy trình restore

Khởi động các service:

```bash
docker compose up -d
```

Restore từ backup id cụ thể:

```bash
bash scripts/restore/restore_full.sh --backup-id 2026-05-28T05-44-48Z
```

Kiểm tra restore:

```bash
bash scripts/restore/check_restore.sh --backup-id 2026-05-28T05-44-48Z
```

## 5. Quy trình nội bộ của script

Với từng shard:

1. Tải `manifest.json` và chunks từ MinIO.
2. Kiểm tra checksum từng chunk.
3. Ghép chunks thành `backup.dump`.
4. So sánh SHA-256 của `backup.dump` với `dump_sha256` trong manifest.
5. Xóa schema `public` trong restore database.
6. Chạy `pg_restore` vào restore database.
7. Kiểm tra lại số bản ghi và quy tắc phân mảnh.

## 6. Tiêu chí hoàn thành

Giai đoạn 4 được xem là hoàn thành khi:

- Restore `shard-1` thành công.
- Restore `shard-2` thành công.
- `record_count` sau restore khớp với manifest.
- `invalid_records=0` trên cả hai restore shard.
- `min_created_at` và `max_created_at` sau restore khớp với manifest.

## 7. Đầu ra sau giai đoạn này

Sau Giai đoạn 4, repository có thêm:

```text
config/postgres-restore-shard-1.env
config/postgres-restore-shard-2.env
docs/giai_doan_4_restore.md
scripts/restore/restore_full.sh
scripts/restore/check_restore.sh
reports/giai_doan_4_restore.md
```
