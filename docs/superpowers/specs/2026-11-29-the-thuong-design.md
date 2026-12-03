# Chống Quên · Thẻ thường

Thiết kế giai đoạn 1, ngày 29/11/2026. Đây là tiêu chí để xây dựng và nghiệm thu, **chưa phải kết quả chạy trên bo**.

## Ranh giới

Viết mới trong `bodoi/`. Báo cáo PBL3 là nguồn chính cho phần cứng và hành vi chống quên; C10 bổ sung các tình huống sử dụng, màn hình và thao tác. Ba phần giao hàng là firmware PlatformIO cho thẻ thường, ứng dụng Android ghép BLE thật và web cùng tài khoản. Cả web lẫn app có bản đồ nền sử dụng được ngay khi chưa có tọa độ. Không mang simulator, màn hình dev, tài khoản giả hay cơ sở dữ liệu mẫu từ bản cũ sang. Giữ nguyên `nghiemtuc/` và dữ liệu trên dịch vụ đang dùng.

Hộp xe, GNSS, 4G, cảnh báo xe và hành trình **không** nằm trong đợt này. Không dùng tọa độ điện thoại hoặc cường độ tín hiệu BLE để thay tọa độ hộp. Không cần sơ đồ hộp xe để làm thẻ thường.

## Người dùng sẽ làm được gì?

| Việc muốn làm | Hành vi nhìn thấy được |
|---|---|
| Thêm thẻ thật | Thẻ mới hoặc vừa reset nháy LED. Từ **Thẻ thường → Thêm**, Android quét BLE, người dùng chọn đúng thẻ, LED thẻ đó sáng liên tục. Nhấn ngắn trên **chính thẻ đó** để xác nhận. Hết hạn hoặc hủy thì thẻ trở về nháy. Chỉ tắt LED và hiện đã liên kết sau khi liên kết được lưu; kết nối GATT đơn thuần chưa phải nhận chủ. |
| Quản lý đồ | Đặt tên, màu, biểu tượng và nhóm; một thẻ chỉ thuộc một nhóm chống quên tại một thời điểm. Thẻ mới vào nhóm mặc định không chống quên. Tạo, đổi tên, bật/tắt nhóm, thêm, chuyển hoặc bỏ thẻ. Xóa nhóm đưa các thẻ về nhóm mặc định, không xóa thiết bị. Chuyển thất bại phải báo lỗi. Nhóm chỉ có một thành viên không thể cảnh báo thiếu bạn đồng hành. |
| Đọc trạng thái | Mở một nhóm trên Android: kết nối một thẻ sẵn có và đọc trạng thái các thành viên mà thẻ đó quan sát được. Hiển thị nguồn và lần đồng bộ gần nhất. Không đánh dấu từng thẻ khác là đang kết nối điện thoại. Không có dữ liệu mới thì ghi **Chưa đồng bộ** hoặc **Lần cuối…**, không đổi thành **Đang ở gần**. |
| Tìm đồ ở gần | Chọn đúng thẻ, gửi lệnh bíp tìm qua kết nối BLE có quyền. Báo ngoài tầm nếu không liên lạc được. Bíp tìm và bíp chống quên là hai lý do khác nhau; ứng dụng không đánh dấu đã bíp chỉ vì đã chạm nút. |
| Điều chỉnh phạm vi | Chọn mức công suất BLE, hiển thị là mức tương đối, không cam kết bán kính theo mét. Hiển thị pin chỉ khi có phép đo hợp lệ; không quy đổi RSSI hoặc thời gian chạy thành phần trăm pin. |
| Tắt tiếng khi tạm rời | Nhấn ngắn **bất kỳ thẻ nào trong cụm đang mang**, kể cả thẻ không bíp. Các thẻ trong cụm ghi nhận im lặng cho phiên đang xảy ra. Tái hợp ổn định sẽ khép phiên; lần tách sau được phép cảnh báo lại. |
| Đặt lại hoặc bỏ thẻ | Giữ nút liên tục trên 8 giây để reset thẻ vật lý, xóa liên kết vận hành và cấu hình nhóm. Không coi đây là thao tác nhấn ngắn. Reset một thẻ ngoại tuyến không xóa lịch sử hoặc quyền sở hữu trên máy chủ một cách ngầm định. App có thao tác bỏ thiết bị có xác nhận; không tự xóa thẻ vì mất sóng. |

## Firmware: ai được bíp?

