# Báo Cáo Giai Đoạn 2: Dữ Liệu Và Phân Mảnh

## 1. Mục tiêu kiểm tra

Giai đoạn 2 cần xác nhận hệ thống có thể:

- Sinh dataset `Financial_Logs` khoảng 500MB.
- Chia dữ liệu thành 2 file CSV theo quy tắc phân mảnh ngang.
- Import dữ liệu vào 2 PostgreSQL shard.
- Kiểm tra không có bản ghi nằm sai shard.

## 2. Lệnh đã chạy

Do phiên terminal hiện tại chưa reload group `docker`, các lệnh Docker được chạy qua `sg docker -c`.

```bash
sg docker -c 'docker compose up -d'
sg docker -c 'bash scripts/env/check_services.sh'
sg docker -c 'bash scripts/env/init_schema.sh'
python3 scripts/data/generate_financial_logs.py --target-size-mb 500 --progress-interval 250000
sg docker -c 'bash scripts/data/import_financial_logs.sh --truncate'
sg docker -c 'bash scripts/data/check_shards.sh'
```

## 3. Kết quả sinh dữ liệu

Manifest: `data/generated/financial_logs_manifest.json`

```text
target_size_mb=500.0
total_size_bytes=524288098
total_records=3953940
seed=125
```

Phân bố theo shard:

```text
shard-1:
  account_id_mod=0
  records=1977334
  size_bytes=262191896
  file=data/generated/financial_logs_shard_1.csv

shard-2:
  account_id_mod=1
  records=1976606
  size_bytes=262096202
  file=data/generated/financial_logs_shard_2.csv
```

Dung lượng thư mục dữ liệu:

```text
data/generated = 501M
```

## 4. Kết quả import

Import vào `postgres-shard-1`:

```text
COPY 1977334
```

Import vào `postgres-shard-2`:

```text
COPY 1976606
```

Tổng số bản ghi đã import:

```text
1977334 + 1976606 = 3953940
```

Kết quả khớp với manifest sinh dữ liệu.

## 5. Kết quả kiểm tra phân mảnh

`postgres-shard-1`:

```text
expected_account_id_mod=0
total_records=1977334
invalid_records=0
min_created_at=2026-01-01 00:00:01+00
max_created_at=2026-02-15 18:18:59+00
```

`postgres-shard-2`:

```text
expected_account_id_mod=1
total_records=1976606
invalid_records=0
min_created_at=2026-01-01 00:00:00+00
max_created_at=2026-02-15 18:18:57+00
```

Kết luận:

- Không có bản ghi sai shard.
- Tổng số bản ghi trong database khớp với manifest.
- Timestamp `created_at` đã có đủ để phục vụ các bước backup, restore và đo RPO sau này.

## 6. Trạng thái môi trường sau kiểm tra

Các service đang chạy:

```text
minio: running
postgres-shard-1: running, healthy
postgres-shard-2: running, healthy
```

Dung lượng Docker sau import:

```text
Images: 721.3MB
Local Volumes: 2.701GB
```

## 7. Kết luận

Giai đoạn 2 đã hoàn thành theo tiêu chí:

- Dataset khoảng 500MB đã được sinh thành công.
- Dữ liệu đã được chia theo đúng `account_id % 2`.
- Dữ liệu đã được import vào 2 PostgreSQL shard.
- Kiểm tra phân mảnh trả về `invalid_records=0` trên cả hai shard.

Repository không commit CSV/manifest trong `data/generated/` vì các file này được ignore bởi `.gitignore`.
