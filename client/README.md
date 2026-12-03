# Chống Quên cho Android và web

Ứng dụng Flutter có bốn mục: **Nhóm**, **Thẻ thường**, **Thẻ đặc biệt** và **Tài khoản**. Lịch sử ghi nhận mở riêng trên thanh trên. Không dùng tài khoản giả hoặc dữ liệu mô phỏng. Bản chưa cấu hình hiển thị **Chưa thiết lập đăng nhập** trong mục Tài khoản; Android vẫn quét được tín hiệu quảng bá nhưng không mở kho đồ hoặc ghép thẻ.

## Tài khoản

[Xem hướng dẫn cài Supabase, cấu hình Google OAuth và lấy SHA‑1 của APK](../docs/cai-dat-supabase-google.md).

Chỉ có một nút **Đăng nhập bằng Google**. Lần đầu, nếu project cho phép đăng ký mới, Supabase tạo tài khoản và nhóm **Chưa phân nhóm**; lần sau dùng lại cùng tài khoản để mở kho đồ trên cả hai nền tảng. Không có mật khẩu riêng cho Chống Quên.

Truyền các giá trị công khai lúc dựng bằng `--dart-define=TÊN=GIÁ_TRỊ`. Không đưa bí mật OAuth, khóa `service_role`, token hoặc mật khẩu vào client. Các giá trị dart-define có thể đọc được từ ứng dụng đã dựng.

| Tên | Giá trị cần thiết |
|---|---|
| `SUPABASE_URL` | Gốc HTTPS của dự án Supabase; không kèm đường dẫn hay tham số. |
| `SUPABASE_PUBLISHABLE_KEY` | Khóa **publishable** dạng `sb_publishable_…`. Client cố ý không nhận khóa bí mật hoặc JWT cũ. |
| `GOOGLE_WEB_CLIENT_ID` | Chỉ Android: OAuth client ID loại **Web application**, cũng là đối tượng nhận ID token mà Supabase chấp nhận. |

Web: bật Google provider trên máy chủ. Đăng ký URL callback `/auth/v1/callback` của Supabase trong OAuth client Google; thêm URL HTTPS chính xác của trang ứng dụng vào danh sách redirect của Supabase (không dùng wildcard trong sản xuất). Chương trình tạo PKCE S256 bằng nguồn ngẫu nhiên bảo mật, chỉ đổi mã với verifier của lượt đăng nhập hiện tại. Redirect trở lại đúng đường dẫn đã mở. Refresh token và giao dịch PKCE thuộc `sessionStorage` của tab; đóng tab sẽ kết thúc phiên cục bộ. Chỉ triển khai trên origin riêng và tin cậy, không nhúng script bên thứ ba. Dùng HTTPS hoặc localhost khi phát triển.

Android: cấu hình OAuth client Android cho package `vn.chongquen.chong_quen` và SHA-1 của chứng chỉ thực sự ký bản cài. Dùng client ID web nói trên ở cùng dự án Google, bật xác minh nonce (không bỏ qua). Credential Manager của Google trả ID token có nonce ràng buộc với lần đăng nhập. `/auth/v1/token` của Supabase xác minh token trước khi mở kho đồ lần đầu. Refresh token dùng bộ nhớ mã hóa của Android qua `flutter_secure_storage`; access token chỉ ở trong bộ nhớ. Không cần tệp cấu hình chứa bí mật. Bản phát hành mặc định không ký.

Cả hai nền tảng dùng refresh token khi mở lại, xoay token trước khi yêu cầu dữ liệu nếu sắp hết hạn và thử làm mới một lần khi HTTP 401. Đăng xuất xóa phiên cục bộ và yêu cầu Supabase thu hồi phiên hiện tại; nếu không có xác nhận máy chủ, giao diện báo rõ. Không dùng email hoặc ID nhận từ thiết bị thay cho xác thực của máy chủ.

## Hợp đồng dữ liệu

