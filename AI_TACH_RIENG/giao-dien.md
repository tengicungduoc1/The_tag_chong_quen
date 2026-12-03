# Chống Quên: kiểm đồ trước khi ra cửa

Bản PNG/SVG cũ không dùng làm chuẩn. Các ảnh mới chụp từ **widget Flutter Đồ của tôi** ở khung rộng/hẹp: [web](web.png), [điện thoại](android.png), [chi tiết tối](android-toi.png). Đây là ảnh bố cục có dữ liệu minh họa trong công cụ kết xuất, không phải ảnh thiết bị đang kết nối, không chứng minh đăng nhập Google hay chạy trên Android thật. Tên món và giờ minh họa không được đưa vào dữ liệu sản phẩm.

## Căn cứ và quyết định

- [Guriță & Vatavu, DIS 2025](https://dl.acm.org/doi/10.1145/3715336.3735691): nghiên cứu 90 UI sinh bởi hai công cụ trên ba miền tác vụ và phỏng vấn tám nhà thiết kế, ghi nhận các cấu trúc bị lặp. Kết quả không chứng minh một màu hay một phông nào tự thân là “giống AI”. Thay vì đổi màu bản cũ, lấy **tình huống mang thiếu ví** làm bài tập thiết kế. Người dùng phải nhìn thấy món nào thiếu và nguồn báo trước khi mở cài đặt.
- [Nielsen Norman Group: phân cấp và tương phản](https://www.nngroup.com/articles/principles-visual-design/) và [tối giản theo tác vụ](https://www.nngroup.com/articles/aesthetic-minimalist-design/): bỏ avatar V/B/C, nhãn giống nút và phần tiêu đề như áp phích. Gần nhau nghĩa là liên quan: tên món nằm ngay trên dòng báo cáo của nhóm. Giờ quan sát thấy lần cuối không lấy từ lần báo thiếu.
- [Android: bố cục thích ứng](https://developer.android.com/develop/adaptive-apps/guides/canonical-layouts): màn rộng mới đặt danh sách cạnh chi tiết; khung hẹp dành trọn chiều ngang cho món đang xem và có đường quay lại. Không thu nhỏ nguyên giao diện desktop để nhét vào điện thoại.
- [Android Help: Find Hub](https://support.google.com/android/answer/6160491?hl=en): chọn đúng đồ rồi mới chọn hành động phù hợp. Chống Quên mượn cách tổ chức đó, không mượn năng lực định vị của Google. Thẻ trong nhóm thấy Ví không có nghĩa điện thoại thấy Ví; bản đồ không phải nơi để hiển thị trạng thái của thẻ thường.
- [Donny Trương, Vietnamese Typography](https://vietnamesetypography.com/diacritical-details/): dấu là thành phần của chữ, không phải phần trang trí. Dùng font hệ thống có glyph tiếng Việt, cho dòng mở rộng theo cỡ chữ, kiểm tra các cụm “Chống Quên”, “Chìa khóa”, “Chưa có ghi nhận” ở cỡ thật. Không ép chữ hoa, không tăng tracking ở nhãn tiếng Việt.

## Cách đánh giá bản chạy

1. Người chưa đọc tài liệu có chỉ ra đúng món thiếu, tên thẻ quan sát và giờ quan sát cuối không? Câu trả lời phải đọc được ngay trong nhóm, không cần hiểu RSSI hay BLE.
2. Khi chỉ có báo cáo cũ, người dùng có nhầm rằng app đang kết nối với thiết bị không? Không đặt nút giả để lấp chỗ trống. Khi phần BLE chưa tích hợp, không coi lời hướng dẫn là chức năng phát âm hoạt động.
3. Đọc cùng một báo cáo trên màn hình rộng và điện thoại. Phân biệt giờ báo thiếu với giờ thấy lần cuối. Thử thêm cỡ chữ 200%, chế độ tối, chạm/quay lại và dữ liệu trống.
4. Không đánh giá “không giống AI” bằng điểm tự chấm. Tiêu chí thị giác cuối cùng vẫn là phản hồi khi chủ dự án dùng giao diện thật.
