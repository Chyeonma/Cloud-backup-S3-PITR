# Tổng Quan Đồ Án

## 1. Nội dung đề bài

Chủ đề trong `Main_quest.md`:

> Cloud-Native Backup/Restore: "Disaster Recovery S3"

- Dataset: `Financial_Logs` khoảng 500MB.
- Nhiệm vụ: tự động hóa backup phân tán bằng cách chia database thành các chunk và upload lên bucket S3-compatible, ví dụ MinIO.
- Phân tích: kiểm thử Point-in-Time Recovery (PITR).
- Metric: Recovery Point Objective (RPO), tức lượng dữ liệu bị mất nếu crash xảy ra giữa các lần backup.

## 2. Mục tiêu hệ thống

Xây dựng một hệ thống demo có khả năng:

- Lưu trữ dataset `Financial_Logs` trên nhiều database node theo mô hình phân tán.
- Tự động backup dữ liệu từ từng node.
- Nén và chia backup thành nhiều chunk.
- Upload các chunk lên MinIO theo giao thức S3-compatible.
- Lưu metadata/manifest để phục vụ restore.
- Giả lập crash và thực hiện Point-in-Time Recovery.
- Đo RPO để đánh giá mức độ mất dữ liệu.

## 3. Kiến trúc tổng quan

Hệ thống đề xuất gồm các thành phần:

- `db-shard-1`, `db-shard-2`: các PostgreSQL node lưu trữ dữ liệu `financial_logs`.
- `minio`: object storage S3-compatible dùng để lưu backup chunks, WAL/archive logs và manifest.
- `backup-controller`: script hoặc service điều phối backup trên các shard.
- `restore-controller`: script hoặc service tải backup từ MinIO và restore database.
- `log-generator`: thành phần sinh log/giao dịch tài chính liên tục để mô phỏng hệ thống đang chạy.
- `experiment-runner`: thành phần chạy kịch bản crash, restore PITR và đo RPO.

Sơ đồ logic:

```text
+----------------+       +-------------------+
| log-generator  | ----> | PostgreSQL Shards |
+----------------+       | shard-1, shard-2  |
                         +---------+---------+
                                   |
                                   v
                         +-------------------+
                         | backup-controller |
                         +---------+---------+
                                   |
                         backup chunks + manifest
                                   |
                                   v
                         +-------------------+
                         |       MinIO       |
                         | S3-compatible     |
                         +---------+---------+
                                   |
                                   v
                         +-------------------+
                         | restore-controller|
                         +---------+---------+
                                   |
                                   v
                         +-------------------+
                         | PITR + RPO report |
                         +-------------------+
```

## 4. Mô hình phân tán

Để phù hợp với môn Cơ Sở Dữ Liệu Phân Tán, hệ thống nên dùng phân mảnh ngang.

Bảng chính:

```sql
financial_logs(
    id BIGSERIAL PRIMARY KEY,
    transaction_id UUID NOT NULL,
    account_id BIGINT NOT NULL,
    region VARCHAR(32) NOT NULL,
    amount NUMERIC(18, 2) NOT NULL,
    currency CHAR(3) NOT NULL,
    transaction_type VARCHAR(32) NOT NULL,
    status VARCHAR(32) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL
);
```

Chiến lược phân mảnh đề xuất:

- `shard-1`: lưu các bản ghi có `account_id % 2 = 0`.
- `shard-2`: lưu các bản ghi có `account_id % 2 = 1`.

Lý do chọn cách này:

- Đơn giản để cài đặt và giải thích.
- Dễ kiểm tra dữ liệu sau restore.
- Phù hợp với demo 2 node trên Docker Compose.

## 5. Backup design

Mỗi lần backup cần tạo một snapshot nhất quán cho từng shard.

Quy trình backup:

1. Xác định timestamp backup.
2. Chạy backup trên từng PostgreSQL shard.
3. Nén file backup.
4. Chia file backup thành các chunk có kích thước cố định.
5. Tính checksum cho từng chunk.
6. Upload chunk lên MinIO.
7. Ghi manifest chứa thông tin backup.

Ví dụ cấu trúc object trên MinIO:

