# Giai Đoạn 2: Dữ Liệu Và Phân Mảnh

## 1. Mục tiêu

Giai đoạn 2 tập trung tạo dataset `Financial_Logs` khoảng 500MB và nạp dữ liệu vào 2 PostgreSQL shard theo đúng chiến lược phân mảnh ngang.

Kết quả cần đạt:

- Có script sinh dữ liệu `financial_logs` dạng CSV.
- Dataset được chia thành 2 file tương ứng với `shard-1` và `shard-2`.
- Dữ liệu được import vào 2 PostgreSQL shard.
- Có script kiểm tra số lượng bản ghi và xác nhận dữ liệu nằm đúng shard.

## 2. Phạm vi

Dataset của đề bài cố định ở mức 500MB. Vì vậy giai đoạn này không triển khai dynamic sharding, auto-scaling hoặc partition phức tạp.

Phạm vi triển khai:

- Sinh dữ liệu local bằng Python chuẩn.
- Route bản ghi theo `account_id % 2`.
- Import CSV vào PostgreSQL bằng `psql \copy`.
- Kiểm tra phân mảnh sau import.

Không làm ở giai đoạn này:

- Backup dữ liệu lên MinIO.
- Restore dữ liệu.
- PITR/WAL archiving.
- Đo RPO.

## 3. File và thư mục liên quan

```text
data/
└── generated/
    ├── financial_logs_shard_1.csv
    ├── financial_logs_shard_2.csv
    └── financial_logs_manifest.json
scripts/
├── generate_financial_logs.py
├── import_financial_logs.sh
└── check_shards.sh
database/
└── shard_strategy.md
```

Ghi chú:

- `data/generated/*.csv` và manifest sinh ra sẽ bị ignore bởi Git vì dataset lớn.
- Chỉ commit script và tài liệu, không commit dataset 500MB.

## 4. Cấu trúc dữ liệu sinh ra

Script sinh CSV theo đúng các cột cần import vào bảng `financial_logs`, không bao gồm cột `id` vì PostgreSQL tự sinh `BIGSERIAL`.

Các cột CSV:

```text
transaction_id,account_id,region,amount,currency,transaction_type,status,created_at,updated_at
```

Ý nghĩa:

- `transaction_id`: UUID giả lập cho mỗi giao dịch.
- `account_id`: khóa dùng để phân mảnh.
- `region`: khu vực giao dịch.
- `amount`: số tiền giao dịch.
- `currency`: loại tiền tệ.
- `transaction_type`: loại giao dịch.
- `status`: trạng thái giao dịch.
- `created_at`: thời điểm tạo giao dịch.
- `updated_at`: thời điểm cập nhật giao dịch.

## 5. Quy tắc phân mảnh

Quy tắc giữ nguyên như tài liệu tổng quan:

```text
shard-1: account_id % 2 = 0
shard-2: account_id % 2 = 1
```

Script sinh dữ liệu sẽ ghi trực tiếp từng bản ghi vào file CSV tương ứng:

- `data/generated/financial_logs_shard_1.csv`
- `data/generated/financial_logs_shard_2.csv`

## 6. Quy trình thực hiện

### 6.1. Khởi động môi trường

```bash
docker compose up -d
bash scripts/env/check_services.sh
bash scripts/env/init_schema.sh
```

### 6.2. Sinh dataset 500MB

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 500
```

Nếu chỉ muốn test nhanh với dataset nhỏ:

```bash
python3 scripts/data/generate_financial_logs.py --target-size-mb 5
```

### 6.3. Import dữ liệu vào shards

```bash
bash scripts/data/import_financial_logs.sh --truncate
```

Tùy chọn `--truncate` sẽ xóa dữ liệu cũ trong bảng `financial_logs` trên cả 2 shard trước khi import.

### 6.4. Kiểm tra phân mảnh

```bash
bash scripts/data/check_shards.sh
```

Script cần kiểm tra:

- Tổng số bản ghi trên từng shard.
- Số bản ghi sai shard.
- `MIN(created_at)` và `MAX(created_at)` để phục vụ các bước backup/restore/RPO sau này.

## 7. Tiêu chí hoàn thành

Giai đoạn 2 được xem là hoàn thành khi:

- Sinh được dataset CSV khoảng 500MB.
- Import được dữ liệu vào cả 2 shard.
- `shard-1` không có bản ghi `account_id % 2 <> 0`.
- `shard-2` không có bản ghi `account_id % 2 <> 1`.
- Có thể đọc được số lượng bản ghi và timestamp mới nhất trên từng shard.

## 8. Đầu ra sau giai đoạn này

Sau Giai đoạn 2, repository có thêm:

```text
.gitignore
data/
└── generated/
    └── .gitkeep
scripts/
├── generate_financial_logs.py
├── import_financial_logs.sh
└── check_shards.sh
docs/
└── giai_doan_2_du_lieu_va_phan_manh.md
```

Các dữ liệu CSV thực tế nằm trong `data/generated/` nhưng không commit vào repository.
