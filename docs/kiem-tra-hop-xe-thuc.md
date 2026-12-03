# Checklist bring-up hộp xe Chống Quên

Căn cứ: [BAO-CAO-HE-THONG-PBL3.docx](../BAO-CAO-HE-THONG-PBL3.docx), mục 1. Báo cáo mô tả hộp gắn xe đồng bộ nhóm và giám sát chuyển động bằng IMU, không chạy logic bíp chống quên của thẻ thường. Báo cáo không xác nhận có A7677S trên hộp, cấu hình phần cứng hay kết quả định vị. Các bước dưới đây là tiêu chí kiểm trên hộp thật; chưa thực hiện.

## Trước khi cấp nguồn

- [ ] Chụp nhãn bo và modem; ghi model/revision thực tế, đối chiếu sơ đồ và datasheet đúng phiên bản. Xác minh phần cứng có GNSS và xác định nguồn tọa độ trên hộp. Không mặc định có A7677S hoặc GPS.
- [ ] Khi chưa cấp nguồn, đối chiếu dây và đo thông mạch: GND chung, TX/RX, GPIO/chân điều khiển nếu có, mức logic UART và mạch chuyển mức nếu cần. Xác minh cực tính, dải điện áp và khả năng cấp dòng đỉnh của nguồn. Chưa rõ sơ đồ, mức điện, nguồn hoặc cực tính: **dừng, không cấp nguồn**.
- [ ] Kiểm tra SIM có gói dữ liệu và cấu hình nhà mạng/APN phù hợp; đối chiếu loại và cổng anten di động/GNSS theo phần cứng thực tế. Ghi cấu hình đã xác minh, không ghi PIN, khóa hay token. Bắt đầu bằng nguồn bàn có giới hạn dòng phù hợp; lưu số đo khi modem đăng ký mạng và truyền. Sụt áp ngoài giới hạn, reset hoặc nóng bất thường: **ngắt nguồn và xử lý trước khi tiếp tục**.

## Kiểm theo thứ tự

| Bước | Bằng chứng đạt | Không đạt / bị chặn |
| --- | --- | --- |
| 1. UART | Log có thời điểm, phản hồi nhận dạng ổn định và khớp model đã đối chiếu. | Không phản hồi, dữ liệu lỗi hoặc sai model. Kiểm tra nguồn, dây, mức logic và cấu hình UART theo tài liệu. |
| 2. GNSS | Ngoài trời thoáng, chính hộp báo fix hợp lệ; ghi thời điểm và tọa độ mới, đối chiếu vị trí kiểm tra. | Không có GNSS, không fix, điểm cũ/giả hoặc lấy từ điện thoại. Không tính là đạt và không gửi điểm đó như vị trí mới. |
| 3. HTTPS có xác thực | Hộp đăng ký mạng và có dữ liệu di động, tự gửi điểm với TLS xác minh chứng chỉ và danh tính thiết bị hợp lệ. Lưu thời điểm, mã phản hồi và mã bản ghi/yêu cầu nếu có; che thông tin nhạy cảm. Không dùng điện thoại làm nguồn tọa độ, hotspot hay trung gian gửi. | Không có dữ liệu di động, lỗi TLS, thiếu cấu hình xác thực được cấp phép, xác thực bị từ chối hoặc máy chủ không xác nhận nhận điểm. Không bỏ kiểm tra TLS để vượt bước. |
| 4. Lịch sử bản đồ | Từ chuyển động thử có kiểm soát, lịch sử hiện ít nhất hai điểm mới ở hai vị trí, đúng hộp, đúng thời điểm và khớp bản ghi gửi. Lưu ảnh và mã bản ghi đối chiếu. Điện thoại chỉ được dùng để xem sau khi hộp đã tự gửi. | Thiếu điểm, sai hộp, sai thời điểm/vị trí hoặc chỉ hiện vị trí hiện tại mà không có lịch sử. |
| 5. Không bíp kiểu thẻ thường | Thử tình huống tách nhóm và di chuyển; ghi kết quả cho thấy hộp không phát bíp chống quên của thẻ thường. | Hộp phát bíp chống quên khi tách nhóm và di chuyển. |

Chỉ nghiệm thu khi đủ bằng chứng từ hộp thật. Ghi rõ từng bước: đạt, không đạt hoặc bị chặn; dữ liệu mô phỏng và kết quả từ điện thoại không thay thế phép thử hộp.

## Bản test `special-c3-gnss-debug`

Build từ `firmware`: `pio run -e special-c3-gnss-debug`. Chỉ nạp app BIN lên đúng hộp sau khi xác nhận phân vùng; giữ bootloader, bảng phân vùng và NVS. Bản này tự thử một lượt lúc khởi động dù chưa ghép app. Để anten GNSS đúng cổng, hướng lên trời thoáng; dùng nguồn đủ dòng và SIM có data. Giữ APN đã có trên modem nếu không chỉ định `CQV_SITE_APN`.

Đóng serial monitor khác, rồi mở USB monitor **115200**. Lệnh PowerShell từ `firmware` (đổi cổng nếu cần):

```powershell
& "$env:USERPROFILE\.platformio\penv\Scripts\platformio.exe" device monitor -e special-c3-gnss-debug -p COM22 -b 115200 --rts 0 --dtr 0 -f log2file
```

Mở monitor trước khi khởi động lại **ESP**, không giữ nút ghép; nếu USB ngắt, để monitor kết nối lại. Chờ dòng `CQVDBG probe_done=`; cửa sổ đọc fix riêng tối đa 300 giây sau bước khởi tạo/A-GPS. Gửi chỉ các dòng `CQVDBG` trong `logs/device-monitor-*.log`, không gửi log boot/ID BLE. Log chẩn đoán không chứa tọa độ, IMEI, ICCID, khóa hay payload thô.

| Log `CQVDBG` | Ý nghĩa |
|---|---|
| `uart-failed`, `AT+CGNSSPWR=? result=error`, `ready=no` | Tách mất UART, lệnh GNSS bị từ chối và chưa bật được GNSS. `ERROR` không tự chứng minh module không có GNSS. |
| `AT+CPIN?`, `AT+CEREG?`, `AT+CGACT?` | SIM, đăng ký LTE (`stat=1/5`), và PDP. Chỉ thử kích hoạt CID 1 khi modem báo đang tắt; không đổi APN nếu chưa cấu hình. |
| `AT+CAGPS result=downloaded` / `agps_error=...` / `result=timeout` | Đã tải hỗ trợ, modem báo lỗi, hoặc chưa có kết quả. `ack=ok` chưa chứng minh tải thành công. Không có A-GPS vẫn thử GNSS thường. |
| `AT+CGNSSINFO result=fix` / `no-fix` / `stale` / `bad-format` | Phân biệt fix hợp lệ, không có fix, fix cũ và dữ liệu có chỉ báo 2D/3D nhưng không parse được. |

Phép thử boot chỉ đọc fix để ghi chẩn đoán USB; **không gửi vị trí thử hay log lên Supabase**. `AT+CSQ` đo tín hiệu mạng di động, không phải độ mạnh tín hiệu vệ tinh. Muốn thấy điểm trong app cần chạy bước HTTPS có xác thực riêng; BIN mặc định chưa bật upload LTE.
