# Hộp xe PBL3: hợp đồng tích hợp

Bản làm việc: `lam_final/batcan`. `BAO-CAO-HE-THONG-PBL3.docx`, mục 1: hộp có IMU và đồng bộ với thẻ giám sát, không tham gia chống quên/bíp của thẻ thường. Dùng C10 Q070–Q090, Q101–Q109, Q121–Q138 và Q180 bổ sung hành vi hộp và app. Không nhập luồng mô phỏng hay đổi luật nhóm thẻ thường.

## Đấu nối dự kiến

| ESP32-C3 | Đầu kia | Ghi chú |
|---|---|---|
| GPIO3 | Nút | Nhấn kéo xuống GND, giữ nguyên |
| GPIO4 | LED | Giữ nguyên |
| GPIO1 | MOSFET còi thụ động | Thẻ thường PWM 4 kHz; hộp xe giữ mức thấp |
| GPIO5 / GPIO6 | LIS3DH SDA / SCL | Giữ nguyên; I²C `0x18` hoặc `0x19` |
| GPIO7, UART1 TX | A7677S RXD | UART AT chính; qua chuyển mức nếu cần |
| GPIO10, UART1 RX | A7677S TXD | UART AT chính; qua chuyển mức nếu cần |
| GND | GND modem | Chung mass |

UART AT `115200, 8N1`, không RTS/CTS. Tránh GPIO2/8/9 (chân boot), GPIO18/19 (USB), GPIO20/21 (UART0). GPIO7/10 là đề xuất, kiểm chân thật có đưa ra header.[2][3]

A7677S **lõi trần**: VBAT `3,4–4,2 V`, điển hình `3,8 V`, nguồn chịu ít nhất `700 mA` đỉnh; datasheet khuyên tổng tụ nguồn gần VBAT tối thiểu `200 µF` với nguồn đáp ứng. UART lõi trần `1,8 V`; dùng chuyển mức hai chiều theo từng hướng tín hiệu. Không lấy nguồn modem từ `3V3` của C3. Với breakout, theo đúng sơ đồ của breakout cho VIN, UART và cách bật. Không cấp nguồn hoặc nối UART thẳng khi chưa xác minh. `MANS/MANV` có GNSS, `LANS/LANV` không có theo bảng 3; cần anten GNSS riêng đúng cổng nếu bản có GNSS. Đây là LTE Cat-1, không phải LTE-M.[1]

Chỉ có TX/RX thì phải bật modem bằng mạch/nút có sẵn và dùng lượt liên lạc chủ động. `AT+CSCLK=1` cần DTR để ngủ/thức đúng; PWRKEY lõi trần kéo lên VBAT nên điều khiển qua transistor/open-drain, không đấu vào GPIO trực tiếp. Đánh thức ESP32-C3 từ deep sleep bằng LIS3DH cần thêm INT1 vào chân RTC khả dụng (ứng viên GPIO0 sau khi kiểm bo); GPIO7/10 không thay thế INT1. Không giả định HTTP có thể tự đánh thức hộp, không hard-cut VBAT khi modem đang hoạt động. [1][3]

## Hành vi

