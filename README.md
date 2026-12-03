# Chống Quên — codebase hợp nhất

Bản hợp nhất lấy `batcan` làm nền vì đã chứa hệ thống thẻ thường và phần mở rộng hộp xe. Đây là bản source tích hợp; hai thư mục nguồn gốc không bị sửa.

## Thành phần
- `client/`: Flutter Android/web, quản lý nhóm/thẻ, ghép BLE, lịch sử, bản đồ và hộp xe.
- `firmware/`: ESP32-C3 ordinary/special, BLE, chống quên offline, claim/ownership; `cqv*` cho hộp xe A7677S và Wi‑Fi.
- `supabase/`: migrations, RLS/RPC và Edge Functions `cq-ownership`, `cq-vehicle`.
- `docs/`: hướng dẫn vận hành, cấu hình, giao thức, wiring và kiểm thử.
- `AI_TACH_RIENG/`: kết quả phân loại nội dung AI.

## Nguồn và hợp nhất
`bodoi` chứa nền thẻ BLE thường. `batcan` là nhánh mở rộng được chọn làm nguồn tích hợp; phần vehicle mới trong `batcan` không có ở `bodoi`. Không chép đè hai cây theo timestamp. File trùng dùng phiên bản `batcan`; tài liệu riêng `bodoi` không chép nếu không cần cho hệ thống tích hợp.

## Kiểm thử nhanh
Đọc `client/README.md`, `firmware/README.md`, `supabase/README.md` trước khi chạy. Cần Flutter/PlatformIO/ESP-IDF và dependencies tương ứng. Test/build local không xác nhận Google OAuth, Supabase production, LTE/GNSS, BLE hay phần cứng thật.

## Chưa đưa vào cây này
Build/cache, APK/BIN artifacts, local Supabase link state, `.hermes` plans, ghi chú phỏng vấn TXT riêng tư. Bản nguồn gốc giữ nguyên. Không đưa secrets vào Git.
