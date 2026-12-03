# Firmware ESP32-C3 · Chống Quên

`ordinary-c3` và `special-c3`: ESP32-C3 DevKitM-1, flash 4 MB, PlatformIO/ESP-IDF. GPIO3 nút active-low, GPIO4 LED active-high, GPIO5/6 I²C LIS3DH. `ordinary-c3` điều khiển MOSFET GPIO1 cho còi thụ động `CMT-8540S-SMT` bằng PWM 4 kHz / 50%, clock XTAL, nghỉ mức thấp. ACK không chứng minh có tiếng. `special-c3` giữ GPIO1 thấp; thêm UART1 GPIO7 TX và GPIO10 RX cho A7677S. Xem [đấu nối, mức điện và giới hạn hộp xe](../docs/hop-xe.md). GPIO0 ngắt IMU chưa dùng.

- **Ghép:** bo tự tạo khóa P-256 bền khi radio sẵn sàng, không cấp USB. LED nháy, sáng liên tục sau khi nhận đủ thử thách đúng, hết hạn sau 25 giây. Nhấn và thả trên đúng thẻ. Chỉ sau commit NVS mới trả bằng chứng CQ4 và tắt LED. Nếu mất mạng sau khi bo đã ghi, cùng tài khoản có thể ghép lại từ mục khôi phục, cần một lần nhấn mới; tài khoản khác bị từ chối. Giữ nút **trên 8 giây** từ một lần nhấn mới để xóa cấu hình, chủ và capability CQ4, tăng thế hệ và đổi ID `CQ-`. Khóa CQ4 giữ nguyên, lịch sử đã lên máy chủ giữ nguyên; bản ghi chưa lấy từ bo không còn hiện với đời liên kết mới.
- **Bo còn khóa CQ2/CQ3:** không tự quảng bá hoặc đổi ID. Chỉ khi có khóa đời cũ hợp lệ và chưa có dữ liệu CQ4, một lần nhấn mới GPIO3 **trên 8 giây** tạo danh tính CQ4 trong vùng lưu riêng. Giữ sẵn khi bật nguồn hoặc nhấn ngắn không làm việc này. Khóa và NVS đời cũ giữ nguyên; mục cũ trên máy chủ không tự chuyển hay bị xóa. Nếu CQ4 đã lỗi hoặc không xác minh được kho, không dùng đường này. Chỉ thực hiện trên bo đã xác nhận cho phép dùng ID mới.
- **BLE:** Service `5b1c0001-14b7-4215-820c-88e8ad193bac`, scan response 31 byte, marker `0x40/0x41` cho thẻ thường, `0x42/0x43` cho hộp. Địa chỉ ổn định trong cùng đời CQ4. GATT yêu cầu Secure Connections, ATT mã hóa, khóa 16 byte và hai bản ghi bond đã lưu trong `nimble_bond`. Reset vật lý ghi `reset_v1` rồi khởi động lại; firmware hoàn tất reset và xóa bond trước khi mở BLE. Cập nhật vùng app không xóa NVS. Thẻ thường: `0x10` áp cấu hình, `0x11` đọc, `0x12` bíp tìm 5 giây, `0x15` đồng bộ giám sát bằng capability chủ. Hộp không nhận lệnh bíp hoặc cấu hình chống quên. Chi tiết chữ ký và khung gói: [hộp xe](../docs/hop-xe.md).
- **Offline:** nhóm tối đa 16 thẻ, từ hai thẻ mới bật quét. Gói nhóm HMAC-SHA256 rút gọn 8 byte, cặp boot counter/số thứ tự chống lặp tại bộ thu đang chạy, khóa nhóm là epoch dùng chung (phiên bản ACK là theo từng thẻ). Ba cửa sổ hợp lệ để xác nhận đủ/mất/tái hợp; IMU có TTL để không dùng mẫu cũ. Cụm còn nghe nhau bầu đại diện; nhấn thẻ bất kỳ trong cụm để im phiên, chỉ tái hợp ổn định mới mở lại. Cửa sổ thiếu trong lúc GATT kết nối không tính vắng, có thể làm chậm hoặc tạm ngưng cảnh báo. Quyền gần dẫn xuất cho phép đọc/bíp/chuyển lịch sử nhưng không áp cấu hình.
- **Lịch sử:** NVS giữ 5 chuyển trạng thái gần nhất sau khi nhóm đã bắt đầu theo dõi. Báo mất dữ liệu khi tràn; không ghi giờ UTC giả. `0x13` trả cờ và bản ghi `CQR1` có chữ ký; `0x14` chỉ xác nhận đúng ID boot/số thứ tự đã lưu trên Android. Khi ghi NVS lỗi, ngừng giao lịch sử, không trả xác nhận thành công. Cảnh báo nhóm vẫn chạy độc lập.
- **LIS3DH:** chỉ dùng mẫu khi cờ `ZYXDA` báo đủ cả ba trục. Mẫu cũ không làm mới thời điểm quan sát; nếu dòng mẫu ngừng hoặc đọc I²C lỗi, firmware ngừng dùng IMU làm điều kiện cảnh báo và dò lại cảm biến. Log `LIS3DH: fresh samples available` xác nhận đã nhận mẫu, không thay thử chuyển động và còi.

