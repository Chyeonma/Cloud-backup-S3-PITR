# Chiến Lược Phân Mảnh

## 1. Phạm vi

Dataset của đề bài là `Financial_Logs` dung lượng 500MB. Trong phạm vi đồ án, hệ thống dùng 2 PostgreSQL shard cố định để thể hiện mô hình cơ sở dữ liệu phân tán. Không triển khai dynamic sharding hoặc mở rộng số shard tự động.

## 2. Kiểu phân mảnh

Hệ thống dùng phân mảnh ngang theo `account_id`.

Quy tắc định tuyến:

```text
shard-1: account_id % 2 = 0
shard-2: account_id % 2 = 1
```

Ý nghĩa:

- Mỗi bản ghi `financial_logs` chỉ nằm trên một shard.
- Hai shard có cùng schema.
- Ứng dụng hoặc script sinh dữ liệu chịu trách nhiệm route bản ghi đúng shard.

## 3. Lý do chọn cách này

- Đơn giản để cài đặt trong Docker Compose.
- Dễ giải thích trong báo cáo.
- Dễ kiểm tra tính đúng đắn sau backup/restore.
- Đủ để đáp ứng yêu cầu môn học về lưu trữ dữ liệu trên nhiều node.

## 4. Kiểm tra tính đúng đắn

Script kiểm tra tự động:

```bash
bash scripts/data/check_shards.sh
```

Sau khi import hoặc sinh dữ liệu, cần kiểm tra:

```sql
-- Chạy trên shard-1, kết quả phải bằng 0.
SELECT COUNT(*) AS invalid_records
FROM financial_logs
WHERE account_id % 2 <> 0;

-- Chạy trên shard-2, kết quả phải bằng 0.
SELECT COUNT(*) AS invalid_records
FROM financial_logs
WHERE account_id % 2 <> 1;
```

Sau khi restore, cần chạy lại hai truy vấn trên để xác nhận dữ liệu vẫn nằm đúng shard.