- **Nhóm → Tạo nhóm**; bấm tên nhóm để xem toàn bộ thành viên. **Thẻ thường → Quản lý** (bánh răng cạnh thẻ) mở trang đặt tên và chuyển nhóm. Android thêm thẻ qua Bluetooth; web không ghép thẻ.
- Nhóm, thẻ và ghi nhận tải riêng. Lỗi tạm thời không che nút hay thay danh sách đã tải thành danh sách trống. Bấm **Thử lại** sau khi dịch vụ phục hồi. Nếu REST báo `503 PGRST002`, kiểm tra **Integrations → Data API → Enable Data API** ở đúng project. Log `schema "pg_pgrst_no_exposed_schemas" does not exist` cùng công tắc tắt là dấu hiệu xác nhận; không chạy lại migration hay nới quyền để chữa lỗi này.
- PostgREST phải bật RLS trên `cq_groups`, `cq_tags`, `cq_observations`. Chính sách đọc/ghi và quyền thực thi hàm phải kiểm tra chủ tài khoản trên **máy chủ**. Client dùng publishable key và bearer token của người đăng nhập, không gửi ID chủ để tự cấp quyền. Bản này không tự tạo schema.
- Đọc `cq_groups(id,name,enabled,is_default)`, `cq_tags(id,name,group_id)` và 500 quan sát mới nhất `cq_observations(tag_id,observer_id,observed_at,state)`. `state` là `seen` hoặc `missing`; thời điểm hiển thị theo múi giờ thiết bị, 24 giờ. Lịch sử không suy ra tọa độ hoặc kết nối hiện tại.
- Tạo nhóm bằng POST `{name,enabled:false}`, máy chủ phải tự gán chủ từ `auth.uid()`. Đổi tên dùng PATCH với điều kiện ID và `is_default=false`. Cả hai yêu cầu trả lại hàng sau khi ghi. Lỗi hoặc không có hàng trả về không được coi là thành công.
- Xóa nhóm yêu cầu RPC `cq_delete_group(p_group_id uuid) returns void`: máy chủ phải kiểm tra chủ, chặn nhóm mặc định, đưa thẻ về nhóm mặc định cùng chủ rồi xóa nhóm **trong cùng giao dịch**, và báo lỗi nếu không thực hiện được. Không dùng `DELETE` trực tiếp hoặc tự xóa các thẻ khi hàm thiếu. Chỉ cấp quyền thực thi cho người đã xác thực. Không dùng với schema khác hợp đồng này.
- Bật/tắt chống quên hoặc chuyển nhóm tạo phiên bản cấu hình cần áp dụng. Với CQ4, Android gửi cấu hình qua Bluetooth; máy chủ chỉ cập nhật `applied_version` sau khi kiểm tra biên nhận do bo đã lưu ký. Nếu chưa xác nhận, giao diện ghi **Chờ đồng bộ với thẻ**. Web không điều khiển Bluetooth.
- CQ4 dùng migration `009` và Edge Function `cq-ownership`; không cần đăng ký ID thủ công hoặc cấp danh tính qua USB. Lịch sử mới cần thêm migration `010` và bản Edge hỗ trợ `cq4_history`. Gỡ thẻ khỏi kho giữ lịch sử đã có, không có nghĩa bo ngoại tuyến đã nhận lệnh.
- **Chi tiết thẻ → Chỉnh sửa thẻ** lưu tên, nhóm, biểu tượng và màu trong một giao dịch qua `cq_edit_tag_appearance` (migration `006`). Kho vẫn dùng `cq_edit_tag` cho tên và nhóm nếu schema chưa có ngoại hình. Đổi màu hoặc biểu tượng không yêu cầu đồng bộ BLE; đổi nhóm xếp cấu hình mới cho các thành viên bị ảnh hưởng và không báo đã ghi lên bo.

## Tìm thẻ ở gần trên Android

