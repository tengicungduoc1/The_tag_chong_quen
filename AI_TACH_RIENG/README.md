# Phần liên quan AI được tách riêng

Rà soát hai codebase `bodoi` và `batcan`: không thấy runtime AI/LLM, model, prompt, API AI hoặc dịch vụ suy luận trong luồng ứng dụng, firmware hay backend. Hệ thống hiện là Flutter + BLE/ESP32-C3 + Supabase; hộp xe dùng GNSS/LTE/Wi‑Fi.

Các tài liệu nghiên cứu/ghi chú nói về “giao diện không giống AI” là tiêu chí thẩm mỹ/ý kiến người dùng, không phải chức năng AI. Ghi chú phỏng vấn cá nhân và bản nháp phát triển không đưa vào cây code public. Mục này lưu kết quả phân loại để tránh nhầm tên `claim3` (claim, không phải AI).

Nếu sau này thêm tính năng AI, đặt mã nguồn, cấu hình, secrets và kiểm thử riêng; không nhúng khóa nhà cung cấp vào app/firmware.
