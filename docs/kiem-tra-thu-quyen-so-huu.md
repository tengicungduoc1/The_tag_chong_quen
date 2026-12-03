# Kiểm tra nhận chủ trên thiết bị thật

Điều kiện CQ4: project Supabase thử đã áp đến migration `009` và cập nhật Edge Function `cq-ownership`, hai tài khoản Google thử, APK CQ4 và ESP32‑C3 `ordinary-c3` 4 MB chạy firmware CQ4. Thẻ mới tự tạo danh tính, không cấp qua USB. Chỉ thử ghép tại nơi tin cậy vì Bluetooth Just Works không bảo vệ trước đối tác chủ động chen vào. Không dùng cổng hoặc bo chưa xác nhận. Các ca ở đây cần thiết bị thật; test cục bộ không thay nghiệm thu.

| Ca thử | Thao tác | Kết quả mong đợi |
|---|---|---|
| Đúng thẻ | Đặt hai thẻ cạnh Android; đăng nhập A, chọn **Thêm thẻ**, quét, chọn một dòng và bấm xác nhận trên thẻ đang sáng. | Chỉ thẻ được chọn yêu cầu thao tác. App chưa báo **Đã liên kết** chỉ vì đã nhận lần nhấn. CQ4 tắt LED sau khi lưu ràng buộc cục bộ; Android chỉ báo **Đã liên kết** sau khi Edge xác minh bằng chứng và lưu kho. Web của A có đúng một thẻ trong **Chưa phân nhóm**. |
| Sai nút, sai thẻ, hết hạn | Lặp lại với thẻ chưa liên kết; nhấn thẻ không sáng, giữ nút từ trước, hoặc không nhấn trong 25 giây. | Không có liên kết mới; hết hạn hoặc hủy trở về trạng thái sẵn sàng. Thử lại phải nhấn mới. |
| Một kết nối CQ4 | Quét và ghép một thẻ; xác nhận hộp thoại Bluetooth nếu có. Theo dõi trạng thái kết nối trên Android, không thu địa chỉ hay nội dung gói. | Cùng một kết nối mã hóa dùng để đọc thông tin thẻ và gửi thử thách; không mở kết nối mới giữa hai bước. Nếu máy chủ không trả thử thách hoặc kết nối rớt, app đóng phiên và không báo đã liên kết. |
| Hủy hoặc tắt Bluetooth trước nhấn | Hủy trên Android hoặc rời màn hình sau khi đèn sáng nhưng trước khi nhấn. | Phiên xác nhận đóng; không dùng lần nhấn sau hủy để tạo liên kết. |
| Ngắt sau nhấn | Đóng Android/ngắt mạng sau khi nhấn; mở lại cùng tài khoản và quét lại. | CQ4 thử lại cùng bằng chứng nếu chỉ mất phản hồi mạng. Nếu phiên đã mất và thẻ đã gán, chọn **Khôi phục liên kết bị gián đoạn** bằng cùng tài khoản và nhấn mới; không có liên kết trùng. |
| Mất nguồn thẻ giữa các bước lưu | Lặp lại ở lúc lưu đang chờ và lúc máy chủ đã chốt nhưng Android chưa thấy hoàn tất. | Sau cấp nguồn, thẻ vẫn giữ danh tính và trạng thái đã ghi. App có thể thử tiếp bằng cùng tài khoản. Nếu NVS chưa ghi thành công thì không trả bằng chứng CQ4. Việc LED tắt không thay xác nhận đã lưu kho trên Android. |
| Khôi phục sau hoàn tất | Tắt nguồn rồi mở lại thẻ đã ghép, tải lại web và app. | Không mất liên kết, không tạo thẻ thứ hai và không yêu cầu cấp danh tính lại. |
| Tách tài khoản | Mở web/app bằng B trước khi reset thẻ đang thuộc A. Thử nhận cùng thẻ. | B không thấy dữ liệu A và không thể lấy quyền đang thuộc A. Đổi tài khoản khi chờ không được hiện thành công dưới tài khoản mới. |
| Reset và chuyển chủ | Giữ nút hơn 8 giây trên bo được phép reset. Sau đó liên kết với B bằng lần nhấn ngắn mới. | Reset xóa trạng thái vận hành thẻ, không xóa lịch sử trên server. Sau khi B hoàn tất, A không còn thẻ hoạt động cũ; lịch sử cũ vẫn không lộ cho B. |
| Gỡ thẻ đã mất | Từ tài khoản chủ, gỡ thẻ khi thẻ không ở gần. | Thẻ rời danh sách hoạt động; không xóa lịch sử cũ, không báo rằng bo ngoại tuyến đã nhận lệnh. |

So bản build của Android, ESP32 và Edge Function trước khi kết luận lỗi. Nếu chỉ thấy thông tin **Quảng bá** trên màn **Tìm thẻ ở gần**, chưa thực hiện liên kết; không xóa dữ liệu thẻ hoặc tắt RLS để bỏ qua bước này. Kiểm tra APK/firmware CQ4, Secure Connections trên điện thoại và Edge Function sau migration `009`.