- **Chưa đăng nhập:** **Thẻ thường → Tìm thẻ ở gần → Quét Bluetooth** chỉ xem tín hiệu quảng bá CQ4. Không ghi vào tài khoản, bắt đầu liên kết hay điều khiển thẻ.
- **Đã đăng nhập:** **Thẻ thường → Thêm thẻ → Quét Bluetooth**. Chọn thẻ, bấm **Bắt đầu liên kết** rồi nhấn và thả nút khi LED sáng liên tục. App chỉ báo **Đã liên kết** sau xác nhận của máy chủ. Xem [các bước kiểm tra Bluetooth](../docs/kiem-tra-ble.md).
- **Bản thử nội bộ ngoại tuyến:** Đọc thẻ một lần khi có mạng để chuẩn bị quyền gần. Android mở lại bản lưu và dùng quyền đọc/bíp/nhận lịch sử tối đa 12 giờ, theo dự án và phiên đã xác thực. Không lưu khóa nhóm hoặc quyền ghi cấu hình trong bản ngoại tuyến. Không ghép, sửa kho hay xác nhận cấu hình khi mất mạng. Đăng xuất xóa quyền trên máy. Giới hạn 12 giờ do app kiểm; chưa ràng buộc quyền bằng khóa riêng của bản cài/thử thách mới trên bo.
- **Nhận lịch sử từ thẻ:** Android lưu từng báo cáo bền trước khi xác nhận với bo, giữ phần chưa gửi riêng theo tài khoản ngay cả khi đăng xuất. Mở **Lịch sử** để xem báo cáo đã xác minh và số bản chờ gửi. Mở lại có mạng, **Kết nối lại** hoặc **Tải lại lịch sử** sẽ thử gửi hàng đợi. Giờ máy chủ nhận khác giờ sự kiện; bo chỉ có thời gian tính từ lúc khởi động.

Android 12+ dùng quyền Thiết bị ở gần; Android cũ yêu cầu quyền vị trí để quét BLE dù app không đọc GPS. Mã quét chỉ có hiệu lực trong lượt quét, không công khai MAC.

Kiểm luồng thẻ thường trong app Flutter thật với HTTPS, Bluetooth và lưu trữ Android thay bằng kết quả thử **chỉ trong test**. Chạy trong `client/`:

```sh
flutter test --no-pub --dart-define=SUPABASE_URL=https://ordinary-check.invalid --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_test --dart-define=GOOGLE_WEB_CLIENT_ID=ordinary-check.apps.googleusercontent.com checks/ordinary_app_test.dart
```

Không dùng các giá trị trên để build APK. Kiểm thử này không thay đăng nhập Google, BLE và còi trên thẻ thật.

## Bản đồ và kiểm tra

**Thẻ đặc biệt** dùng `flutter_map` với bản đồ vector [OpenFreeMap](https://openfreemap.org/quick_start/) trên Android và web. Kiểu bản đồ theo giao diện sáng/tối. Không cần khóa Google Maps; ứng dụng chỉ tải vùng đang xem khi mở mục này, không xin vị trí điện thoại. Nguồn công cộng không bảo đảm thời gian hoạt động.

Khi chờ hoặc mất nguồn chi tiết, nền tổng quan [Natural Earth v5.1.2, Land 1:50m](https://github.com/nvkelso/natural-earth-vector/blob/v5.1.2/geojson/ne_50m_land.geojson) vẫn cho kéo và thu phóng. **Thử lại** không đổi khung đang xem. Dữ liệu dự phòng [thuộc phạm vi công cộng](https://www.naturalearthdata.com/about/terms-of-use/), gồm đa giác đất liền ở vùng 85–130° Đông, 12° Nam–36° Bắc. Nền này không phải bản đồ đường phố, bản đồ ranh giới hành chính hay vị trí thiết bị.

```sh
flutter pub get --offline
flutter analyze --no-pub
flutter test --no-pub
flutter build web --release --no-pub --no-web-resources-cdn --no-wasm-dry-run
```

Android dùng Gradle `--offline -Pandroid.builder.sdkDownload=false :app:assembleRelease` với bản phân phối đã có sẵn. Trước khi nghiệm thu, cần dựng/ký bản Android theo quy trình của chủ dự án và kiểm bằng hai tài khoản thật: đăng nhập, khôi phục sau khi mở lại, hết hạn phiên, đăng xuất, ngăn đọc chéo RLS, thử các thao tác nhóm và kiểm tra bản đồ trên cả hai nền tảng. Kiểm thử trong thư mục `test/` không gọi Google, Supabase hoặc máy chủ tile.