Phạm vi lab: Just Works mã hóa nhưng không chống MITM/relay chủ động. Chưa xác nhận BLE, IMU, modem hoặc dòng điện trên bo thật; chưa dùng deep sleep. Bản `special-c3` mặc định chưa gửi LTE: cần cấu hình `cqv_site.h` (URL, APN, CA) và kiểm modem từ chối sai hostname, sai CA và chứng chỉ hết hạn trước khi bật HTTPS.

## Build và kiểm cục bộ (không truy cập bo)

Profile `special-c3-wifi` giữ sơ đồ chân và phân vùng của `special-c3`, thêm Wi-Fi 2,4 GHz. URL HTTPS lấy từ `CQV_SUPABASE_URL` (gốc HTTPS) hoặc `SUPABASE_URL` trong `%LOCALAPPDATA%/ChongQuen/cq-build.json`. Không đưa mật khẩu, OAuth token hay khóa dịch vụ vào build. Để bật đường 4G, `src/cqv_site.h` phải trỏ đúng CA đã nạp trên A7677S (`CQV_SITE_CA`); chỉ đặt `CQV_SITE_TLS_HOSTNAME_CHECKED=1` sau khi xác minh đúng firmware modem từ chối hostname khác, CA sai và chứng chỉ hết hạn. `CQV_SITE_APN` tùy chọn; để trống thì giữ cấu hình modem.

```sh
pio run -e ordinary-c3 -e special-c3 -e special-c3-wifi
python -I tests/bond_check.py
python -I tests/buzzer_check.py
gcc -std=c11 -Wall -Wextra -Werror tests/motion_check.c -o motion_check
./motion_check
gcc -std=c11 -Wall -Wextra -Werror -Isrc tests/cq4_check.c src/claim3.c src/cq4.c -o cq4_check
./cq4_check
gcc -std=c11 -Wall -Wextra -Werror -Isrc tests/cq4_history_check.c src/cq4_history.c -o cq4_history_check
./cq4_history_check
gcc -std=c11 -Wall -Wextra -Werror src/group.c tests/group_check.c -o group_check
./group_check
python -I tests/check_discovery.py
riscv32-esp-elf-gdb -nx -batch .pio/build/ordinary-c3/firmware.elf -x src/check_ordinary_ble.gdb
```

MinGW thiếu `ld.exe`: dùng `gcc -fuse-ld=bfd -B C:/mingw64/bin/`. PlatformIO trên Windows nếu chưa vào PATH: `C:/Users/Administrator/.platformio/penv/Scripts/pio.exe`. Mỗi profile có `.pio/build/<profile>/firmware.bin`, chỉ chứa vùng app (`0x10000` theo phân vùng hiện tại), không phải ảnh flash đầy đủ. Không dùng target `upload`/`erase` để chạy các kiểm tra này.