```text
s3://disaster-recovery-backups/
├── shard-1/
│   └── full/
│       └── 2026-05-28T10-00-00Z/
│           ├── backup.part-000
│           ├── backup.part-001
│           └── manifest.json
├── shard-2/
│   └── full/
│       └── 2026-05-28T10-00-00Z/
│           ├── backup.part-000
│           ├── backup.part-001
│           └── manifest.json
└── wal/
    ├── shard-1/
    └── shard-2/
```

Manifest nên có các thông tin:

```json
{
  "backup_id": "2026-05-28T10-00-00Z",
  "shard": "shard-1",
  "database": "financial_logs",
  "backup_type": "full",
  "created_at": "2026-05-28T10:00:00Z",
  "chunk_size_mb": 64,
  "chunks": [
    {
      "name": "backup.part-000",
      "checksum_sha256": "..."
    }
  ],
  "record_count": 1000000,
  "min_created_at": "2026-05-01T00:00:00Z",
  "max_created_at": "2026-05-28T10:00:00Z"
}
```

## 6. Restore và PITR

Point-in-Time Recovery cần khôi phục database về một thời điểm cụ thể.

Quy trình restore:

1. Chọn thời điểm cần restore `T_restore`.
2. Tìm full backup gần nhất trước `T_restore`.
3. Tải manifest và các chunks từ MinIO.
4. Kiểm tra checksum.
5. Ghép chunk thành file backup gốc.
6. Restore từng shard.
7. Replay WAL/archive log nếu triển khai PITR bằng WAL.
8. Kiểm tra dữ liệu sau restore.

Trong phiên bản demo ban đầu, có thể làm theo hai mức:

- Mức 1: restore từ full backup gần nhất, đo RPO theo khoảng cách từ crash đến backup gần nhất.
- Mức 2: bổ sung WAL archiving để restore đến gần đúng thời điểm crash hơn.

## 7. Đo RPO

RPO là lượng dữ liệu có nguy cơ bị mất khi hệ thống crash.

Công thức theo thời gian:

```text
RPO = T_crash - T_latest_recovered_data
```

Trong đó:

- `T_crash`: thời điểm giả lập crash.
- `T_latest_recovered_data`: timestamp mới nhất của dữ liệu sau khi restore.

Công thức theo số bản ghi:

```text
Lost records = records_before_crash - records_after_restore
```

Báo cáo nên gồm:

- Thời điểm backup gần nhất.
- Thời điểm crash.
- Thời điểm dữ liệu mới nhất sau restore.
- RPO theo giây/phút.
- Số bản ghi bị mất.
- Nhận xét ảnh hưởng của tần suất backup/WAL tới RPO.

## 8. Cấu trúc thư mục đề xuất

```text
.
├── Main_quest.md
├── tong_quan.md
├── docs/
│   ├── giai_doan_1_khoi_tao_moi_truong.md
│   ├── giai_doan_2_du_lieu_va_phan_manh.md
│   ├── giai_doan_3_backup_phan_tan.md
│   ├── giai_doan_4_restore.md
│   └── giai_doan_5_pitr_va_rpo.md
├── data/
│   └── generated/
│       ├── financial_logs_shard_1.csv
│       ├── financial_logs_shard_2.csv
│       └── financial_logs_manifest.json
├── docker-compose.yml
├── README.md
├── config/
│   ├── minio.env
│   ├── postgres-shard-1.env
│   ├── postgres-shard-2.env
│   ├── postgres-restore-shard-1.env
│   └── postgres-restore-shard-2.env
├── database/
│   ├── schema.sql
│   ├── shard_strategy.md
│   └── seed_financial_logs.sql
├── services/
│   ├── backup-controller/
│   ├── restore-controller/
│   ├── log-generator/
│   └── experiment-runner/
├── scripts/
│   ├── check_services.sh
│   ├── init_schema.sh
│   ├── generate_financial_logs.py
│   ├── import_financial_logs.sh
│   ├── check_shards.sh
│   ├── backup_full.sh
│   ├── split_chunks.sh
│   ├── restore_full.sh
│   ├── check_restore.sh
│   ├── measure_rpo.sh
│   ├── backup_base.sh
│   ├── sync_wal_to_minio.sh
│   ├── restore_pitr.sh
│   ├── continuous_ingest.sh
│   └── daily_backup_scheduler.sh
├── minio/
│   └── bucket-policy.json
├── reports/
│   ├── giai_doan_2_du_lieu_va_phan_manh.md
│   ├── giai_doan_3_backup_phan_tan.md
│   ├── giai_doan_4_restore.md
│   ├── giai_doan_5_rpo_rpo-full-backup-10000.md
│   ├── tong_ket_tien_do_hien_tai.md
│   ├── architecture.md
│   ├── pitr_experiment.md
│   └── rpo_results.md
└── diagrams/
    └── architecture.drawio
```

