# Báo Cáo Giai Đoạn 3: Backup Phân Tán

## 1. Mục tiêu kiểm tra

Giai đoạn 3 cần xác nhận hệ thống có thể:

- Backup full từng PostgreSQL shard.
- Chia file backup thành các chunk.
- Tạo manifest chứa metadata và checksum.
- Upload chunks và manifest lên MinIO bucket `disaster-recovery-backups`.

## 2. Lệnh đã chạy

Do phiên Codex hiện tại chưa nhận trực tiếp group `docker`, các lệnh Docker được chạy qua `sg docker -c`.

```bash
sg docker -c 'bash scripts/backup/backup_full.sh'
```

Backup id:

```text
2026-05-28T05-44-48Z
```

Chunk size:

```text
64 MiB
```

## 3. Kết quả backup shard-1

Local manifest:

```text
backups/full/2026-05-28T05-44-48Z/shard-1/manifest.json
```

Thông tin chính:

```text
record_count=1977334
dump_size_bytes=93054760
chunk_count=2
s3_prefix=shard-1/full/2026-05-28T05-44-48Z
```

Chunks:

```text
backup.dump.part-0000 = 67108864 bytes
backup.dump.part-0001 = 25945896 bytes
```

Objects trên MinIO:

```text
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/backup.dump.part-0000
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/backup.dump.part-0001
disaster-recovery-backups/shard-1/full/2026-05-28T05-44-48Z/manifest.json
```

## 4. Kết quả backup shard-2

Local manifest:

```text
backups/full/2026-05-28T05-44-48Z/shard-2/manifest.json
```

Thông tin chính:

```text
record_count=1976606
dump_size_bytes=93027339
chunk_count=2
s3_prefix=shard-2/full/2026-05-28T05-44-48Z
```

Chunks:

```text
backup.dump.part-0000 = 67108864 bytes
backup.dump.part-0001 = 25918475 bytes
```

Objects trên MinIO:

```text
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/backup.dump.part-0000
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/backup.dump.part-0001
disaster-recovery-backups/shard-2/full/2026-05-28T05-44-48Z/manifest.json
```

## 5. Kiểm tra integrity

Kiểm tra ghép các chunk theo thứ tự trong manifest và so sánh SHA-256 với `dump_sha256`:

```text
shard-1: recomposed_sha256=OK
shard-2: recomposed_sha256=OK
```

Điều này xác nhận quá trình split chunk local không làm thay đổi nội dung backup gốc.

## 6. Dung lượng

Local backup staging:

```text
backups/full/2026-05-28T05-44-48Z = 355M
```

Docker sau khi upload backup vào MinIO:

```text
Images: 721.3MB
Local Volumes: 2.887GB
```

## 7. Kết luận

Giai đoạn 3 đã hoàn thành theo tiêu chí:

- `shard-1` backup thành công.
- `shard-2` backup thành công.
- Mỗi shard có 2 chunk.
- Mỗi shard có `manifest.json` chứa metadata và checksum.
- Chunks và manifest đã được upload lên MinIO.
- Không upload nguyên `backup.dump` lên MinIO; file dump gốc chỉ giữ ở local staging để kiểm tra.

Backup này là đầu vào trực tiếp cho Giai đoạn 4: restore từ MinIO.
