# Giai Đoạn 5: PITR Và RPO

## 1. Mục tiêu

Giai đoạn 5 đo Recovery Point Objective (RPO) dựa trên hệ thống backup/restore đã hoàn thành ở các giai đoạn trước.

Trong bản triển khai chắc chắn này, hệ thống dùng **full backup đã có** để mô phỏng kịch bản crash sau backup:

1. Có full backup tại thời điểm `T_backup`.
2. Sinh thêm dữ liệu mới sau backup.
3. Giả lập crash tại `T_crash`.
4. Restore từ full backup gần nhất.
5. Đo lượng dữ liệu bị mất.

## 2. Phạm vi triển khai

Làm trong giai đoạn này:

- Sinh thêm delta records sau dữ liệu hiện tại.
- Append delta vào 2 shard gốc theo đúng quy tắc phân mảnh.
- Restore lại từ backup full cũ vào restore shards.
- Tính `Lost records`.
- Tính RPO theo thời gian.
- Tạo report kết quả.

Không làm trong bản chắc chắn này:

- WAL archiving.
- Physical base backup.
- Replay WAL tới timestamp cụ thể.

Lý do: WAL/PITR đúng nghĩa phức tạp hơn đáng kể và dễ phát sinh lỗi cấu hình. Bản này tập trung vào metric RPO, là yêu cầu trực tiếp của đề bài.

## 3. Công thức đo

Theo số bản ghi:

```text
Lost records = source_records_at_crash - restored_records
```

Theo thời gian:

```text
RPO = T_crash - T_latest_recovered_data
```

Trong đó:

- `T_crash`: timestamp mới nhất của dữ liệu trên shard gốc sau khi append delta.
- `T_latest_recovered_data`: timestamp mới nhất của dữ liệu restore từ full backup.

## 4. Script chính

```text
scripts/experiments/measure_rpo.sh
```

Ví dụ chạy:

```bash
bash scripts/experiments/measure_rpo.sh --backup-id 2026-05-28T05-44-48Z
```

Tùy chỉnh số record sinh thêm:

```bash
bash scripts/experiments/measure_rpo.sh --backup-id 2026-05-28T05-44-48Z --delta-records 10000
```

## 5. Quy trình nội bộ

Script thực hiện:

1. Kiểm tra services đang chạy.
2. Lấy count và max timestamp hiện tại trên 2 shard gốc.
3. Sinh delta records bắt đầu từ `max_created_at + 1 second`.
4. Import delta vào 2 shard gốc, không truncate.
5. Kiểm tra phân mảnh trên shard gốc.
6. Restore full backup vào 2 restore shards.
7. Kiểm tra restore.
8. Tính RPO và lost records.
9. Ghi report vào `reports/`.

## 6. Tiêu chí hoàn thành

Giai đoạn 5 được xem là hoàn thành khi:

- Delta records được append thành công vào shard gốc.
- Restore từ full backup vẫn thành công.
- `Lost records` được tính rõ ràng.
- RPO theo thời gian được tính rõ ràng.
- Có report kết quả trong `reports/`.

## 7. Giới hạn kỹ thuật

Kết quả đo RPO trong bản này là RPO của chiến lược **full backup only**.

Ý nghĩa:

- Nếu crash xảy ra sau full backup nhưng trước backup kế tiếp, dữ liệu phát sinh trong khoảng đó bị mất khi restore từ full backup.
- RPO càng nhỏ nếu backup chạy càng thường xuyên.
- Nếu cần RPO gần 0 hơn, cần bổ sung WAL archiving/PITR đúng nghĩa.
