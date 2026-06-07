# Giai Đoạn 1: Khởi Tạo Môi Trường

## 1. Mục tiêu

Giai đoạn 1 tập trung dựng nền hạ tầng tối thiểu để các giai đoạn sau có thể triển khai backup, restore, PITR và đo RPO.

Kết quả cần đạt:

- Có môi trường Docker Compose chạy được cục bộ.
- Có 2 PostgreSQL node đại diện cho 2 shard dữ liệu.
- Có MinIO làm S3-compatible object storage.
- Có bucket dùng để lưu backup.
- Có schema ban đầu cho bảng `financial_logs`.
- Có cấu trúc thư mục cơ bản cho config, database, scripts, services và reports.

Giai đoạn này chưa cần sinh đủ dataset 500MB, chưa cần backup thật, chưa cần restore thật. Các phần đó sẽ làm ở các giai đoạn sau.

## 2. Phạm vi công việc

### 2.1. Tạo cấu trúc thư mục nền

Cần tạo các thư mục sau:

```text
config/
database/
services/
scripts/
minio/
reports/
diagrams/
```

Vai trò từng thư mục:

- `config/`: chứa biến môi trường cho PostgreSQL, MinIO và các service phụ trợ.
- `database/`: chứa schema SQL, tài liệu chiến lược phân mảnh và seed data mẫu.
- `services/`: chứa source code cho các service sau này như backup-controller, restore-controller, log-generator.
- `scripts/`: chứa script vận hành như init bucket, kiểm tra kết nối, backup, restore.
- `minio/`: chứa policy hoặc cấu hình riêng cho MinIO nếu cần.
- `reports/`: chứa báo cáo thí nghiệm và kết quả đo RPO.
- `diagrams/`: chứa sơ đồ kiến trúc.

### 2.2. Tạo Docker Compose

File cần tạo:

```text
docker-compose.yml
```

Các service tối thiểu:

- `postgres-shard-1`
- `postgres-shard-2`
- `minio`
- `minio-init`

Vai trò:

- `postgres-shard-1`: database node thứ nhất, lưu một phần dữ liệu `financial_logs`.
- `postgres-shard-2`: database node thứ hai, lưu phần dữ liệu còn lại.
- `minio`: object storage tương thích S3.
- `minio-init`: container chạy một lần để tạo bucket backup trong MinIO.

### 2.3. Cấu hình PostgreSQL shards

Mỗi PostgreSQL shard nên có:

- Database name: `financial_logs_db`.
- User: `postgres`.
- Password: đọc từ file env trong `config/`.
- Volume riêng để dữ liệu không mất khi restart container.
- Port expose khác nhau trên host để dễ debug.

Đề xuất port:

```text
postgres-shard-1: 5433 -> 5432
postgres-shard-2: 5434 -> 5432
```

Đề xuất volume:

```text
postgres_shard_1_data
postgres_shard_2_data
```

Ghi chú cho PITR:

- Ở Giai đoạn 1 có thể chưa bật WAL archiving ngay.
- Tuy nhiên nên thiết kế cấu hình PostgreSQL sao cho Giai đoạn 5 có thể bổ sung `archive_mode`, `archive_command` và WAL archive volume mà không phải thay đổi toàn bộ kiến trúc.

### 2.4. Cấu hình MinIO

MinIO cần có:

- Access key.
- Secret key.
- Data volume riêng.
- Console port để xem bucket qua trình duyệt.
- Bucket mặc định để lưu backup.

Đề xuất port:

```text
MinIO API: 9000
MinIO Console: 9001
```

Tên bucket đề xuất:

```text
disaster-recovery-backups
```

Các object backup sau này sẽ được lưu theo cấu trúc:

```text
disaster-recovery-backups/
├── shard-1/
├── shard-2/
└── wal/
```

### 2.5. Tạo schema database ban đầu

File cần tạo:

```text
database/schema.sql
```

Bảng chính:

```sql
CREATE TABLE IF NOT EXISTS financial_logs (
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

Index đề xuất:

```sql
CREATE INDEX IF NOT EXISTS idx_financial_logs_account_id
ON financial_logs(account_id);

