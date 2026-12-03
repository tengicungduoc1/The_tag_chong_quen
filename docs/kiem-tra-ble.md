# Kiểm tra thẻ ở gần

Dùng Android với APK đã ký và bo ESP32-C3 flash 4 MB chạy `ordinary-c3` CQ4. Xác nhận đúng sơ đồ nguồn và chân trước khi nạp; không cần cấp danh tính qua USB.

## Kiểm tra tín hiệu, không cần tài khoản

1. Cấp nguồn thẻ và đặt cạnh điện thoại. Mở **Thẻ thường → Tìm thẻ ở gần → Quét Bluetooth**. Cho phép quyền Thiết bị ở gần khi Android yêu cầu.
2. Kết quả chỉ cho biết Android bắt được quảng bá. Trạng thái đã/chưa liên kết là thông tin thẻ quảng bá, không xác minh chủ, không mở kho và không gửi gì lên Supabase.

## Liên kết với tài khoản

1. Sau khi [cài Google và Supabase CQ4](cai-dat-supabase-google.md), đăng nhập Google và mở **Thẻ thường → Thêm thẻ → Quét Bluetooth**.
2. Chọn thẻ, bấm **Bắt đầu liên kết**. Khi đúng thẻ sáng LED liên tục, nhấn ngắn rồi thả nút trong **25 giây**. Chỉ chấp nhận đã liên kết khi thẻ xuất hiện trong kho của tài khoản.
3. Thử thẻ sai, hết hạn không nhấn, và tắt Bluetooth trước khi nhấn. Không được tạo liên kết. Nếu gián đoạn sau nhấn, dùng **Khôi phục liên kết bị gián đoạn** với cùng tài khoản.
4. Dùng [ca nghiệm thu nhận chủ](kiem-tra-thu-quyen-so-huu.md) và [hành vi thẻ thường](superpowers/specs/2026-11-29-the-thuong-design.md) để kiểm tra cách ly tài khoản, reset, đồng bộ và nhóm chạy khi tắt app.

## Đọc, đồng bộ và tìm đúng thẻ

1. Mở **Thẻ thường**, chọn một thẻ CQ4 đã liên kết. Bấm **Đọc trạng thái thẻ**. Kết quả ghi thời điểm đọc trực tiếp; không có nghĩa thẻ còn kết nối sau khi đọc. Nếu phiên bản cấu hình trên thẻ cũ, không dùng dữ liệu đó để kết luận thẻ nào khác đang thiếu.
2. Đổi công suất Bluetooth hoặc nhóm của thẻ. Web và Android phải hiện **Chờ đồng bộ**. Bấm **Đồng bộ thẻ này** trên Android ở gần đúng thẻ. Chỉ thẻ đó được gửi cấu hình; trạng thái chỉ đổi sau khi Supabase xác nhận biên nhận. Thẻ không ở gần hoặc mạng lỗi vẫn chờ đồng bộ.
3. Bấm **Phát âm tìm thẻ** và nghe còi trên thẻ được chọn. App chỉ báo sau phản hồi của bo; nghe được tiếng là một phép thử riêng. Di chuyển thẻ ra ngoài tầm và thử lại: app báo không thấy, không báo đã bíp.
4. Đọc thẻ một lần khi có mạng, đóng ứng dụng, tắt Internet nhưng giữ Bluetooth, rồi mở lại. Với bản lưu của cùng tài khoản còn hiệu lực, Android phải đọc/bíp được thẻ đã chuẩn bị. Không được thêm thẻ, ghi cấu hình hoặc hiện quyền của tài khoản khác. Đăng xuất, mở lại khi mất mạng: kho riêng và quyền đã lưu phải đóng.
5. Với nhóm đã đồng bộ, tách rồi ghép lại sau khi nhóm đã theo dõi ổn định. Khi Android ngoại tuyến, mở thẻ quan sát và chọn **Nhận lịch sử từ thẻ**; mục **Lịch sử** phải báo số bản **Chờ gửi**. Sau khi có mạng, tải lại; xác nhận web chỉ hiện mỗi sự kiện một lần, có nguồn và giờ máy chủ nhận, không dùng giờ đó làm giờ xảy ra. Cần Supabase `010` và Edge hỗ trợ lịch sử. Đổi nhóm trước khi gửi lại để kiểm tên theo roster cũ, không theo slot của nhóm mới.

`python -I firmware/tests/check_discovery.py` kiểm hợp đồng cục bộ, không thay thử trên Android và ESP thật.