Thẻ dùng ESP32-C3, PlatformIO với ESP-IDF và BLE. Sơ đồ người dùng cung cấp: GPIO0 `IN1` (đường ngắt cảm biến theo hồ sơ cũ), GPIO1 loa, GPIO3 nút, GPIO4 LED qua 330 Ω, GPIO5 SDA, GPIO6 SCL. Hồ sơ cũ nêu họ LIS3DH; lúc khởi động kiểm tra cảm biến thực, không giả có chuyển động khi đọc lỗi. Phải đối chiếu biến thể bo, flash, cực tính nút/còi và loại còi trước khi nạp. Không thấy ngõ đo pin trong ảnh. Các tham số RF/chuyển động phải điều chỉnh bằng số đo trên bo.

- **Khi đứng yên:** quảng bá nhận diện nhóm tối thiểu; quét theo cửa sổ, không giữ liên kết giữa mọi cặp thẻ. Khi IMU báo chuyển động, nghi mất thành viên hoặc cần xác nhận tái hợp, tạm tăng tần suất quan sát. GATT dùng cho phiên ngắn với app. Không cần điện thoại, Wi-Fi hay server để chống quên.
- **Trước khi cảnh báo:** nhóm bật, đã có mặt cùng nhau, một thành viên vừa được quan sát nay vắng qua nhiều cửa sổ quét hợp lệ, và cụm còn lại có chuyển động. Không coi một gói bị mất, lượt quét hỏng, thẻ chưa từng gặp hay lần khởi động đầu là một vụ bỏ quên. Tách trạng thái cấu hình thiếu thành viên khỏi mất một thành viên đã đồng bộ.
- **Chọn đại diện:** những thẻ đang di chuyển và còn nghe nhau trao đổi thông tin phiên, tập thành viên thiếu và ứng viên. Sau khoảng xác nhận, dùng thứ tự ID nội bộ cố định trong các ứng viên hợp lệ để chọn một loa. Các thẻ khác theo dõi đại diện; chỉ bầu lại sau khi đại diện thực sự biến mất. BLE có thể bị phân vùng: yêu cầu một loa áp dụng cho một cụm còn liên lạc; không hứa một loa chung giữa hai cụm không nghe nhau.
- **Im lặng và tái hợp:** truyền quyết định im lặng lặp lại trong cụm, gắn với phiên chứ không phải một gói hoặc một cờ tắt vĩnh viễn. Trở lại gần phải ổn định qua nhiều lần nhận; một gói tình cờ không mở phiên mới. Tắt chống quên từ app là thay đổi cấu hình riêng, không phải im lặng một lần.
- **Lỗi:** nếu IMU không phản hồi thì hiện lỗi cảm biến khi đồng bộ; không kích loa dựa trên chuyển động bịa. Nếu quét bị ngừng thì khôi phục quét trước khi xét mất thẻ. Khởi động lại phải nạp cấu hình đã ghi hoàn tất; không bíp chỉ vì RAM quan sát đang rỗng.

## App, web và dữ liệu

Android là cầu nối BLE chính. Thẻ đã ghép và app đã thiết lập vẫn đọc trạng thái, tìm thẻ và chạy luồng gần khi mất Internet. Lịch sử gần và các lần đồng bộ đang chờ được lưu trên điện thoại theo tài khoản; gửi lại khi có mạng, không nhân đôi sự kiện. Lần đầu đăng nhập Google và ràng buộc một thiết bị mới với tài khoản cần Internet. Chuyển tài khoản không cho thấy hàng đợi hoặc dữ liệu riêng của tài khoản trước.

Web và Android cùng quản lý nhóm, tên, màu, công suất mong muốn, lịch sử và lần đồng bộ. Web dùng dữ liệu tài khoản; thay đổi cần đến phần cứng hiển thị **Chờ đồng bộ** đến khi có xác nhận ứng dụng được từ thẻ. Nếu trình duyệt không có BLE, không hiện thao tác quét/bíp như đang khả dụng; chỉ rõ cần mở Android ở gần thẻ. Không dùng web làm điều kiện để cảnh báo hoạt động. Màn hình tiếng Việt, giờ 24 h, sáng/tối; trạng thái cảnh báo có cả chữ, không chỉ màu.

Ưu tiên tái sử dụng **dịch vụ** Supabase và Google, không kế thừa schema hay code mặc định. Bản mới có migration riêng, quyền truy cập theo chủ tài khoản, định danh ổn định và ràng buộc duy nhất cho mỗi sự kiện của từng thẻ. Ghi rõ phiên bản cấu hình mong muốn và phiên bản từng thẻ đã lưu. App lưu sự kiện bền trước khi xác nhận nhận với thẻ; server xác nhận sau commit. Mất mạng hoặc gửi lại không làm mất hoặc nhân đôi sự kiện. BLE không phát email, token Google, tên người dùng hoặc vị trí. Kết nối BLE đơn thuần, tên quảng bá và MAC không phải bằng chứng quyền sở hữu; việc nhận chủ/ghi cấu hình cần xác thực, có bước xác nhận vật lý và có đường phục hồi nếu mất mạng giữa chừng. Không đưa khóa đặc quyền Supabase vào client.