- Mỗi hộp chọn tối đa một thẻ thường CQ4 làm thẻ giám sát; một thẻ giám sát tối đa một hộp để giữ một khóa riêng trên thẻ. Danh tính khi radio dùng khóa theo cặp, không dựa MAC/RSSI và không dùng khóa nhóm CQ4. Thẻ giám sát vẫn là thẻ thường; hộp không thêm vào roster chống quên. Thẻ đủ điều kiện thuộc nhóm thật cùng chủ. Di chuyển/thu hồi thẻ làm vô hiệu chỉ định. Tách trạng thái lưu trên app, xác nhận tại thẻ giám sát và xác nhận tại hộp.
- Hộp đã cấu hình chờ bằng chứng hợp lệ trước khi kết luận vắng. Khi không gán thẻ giám sát, hộp hoạt động độc lập. Rung ngắn không mở phiên; chuyển động được xác nhận kéo dài khoảng 3 giây và vắng giám sát mở phiên. Báo sự kiện đầu phiên trước khi chờ fix; lấy vị trí định kỳ mặc định 5 phút, chỉnh 1–59 phút. Kết thúc khi yên 10 phút hoặc giám sát trở lại ổn định; mất mẫu IMU không tính là đứng yên. Không tự bíp, không dùng vị trí điện thoại, không tạo tọa độ khi thiếu fix.
- Định vị ngay: lệnh chờ tối đa 15 phút để hộp nhận, phiên theo dõi 15 phút từ lúc hộp thực sự nhận, lấy mẫu khoảng mỗi 60 giây; lệnh mới thay lệnh cũ, hủy được. Không hủy phiên bất thường. Lịch kiểm tra cấu hình qua ngày trong tuần và giờ 24h Việt Nam (UTC+7), tối đa 8 mốc. Báo bỏ lỡ khi biết, không tự giả lập dữ liệu khi LTE mất. Hộp chỉ lấy lệnh ở lần liên lạc kế, không có push wake.
- App: Thẻ thường giữ các thao tác hiện hành, thêm danh sách hộp để chỉ định/đồng bộ giám sát. Mục Thẻ đặc biệt ưu tiên bản đồ, hộp đang chọn, trạng thái kết nối/fix/IMU/giám sát/pin nếu có số đo, hành động định vị/hủy, cài đặt và lịch sử tối đa 50 bản ghi. Giữ điểm cuối và ghi rõ thời gian/cũ khi mất fix. Đường đi chỉ nối điểm có thật của cùng một phiên được chọn. Không hiển thị pin %, vị trí hay trạng thái đang theo dõi nếu chưa được phần cứng báo.

## Dây dữ liệu

### BLE và quyền sở hữu

- Giữ service UUID, kích thước frame CQ4 hiện tại. Quảng bá CQ4 hộp dùng `0x42` chưa sở hữu / `0x43` đã sở hữu thay `0x40/0x41`. App phân loại trong thao tác thêm thẻ. Dùng lại `body88` CQ3 với tiền tố `CQ3\x01`, GATT hint69 và proof168. Hộp ký `body88 || cap16 || ASCII('cq-vehicle-v1')`, proof vẫn `body88 || sig64 || cap16`. Edge `cq-ownership` dùng `cqv_begin`/`cqv_finish` cho hộp; không chấp nhận proof thường cho loại hộp hoặc ngược lại. Dùng namespace/key ID riêng cho firmware hộp. Gỡ dùng `cq3_remove` như hiện có.
- Định danh thiết bị LTE = 32 byte `SHA256(public65)` dạng hex thường; `generation` là đời reset trong CQ4. Không chuyển JWT, service key hoặc khóa P-256 ra từ app.
- Thẻ thường: GATT `0x15` nhận `cap16 || version_LE32 || key16`, chỉ quyền chủ; key toàn 0 để tắt. Lưu với đời reset trong NVS; trả `version_LE32 || sig64` sau lưu, chữ ký trên `ASCII('cq-monitor-v1') || cap16 || config20`. Edge `cqv_monitor_ack` xác nhận chữ ký và khớp lại config hiện hành.
- Beacon giám sát dùng manufacturer `0xffff`; dữ liệu 17 byte `[a5, boot_LE32, seq_LE32, HMAC-SHA256(key16,9 byte đầu) lấy 8 byte đầu]`. Độc lập với quảng bá nhóm CQ4, không mang danh tính công khai hoặc vị trí. Hộp chỉ nhận khóa đã cấu hình; lọc dấu `(boot,seq)` và chỉ dùng các cửa sổ quét hợp lệ để xác nhận vắng. Frame monitor có thể xen ngắn vào quảng bá, không đổi quy tắc chống quên hiện hành.

### HTTPS A7677S