## 9. Lộ trình triển khai

Mỗi giai đoạn nên có một file mô tả chi tiết trong thư mục `docs/`. Khi thay đổi phạm vi, kiến trúc hoặc tiêu chí hoàn thành của một giai đoạn, cần cập nhật file tương ứng trong `docs/` và đồng bộ lại `tong_quan.md` nếu thay đổi ảnh hưởng đến kiến trúc tổng thể.

### Giai đoạn 1: Khởi tạo môi trường

Chi tiết: `docs/giai_doan_1_khoi_tao_moi_truong.md`.

- Tạo `docker-compose.yml`.
- Chạy 2 PostgreSQL shard.
- Chạy MinIO.
- Tạo bucket backup.
- Tạo schema `financial_logs`.

### Giai đoạn 2: Dữ liệu và phân mảnh

Chi tiết: `docs/giai_doan_2_du_lieu_va_phan_manh.md`.

- Sinh hoặc import dataset `Financial_Logs` khoảng 500MB.
- Phân phối dữ liệu vào 2 shard.
- Viết script kiểm tra số lượng bản ghi trên từng shard.

### Giai đoạn 3: Backup phân tán

Chi tiết: `docs/giai_doan_3_backup_phan_tan.md`.

- Viết script backup từng shard.
- Nén backup.
- Chia chunk.
- Upload lên MinIO.
- Tạo manifest.

### Giai đoạn 4: Restore

Chi tiết: `docs/giai_doan_4_restore.md`.

- Tải chunks từ MinIO.
- Kiểm tra checksum.
- Ghép chunks.
- Restore database.
- Đối chiếu số lượng bản ghi và timestamp.

### Giai đoạn 5: PITR và RPO

Chi tiết: `docs/giai_doan_5_pitr_va_rpo.md`.

- Bản chắc chắn đã triển khai: đo RPO với full backup gần nhất.
- Sinh thêm dữ liệu sau backup để mô phỏng crash.
- Restore từ full backup vào restore shards.
- Đo RPO theo thời gian và số bản ghi bị mất.
- Báo cáo kết quả tại `reports/giai_doan_5_rpo_rpo-full-backup-10000.md`.

### Giai đoạn 6: PITR đúng nghĩa bằng WAL

Chi tiết: `docs/giai_doan_6_pitr_wal.md`.

- Bật WAL archiving trên từng source shard.
- Tạo physical base backup bằng `pg_basebackup`.
- Upload base backup chunks và WAL archive lên MinIO.
- Restore từ base backup và replay WAL tới `recovery_target_time`.
- Đo RPO bằng `scripts/experiments/measure_rpo_wal.sh`.

## 10. Hướng tiếp cận để làm đồ án

Nên xây dựng theo hướng demo chạy được trước, sau đó tăng độ dày kỹ thuật:

1. Ban đầu: full backup + chunk + upload MinIO + restore.
2. Tiếp theo: thêm sinh dữ liệu liên tục và crash simulation.
3. Sau đó: thêm WAL archiving/PITR bằng physical base backup.
4. Cuối cùng: viết báo cáo đánh giá RPO với các tần suất backup khác nhau.

File này là tài liệu tổng quan. Nếu kiến trúc, cách chia shard, công cụ hoặc kịch bản thí nghiệm thay đổi, cần cập nhật file này trước để giữ cho toàn bộ đồ án dễ đọc và nhất quán.