## Thiết kế giao diện web và Android

Tên sản phẩm: **Chống Quên**. Bản PNG/SVG đầu tiên không còn là thiết kế đích. Lấy cảm hứng từ Find Hub ở thứ tự chọn đồ trước rồi mới hiện hành động khả dụng; không dùng nhận diện Google hay gán GPS cho thẻ BLE. Màn hình làm việc như danh sách kiểm đồ theo nhóm: đưa món chưa thấy và nguồn ghi nhận lên trước, không dùng avatar chữ cái, nhãn trạng thái hình viên thuốc hoặc tên món cỡ áp phích. Nền trung tính, màu mực cho nội dung, xanh lam cho hành động, màu đất nung cho cảnh báo. [Căn cứ thiết kế và ảnh từ widget](../../giao-dien/README.md).

| Màn hình | Quyết định thiết kế |
|---|---|
| Đồ của tôi | Màn hình đầu là danh sách theo nhóm, không phải bản đồ hoặc bảng thống kê. Nhóm cần chú ý lên trước, sau đó đến nhóm bình thường, cuối cùng là nhóm mặc định **Chưa phân nhóm**. Đồng bộ không tự đổi thứ tự khi người dùng đang chọn hoặc đang thao tác trên một hàng. Chưa có đồ thì Android có **Thêm thẻ**; web giải thích cách thêm bằng Android. |
| Web rộng | Điều hướng dọc: **Đồ của tôi**, **Thẻ đặc biệt**, **Lịch sử**; tài khoản ở cuối. Danh sách bên trái, chi tiết món hoặc nhóm được chọn ở bên phải. Nút quay lại khôi phục vị trí cuộn và mục đang chọn. Ở bề rộng dưới 840 px chuyển thành một cột; nút Quay lại của trình duyệt trở về danh sách. |
| Android | Ba mục chính ở thanh dưới, tài khoản ở góc trên. Chọn một món mở trang chi tiết toàn chiều ngang; nút quay lại và cử chỉ hệ thống đều về danh sách. Bảng đáy chỉ dùng ở bản đồ khi cần giữ phần địa lý trong tầm nhìn. Chọn nhóm mở danh sách thành viên. Thêm, đổi nhóm và chỉnh thuộc tính mở trang riêng để bàn phím không che nút Lưu. |
| Chi tiết thẻ | Thứ tự đọc: tên món, trạng thái có căn cứ, nguồn và giờ, hành động chính, cài đặt. Kết nối trực tiếp có quyền thì cho **Phát âm tìm thẻ**. Một báo cáo từ thẻ khác ghi rõ “Ba lô thấy Ví lúc 14:32”, không ghi “Đang ở gần”. Nếu không có liên kết trực tiếp, Android cho thử kết nối; web không có BLE hướng dẫn mở Android. |
| Thêm thẻ và cấu hình | Mỗi bước có một hướng dẫn dựa trên trạng thái thật: **Chọn thẻ đang nháy**, **Nhấn nút trên thẻ đang sáng**, **Đã liên kết**. Có lối hủy/thử lại nếu quyền Bluetooth bị từ chối, hết hạn hoặc không tìm thấy. Trong cấu hình, **Chờ đồng bộ** không đổi thành **Đã lưu trên thẻ** trước khi thẻ xác nhận. |
| Lịch sử và tài khoản | Lịch sử theo ngày, hiển thị tên nhóm/món, loại sự kiện, giờ 24 h và nguồn; không dựng hành trình từ sự kiện Bluetooth. Tài khoản tập trung đăng nhập/đăng xuất, chủ đề hệ thống/sáng/tối. Khi đăng xuất, đóng ngay bảng chi tiết thuộc tài khoản trước. |
| Thẻ đặc biệt | Chỉ tại đây bản đồ chiếm vùng nội dung chính. Web đặt thông báo/danh sách cạnh bản đồ; Android dùng bảng đáy có thể thu gọn. Ghi công và nút thu phóng không bị bảng che. Khi chưa có tọa độ thật, hiển thị nền bản đồ và thông báo riêng, không có dấu chấm vị trí. |

Quy tắc trình bày: một hành động chính mỗi màn hình; màu hổ phách dành cho trạng thái cần chú ý và luôn đi cùng chữ. Kiểu chữ hệ thống hỗ trợ tiếng Việt, nội dung chính từ 16 px/sp, cho phép phóng chữ và ngắt dòng. Web thao tác trọn luồng bằng bàn phím, trả tiêu điểm về hàng đã chọn khi đóng. Android có mục tiêu chạm tối thiểu 48 dp, nhãn TalkBack rõ, tôn trọng giảm chuyển động. Kiểm tra thiết kế lúc không có dữ liệu, có dữ liệu cũ, bị từ chối Bluetooth và mất mạng, ở cả hai giao diện sáng/tối. Không dùng màu, thao tác kéo hay hoạt ảnh làm cách duy nhất để truyền đạt trạng thái.