CREATE INDEX IF NOT EXISTS idx_financial_logs_created_at
ON financial_logs(created_at);
```

Lý do:

- `account_id` phục vụ phân mảnh ngang.
- `created_at` phục vụ kiểm tra dữ liệu mới nhất sau restore và đo RPO.

### 2.6. Tạo tài liệu chiến lược phân mảnh

File cần tạo:

```text
database/shard_strategy.md
```

Nội dung cần mô tả:

- Hệ thống dùng phân mảnh ngang.
- `shard-1` nhận bản ghi có `account_id % 2 = 0`.
- `shard-2` nhận bản ghi có `account_id % 2 = 1`.
- Khi sinh hoặc import dữ liệu, dữ liệu phải được route đúng shard.
- Sau restore, kiểm tra lại invariant phân mảnh để đảm bảo không ghi sai node.

### 2.7. Script kiểm tra môi trường

Nên tạo các script sau:

```text
scripts/env/check_services.sh
scripts/env/init_schema.sh
```

`check_services.sh` cần kiểm tra:

- Container PostgreSQL shard 1 đang chạy.
- Container PostgreSQL shard 2 đang chạy.
- Container MinIO đang chạy.
- MinIO bucket đã tồn tại.
- Có thể kết nối tới từng PostgreSQL shard.

`init_schema.sh` cần:

- Chạy `database/schema.sql` trên `postgres-shard-1`.
- Chạy `database/schema.sql` trên `postgres-shard-2`.
- Báo lỗi nếu một shard init thất bại.

## 3. Biến môi trường đề xuất

Các file env nên đặt trong `config/`.

```text
config/postgres-shard-1.env
config/postgres-shard-2.env
config/minio.env
```

Ví dụ biến PostgreSQL:

```env
POSTGRES_DB=financial_logs_db
POSTGRES_USER=postgres
POSTGRES_PASSWORD=postgres
```

Ví dụ biến MinIO:

```env
MINIO_ROOT_USER=minioadmin
MINIO_ROOT_PASSWORD=minioadmin
MINIO_BUCKET=disaster-recovery-backups
```

Ghi chú: mật khẩu mặc định chỉ dùng cho demo local. Nếu triển khai thật, không được commit secret thật vào repository.

## 4. Tiêu chí hoàn thành

Giai đoạn 1 được xem là hoàn thành khi:

- Chạy được `docker compose up -d`.
- Cả 2 PostgreSQL shard ở trạng thái healthy hoặc có thể kết nối được.
- MinIO chạy được và truy cập được console.
- Bucket `disaster-recovery-backups` được tạo tự động.
- Chạy được schema trên cả 2 shard.
- Bảng `financial_logs` tồn tại trên cả 2 shard.
- Có script kiểm tra nhanh trạng thái môi trường.

## 5. Lệnh vận hành dự kiến

Các lệnh này sẽ được dùng sau khi triển khai file thật:

```bash
docker compose up -d
bash scripts/env/check_services.sh
bash scripts/env/init_schema.sh
docker compose ps
```

Lệnh kiểm tra bảng trên từng shard:

```bash
docker compose exec postgres-shard-1 psql -U postgres -d financial_logs_db -c "\\dt"
docker compose exec postgres-shard-2 psql -U postgres -d financial_logs_db -c "\\dt"
```

## 6. Rủi ro và quyết định kỹ thuật

Các điểm cần chú ý:

- Không nên làm PITR ngay ở Giai đoạn 1, vì sẽ làm tăng độ phức tạp trước khi có backup/restore cơ bản.
- Cần đặt tên service, volume và bucket nhất quán từ đầu vì các script sau này sẽ phụ thuộc vào các tên này.
- Cần tách env file để khi đổi password, port hoặc bucket không phải sửa nhiều script.
- Nếu máy yếu, dataset 500MB nên sinh ở Giai đoạn 2 sau khi đã xác nhận môi trường chạy ổn.

## 7. Đầu ra sau giai đoạn này

Sau Giai đoạn 1, repository dự kiến có thêm:

```text
docker-compose.yml
config/
├── minio.env
├── postgres-shard-1.env
└── postgres-shard-2.env
database/
├── schema.sql
└── shard_strategy.md
scripts/
├── check_services.sh
└── init_schema.sh
```

Các file này là nền để triển khai Giai đoạn 2: dữ liệu và phân mảnh.