`POST /functions/v1/cq-vehicle`, `Content-Type: application/json`, nội dung `{ "device": "<64 hex>", "report": "<80 hex>", "signature": "<128 hex>" }`. Chữ ký ECDSA P-256/SHA-256 thô `r||s` trên 40 byte báo cáo; magic `CQT1` tách miền chữ ký. Máy chủ tìm thiết bị theo khóa công khai đã liên kết, kiểm chữ ký rồi kiểm lại đời, chủ, thiết bị chưa thu hồi và chống trùng trong giao dịch. RPC ingest chỉ cho service role. Không lưu điểm giả, không dùng HTTP cleartext, không bỏ xác minh CA hoặc thời hạn chứng chỉ. Manual AT V1.06 §16.2, §19.2 và §24.2.

| Offset | Nội dung |
|---|---|
| 0–3 | ASCII `CQT1` |
| 4–7 | Đời reset BE32 |
| 8–11 | Boot LE32 |
| 12–15 | Seq LE32, tăng cho mỗi báo cáo trong boot |
| 16–19 | Phiên bản cấu hình đã áp dụng LE32; có thể 0 lúc đầu |
| 20 | Mã sự kiện: 0 liên lạc/trạng thái, 1 bất thường bắt đầu, 2 vị trí bất thường, 3 kết thúc bất thường, 4 định vị bắt đầu, 5 vị trí định vị, 6 kết thúc/hủy định vị, 7 kiểm tra theo lịch, 8 lỡ lịch |
| 21 | Cờ: bit 0 có fix, 1 IMU hợp lệ, 2 đang chuyển động, 3 thấy giám sát, 4 có kết luận về giám sát, 5 phiên bất thường đang chạy, 6 định vị chủ động đang chạy, 7 GNSS không hỗ trợ (`ERROR` lệnh bật sau khi modem khỏe) |
| 22–23 | VBAT modem mV LE16; 0 nếu không đo được |
| 24–31 | Vĩ độ và kinh độ, độ × 10⁷, LE32 có dấu; cả hai bằng 0 nếu không fix |
| 32–35 | UTC fix Unix giây LE32; 0 nếu không fix |
| 36–39 | Tham chiếu LE32: seq đầu phiên bất thường, ID lệnh định vị, Unix giây mốc lịch; 0 khi code 0 |

Server đáp `200 text/plain` một dòng ASCII, không khoảng trắng: `CQV1|unix|revision|monitorState|keyHex|intervalMin|schedules|action|requestId|ttl`. `monitorState` 0 độc lập, 1 đang chờ thẻ giám sát xác nhận, 2 đã xác nhận. `keyHex` là 32 hex thường, toàn 0 trừ trạng thái 2. `schedules` là `-` hoặc `daysMask:minute` phân cách dấu phẩy; bit 0 thứ Hai đến bit 6 Chủ nhật, phút 0–1439. `action` là `N`, `S` hoặc `C`; với `N` ID/TTL bằng 0; với `S`/`C`, TTL còn lại tính bằng giây (1–900). Trùng đúng báo cáo trả `204`, không trả khóa/lệnh lần nữa. Hộp bỏ bản ghi đã được ACK; dùng báo cáo trạng thái mới để lấy đồng hồ/cấu hình/lệnh nếu cần. `start/cancel` giữ ID tăng dần riêng mỗi hộp, phương án hết TTL không tiếp tục phát; hộp bắt đầu/hủy idempotent theo ID và không phát lại phiên từ bản tin LTE chậm. Báo cáo sai/gói quá cỡ, không xác thực hoặc xung đột không tính là đã nhận. Hộp giữ hàng đợi hữu hạn khi mất mạng, ưu tiên sự kiện cảnh báo và xử lý lặp idempotent.

### Wi-Fi của hộp đặc biệt