## Bản đồ khi chưa có hộp

Trong **Thẻ đặc biệt → Bản đồ**, nền địa lý luôn mở được trên web lẫn Android khi nguồn bản đồ có mạng, dù danh sách thiết bị rỗng. Dùng Leaflet cho web, flutter_map cho Android và cấu hình cùng nguồn bản đồ nền OpenStreetMap, ghi công trên cả hai; không cần bật Google Maps hoặc thanh toán để làm bước này. Khi đưa vào sử dụng phải chọn máy chủ tile phù hợp với lưu lượng và chính sách sử dụng, không tải hàng loạt. Khung nhìn mặc định bao quát Việt Nam, di chuyển/phóng to được. Khung nhìn này chỉ là lựa chọn camera, không ghi vào dữ liệu vị trí và không được vẽ thành điểm. Bản đồ hiển thị **Chưa có tọa độ thiết bị**; không ghim ở tâm, không tuyến đường mẫu, không xin quyền vị trí điện thoại. Nếu không tải được bản đồ nền thì báo **Không tải được bản đồ nền** và có nút thử lại; đây là lỗi khác với việc chưa có tọa độ. Khi chưa mở mục này không cần gọi dịch vụ bản đồ. Chỉ cấu hình ứng dụng sử dụng nguồn bản đồ; không tạo tài khoản dịch vụ, bật thanh toán, gửi tọa độ hay triển khai trực tuyến trong bước thiết kế.

## Nghiệm thu bằng phần cứng thật

| Điều kiện / thao tác | Kết quả phải quan sát |
|---|---|
| Ghép A trên Android trong khi B cũng ở gần; hủy và thử lại; khởi động lại A | Chỉ LED A xác nhận; hủy không tạo thẻ ảo; ghép xong không trùng thiết bị; cấu hình còn sau khởi động lại. |
| Đặt A/B/C đã cùng nhóm trên bàn; sau đó tắt app và Internet, mang A/B đi, để C lại | Không bíp khi nằm cùng nhau; khi đã xác nhận tách, đúng một trong A/B bíp, C im. Thử luân phiên vai trò để tránh kết quả phụ thuộc một bo. |
| Nhấn thẻ không phát âm trong A/B; giữ tách; quay lại rồi tách lần nữa | Cả cụm im cho phiên đầu, không bíp lại khi chưa tái hợp. Phiên tiếp theo cảnh báo bình thường. |
| Bốn thẻ A/B/C/D; mang C/D tạm đi, A/B ở lại | A/B im; chỉ một trong C/D bíp. Nhấn C hoặc D làm im; đủ bốn thẻ trở lại thì tự đồng bộ. |
| Mang một thẻ đi một mình; tắt chế độ chống quên; thử nhóm mặc định và nhóm một thẻ | Thẻ mang đi từ nhóm hoạt động có thể tự bíp. Không bíp chống quên ở nhóm mặc định, nhóm đã tắt hoặc nhóm vốn chỉ có một thẻ. |
| Sửa nhóm trên web khi điện thoại và một thẻ không ở gần, sau đó kết nối lại | Web không báo áp dụng sớm; hiện xác nhận riêng cho từng thẻ. Lịch sử từ Android gửi lại không sinh bản sao. |
| Mở bản đồ trên cả hai nền tảng trước khi có hộp; sau đó ngắt mạng | Có nền địa lý khi tải thành công, không ghim; khi nguồn nền lỗi có thông báo riêng, không hiện tọa độ giả và không ảnh hưởng luồng BLE. |
| Đo dòng bằng nguồn pin, không cắm USB, gồm đứng yên, di chuyển, quét và báo | Pin danh định 250 mAh cho 14 ngày tương ứng **tối đa 0,744 mA trung bình** trước suy hao và dự phòng. Báo cả điều kiện đo, độ trễ cảnh báo và tỷ lệ báo nhầm; build thành công không chứng minh thời lượng pin. |

Phân biệt ba mức kết quả: **đã build**, **đã kiểm trên thiết bị thật**, **đã kiểm với dịch vụ thật**. Không đánh dấu giai đoạn hoàn tất từ ảnh UI, chạy kiểm tra logic hay build thành công. Không nạp, reset bo, chạy migration lên Supabase hoặc kích hoạt dịch vụ bên ngoài nếu chưa có xác nhận riêng.
