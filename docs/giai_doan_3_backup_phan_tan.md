# Giai Đoạn 3: Backup Phân Tán

## 1. Mục tiêu

Giai đoạn 3 triển khai backup full cho hệ thống dữ liệu phân tán đã có ở Giai đoạn 2.

Kết quả cần đạt:

- Backup từng PostgreSQL shard.
- Tạo file dump nhất quán bằng `pg_dump`.
- Chia file dump thành nhiều chunk.
- Tính SHA-256 checksum cho dump và từng chunk.
- Tạo `manifest.json` cho từng shard.
- Upload chunks và manifest lên MinIO bucket `disaster-recovery-backups`.

## 2. Phạm vi

Giai đoạn này chỉ làm full backup.

Chưa làm ở giai đoạn này:

- Restore dữ liệu.
- PITR bằng WAL.
- Đo RPO.
- Backup incremental.

Các phần đó sẽ triển khai ở Giai đoạn 4 và Giai đoạn 5.

## 3. File và thư mục liên quan

```text
scripts/
├── backup_full.sh
└── split_chunks.sh
backups/
└── full/
    └── <backup_id>/
        ├── shard-1/
        │   ├── backup.dump
        │   ├── backup.dump.part-0000
        │   └── manifest.json
        └── shard-2/
            ├── backup.dump
            ├── backup.dump.part-0000
            └── manifest.json
```

`backups/` là thư mục staging local và đã được ignore bởi Git.

Object trên MinIO:

```text
disaster-recovery-backups/
├── shard-1/
│   └── full/
│       └── <backup_id>/
│           ├── backup.dump.part-0000
│           └── manifest.json
└── shard-2/
    └── full/
        └── <backup_id>/
            ├── backup.dump.part-0000
            └── manifest.json
```

## 4. Backup format

Backup dùng:

```text
pg_dump --format=custom --compress=6
```

Lý do:

- Custom format phù hợp với `pg_restore` ở Giai đoạn 4.
- Có nén sẵn để giảm dung lượng upload.
- Có thể restore linh hoạt hơn plain SQL dump.

## 5. Manifest

Mỗi shard có một `manifest.json` riêng.

Manifest chứa:

- `backup_id`
- `backup_type`
- `created_at`
- `shard`
- `service`
- `database`
- `record_count`
- `min_created_at`
- `max_created_at`
- `dump_size_bytes`
- `dump_sha256`
- `chunk_size_mb`
- danh sách chunks gồm `name`, `size_bytes`, `checksum_sha256`
- `s3_bucket`
- `s3_prefix`

Manifest là metadata chính để Giai đoạn 4 restore đúng backup.

## 6. Quy trình chạy

Đảm bảo môi trường và dữ liệu đã sẵn sàng:

```bash
docker compose up -d
bash scripts/env/check_services.sh
bash scripts/data/check_shards.sh
```

Chạy full backup:

```bash
bash scripts/backup/backup_full.sh
```

Tùy chỉnh chunk size:

```bash
bash scripts/backup/backup_full.sh --chunk-size-mb 64
```

Chỉ tạo backup local, không upload MinIO:

```bash
bash scripts/backup/backup_full.sh --no-upload
```

Đặt `backup_id` cụ thể:

```bash
bash scripts/backup/backup_full.sh --backup-id 2026-05-28T12-00-00Z
```

## 7. Tiêu chí hoàn thành

Giai đoạn 3 được xem là hoàn thành khi:

- Tạo được full backup cho `shard-1`.
- Tạo được full backup cho `shard-2`.
- Mỗi backup được chia thành ít nhất một chunk.
- Mỗi shard có manifest chứa checksum.
- Chunks và manifest đã được upload lên MinIO.
- Có thể liệt kê object backup trong MinIO.

## 8. Kiểm tra sau backup

Liệt kê object trong MinIO:

```bash
docker compose run --rm --entrypoint /bin/sh minio-init -ec '
  mc alias set local http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"
  mc ls --recursive "local/$MINIO_BUCKET"
'
```

Kiểm tra manifest local:

```bash
python3 -m json.tool backups/full/<backup_id>/shard-1/manifest.json
python3 -m json.tool backups/full/<backup_id>/shard-2/manifest.json
```

## 9. Đầu ra sau giai đoạn này

Sau Giai đoạn 3, repository có thêm:

```text
docs/giai_doan_3_backup_phan_tan.md
scripts/backup/backup_full.sh
scripts/backup/split_chunks.sh
reports/giai_doan_3_backup_phan_tan.md
```

Các file backup thực tế nằm trong `backups/` và MinIO, không commit vào repository.