- `special-c3-wifi`: quét thụ động Wi-Fi 2,4 GHz. Chỉ gửi 2–8 BSSID/RSSI, không gửi tên mạng hay mật khẩu trong báo cáo vị trí. Chấp nhận vị trí ước lượng có bán kính ≤150 m; nếu không tra được thì thử GNSS. Không dùng vị trí IP thay kết quả Wi-Fi.
- Tách nguồn vị trí khỏi đường gửi. HTTPS thử Wi-Fi đã lưu trước, sau đó thử 4G nếu đường Wi-Fi không dùng được. Lần quét vẫn có thể tra qua 4G dù hộp không được cấp mật khẩu Wi-Fi. Bản build không có cấu hình CA/kiểm hostname của modem thì 4G chưa gửi được.
- Trên Android, mở **Tài khoản › Wi-Fi cho thẻ đặc biệt › chọn hộp** để lưu hoặc xóa một mạng WPA2/WPA3-Personal 2,4 GHz ở gần hộp. Mật khẩu chỉ qua BLE đã ghép và được mã hóa riêng cho đúng hộp. “Hộp đã lưu Wi-Fi” xác nhận ghi bộ nhớ, không xác nhận kết nối Internet. Màn bản đồ ghi nguồn ước lượng, bán kính và giờ của điểm nhận được.
- Cùng endpoint `cq-vehicle`: `CQW1` là yêu cầu tra từ AP có chữ ký, `CQT2` là báo cáo vị trí Wi-Fi có thêm trường `wifi_accuracy_m`; báo cáo `CQT1` cũ vẫn được hỗ trợ. Áp migration `202612020012_cq_vehicle_wifi.sql` sau `011`, rồi triển khai Edge `cq-vehicle` tương ứng trên môi trường được phép. Cấu hình `CQV_WIFI_GEO_URL` và, nếu cần, `CQV_WIFI_GEO_TOKEN` **chỉ** trong Edge Secrets. Nhà cung cấp phải nhận giao thức Ichnaea qua HTTPS, cho phép sử dụng với bản đồ hiện tại và lưu lịch sử. Không có dịch vụ được cấu hình thì tra cứu trả không có vị trí.

### Flutter / SQL

- `cq_tags.kind` mặc định `ordinary`; `vehicle` được đặt trong giao dịch claim loại hộp. Cabin ở nhóm mặc định của bảng kho để không đổi cấu hình nhóm cũ. `cq4_private.snapshot` bỏ qua hộp đối với roster CQ4. Hộp hiển thị qua `cq_vehicles` RLS, không phải danh sách thẻ thường.
- Đọc riêng `cq_vehicles` theo phiên người dùng: `tag_id,monitor_id,monitor_ready,revision,applied_revision,interval_min,schedules,status,last_fix,request_id,request_action,request_expires_at`. `status` và `last_fix` là JSON nullable. Key giám sát, chữ ký và bí mật không xuất hiện trong kết quả công khai. Ứng dụng không cần cột `owner_id`.
- `cq_vehicle_events` đọc RLS: `tag_id,boot,seq,kind,flags,battery_mv,lat,lng,fix_at,ref,received_at,wifi_accuracy_m`; mới nhất trước, tối đa 50 cho một hộp. `status` cùng shape với một sự kiện (thêm `received_at`); `last_fix` cùng shape với một sự kiện có fix. Điểm GNSS không có bán kính Wi-Fi.
- RPC app `cqv_set_monitor(p_tag_id uuid,p_monitor_id uuid|null)`, `cqv_settings(p_tag_id uuid,p_interval_min int,p_schedules jsonb)`, `cqv_request(p_tag_id uuid,p_action text 'start'|'cancel')`; mỗi RPC trả xác nhận, app tải lại ngay sau thành công. `cqv_monitor_context(p_tag_id uuid)` lấy `{ble_id,token,config,version}` **cho ID thẻ thường**, gồm đúng token CQ4 và config20 hex. Edge `cqv_monitor_ack` nhận `{tag_id,ack}` hex136. Tên hộp dùng trường tên trong kho; chỉ cho phép đổi tên, không dùng Chuyển nhóm ordinary cho hộp.

## Kiểm máy thật

Theo [checklist](kiem-tra-hop-xe-thuc.md). Cần xác nhận đúng breakout, CA/hostname/giờ mạng, SIM/APN, fix ngoài trời, điều kiện báo nhầm khi rung, thời gian nhận lệnh và dòng điện. Không dùng build hoặc kiểm thử máy tính làm bằng chứng đã chạy trên xe.
