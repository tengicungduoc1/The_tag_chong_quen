# Cài đặt Google và Supabase cho Chống Quên

**Dùng lại project Supabase Chống Quên hiện có.** Project riêng chỉ là lựa chọn khi cần thử trên dữ liệu tách biệt. Dùng cùng project cho web và Android; đăng nhập cùng tài khoản Google để thấy cùng nhóm và thẻ. Nút **Tài khoản → Đăng nhập bằng Google** dùng cho cả lần đầu và lần sau. Không cần Firebase, mật khẩu riêng của Chống Quên hay cấp ID qua USB cho thẻ CQ4.

```text
Supabase: lưu tài khoản, nhóm và thẻ; giới hạn dữ liệu theo chủ
Google Auth Platform: một OAuth client Web và một OAuth client Android
Chống Quên: Android quản lý Bluetooth; web đọc và sửa dữ liệu tài khoản
```

## 1. Kiểm tra project Supabase hiện có

1. Mở [Supabase Dashboard](https://supabase.com/dashboard/projects) và chọn đúng project Chống Quên cũ. Không xóa bảng, tài khoản hay chạy `db reset`. Sao lưu trước khi cập nhật schema có dữ liệu đang dùng.[4]
2. Trong project, bấm **Connect** hoặc mở **Project Settings → API Keys**. Lưu **Project URL** dạng `https://<project-ref>.supabase.co`, **Publishable key** dạng `sb_publishable_…` và **Project ref** (phần `<project-ref>` của tên miền mặc định). Khóa `service_role` và `sb_secret_…` chỉ dùng ở backend, không đưa vào app hay web.[8]
3. Dùng CLI để đối chiếu lịch sử migration trước khi ghi lên project. `npx` cần Node.js 20 trở lên.[3] Dưới đây là lệnh **PowerShell** từ thư mục `bodoi`. Chạy `init` chỉ khi chưa có `supabase/config.toml`, `supabase/config.json` hoặc `supabase/config.jsonc`; không dùng `--force`.

   ```powershell
   Set-Location 'D:\aduino\pbl_3\lam_final\bodoi'
   $ProjectRef = '<project-ref-cua-chong-quen>'
   node --version
   npx.cmd --yes supabase@3.4.0 login
   if (-not (Test-Path 'supabase/config.toml') -and -not (Test-Path 'supabase/config.json') -and -not (Test-Path 'supabase/config.jsonc')) {
     npx.cmd --yes supabase@3.4.0 init
   }
   npx.cmd --yes supabase@3.4.0 migration list "--remote=$ProjectRef"
   npx.cmd --yes supabase@3.4.0 db push "--remote=$ProjectRef" --dry-run --skip-vault
   ```

   Chuỗi đầy đủ có 10 file, từ `202611290001_chong_quen.sql` đến `202612010010_cq4_history.sql`. Nếu Remote và schema đã khớp đến `009`, bản lịch sử mới chỉ cần `010`. Nếu đã đúng đến `010`, bỏ qua `db push`. Nếu từng chạy SQL Editor, cột Remote trống không có nghĩa database trống: kiểm tra schema thực trước, không chạy lại migration cũ hoặc dùng `migration repair` khi chưa đối chiếu.[4]

4. Sau khi xác nhận **đúng project và danh sách còn thiếu**, chỉ áp migration còn thiếu. Với bản lịch sử mới, cập nhật riêng `cq-ownership` sau `010` nếu Function chưa hỗ trợ `cq4_history`; không thay các Function khác. `--use-api` đóng gói Edge Function trên máy chủ, không cần chạy Docker cục bộ.[5]

   ```powershell
   npx.cmd --yes supabase@3.4.0 db push "--remote=$ProjectRef" --skip-vault --yes
   npx.cmd --yes supabase@3.4.0 migration list "--remote=$ProjectRef"
   npx.cmd --yes supabase@3.4.0 functions deploy cq-ownership "--remote=$ProjectRef" --use-api --yes
   npx.cmd --yes supabase@3.4.0 functions list "--remote=$ProjectRef"
   ```

   **Điểm kiểm tra:** migration `202612010010` có ở cột Remote, danh sách Functions có `cq-ownership`. Kiểm tiếp báo cáo CQ4 của thẻ đã đồng bộ qua tài khoản thử; chỉ HTTP `401` khi chưa có phiên không chứng minh bản Edge mới đã nhận lịch sử. Giữ kiểm tra JWT tại gateway bật. Function cũng tự xác thực phiên người dùng qua Supabase Auth trước khi gọi RPC đặc quyền. Bản CQ4 dùng biến môi trường Edge cấp sẵn, không cần nạp khóa ký CQ2.[10][14] Không deploy gói `supabase/deploy-cq3/` cho CQ4.

   Kiểm tra thêm bằng một yêu cầu không mang phiên. `401` là đúng; `404` thì kiểm tra ref và tên Function. Đây không phải bằng chứng ghép thành công.

   ```powershell
   curl.exe -sS -o NUL -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' --data '{}' "https://$ProjectRef.supabase.co/functions/v1/cq-ownership"
   ```

## 2. Tạo hai OAuth client Google trong cùng project

Mở [Google Auth Platform](https://console.cloud.google.com/auth/overview). Nếu Google login trên project Supabase cũ đang hoạt động, giữ Web client và secret đã cấu hình; chỉ thêm Android client nếu chưa có đúng package/SHA‑1. Nếu chưa có cấu hình, chọn hoặc tạo Google Cloud project. Nếu thấy **Get started**, điền tên app **Chống Quên**, email hỗ trợ và email liên hệ. Trong **Branding**, kiểm tra thông tin sẽ hiện khi người dùng đăng nhập. Trong **Audience**, chọn **External** nếu muốn dùng Gmail cá nhân; nếu thử nội bộ, giữ **Testing** và thêm hai email A/B vào **Test users** nếu cần cho quá trình thử. Google có ngoại lệ với các scope hồ sơ cơ bản, nên không coi Testing là lớp phân quyền dữ liệu. Trong **Data Access**, chỉ cần `openid`, `userinfo.email`, `userinfo.profile`.[1][7]

### Web application

1. Tại Supabase, mở **Authentication → Sign In / Providers → Google**, sao chép **Callback URL** hiển thị, ví dụ `https://<project-ref>.supabase.co/auth/v1/callback`.
2. Tại Google **Clients → Create client → Web application**, đặt tên `Chong Quen Web`. Thêm `http://localhost:8080` vào **Authorized JavaScript origins** cho bản thử. Nếu có web chính thức, thêm origin HTTPS đó, không kèm đường dẫn. Trong **Authorized redirect URIs**, dán **Callback URL của Supabase**; không dán `localhost:8080` vào ô này.[1]
3. Lưu **Web Client ID** (đuôi `.apps.googleusercontent.com`) và **Client secret**. ID là giá trị công khai; secret chỉ dán vào cài đặt Google provider trên Supabase, không gửi qua chat, không nhúng vào cấu hình build.[1]

### Android

1. Tại Google **Clients → Create client → Android**, đặt tên `Chong Quen Android Debug`. Điền package `vn.chongquen.chong_quen`.
2. Điền SHA‑1 của chứng chỉ ký **APK sẽ cài**. SHA‑1 bản debug đã xác minh trên máy này: `7A:FC:FC:27:7B:DC:5F:F0:3F:94:E9:8A:B2:47:ED:A4:58:38:F0:AA`. Chỉ dùng số này nếu bản cài vẫn ký cùng khóa. Đổi máy, khóa ký hoặc phát hành qua Play thì đo lại; bản Play dùng chứng chỉ **Play App Signing**, không phải upload key.[1]

   PowerShell, từ `bodoi/client`:

   ```powershell
   & "$env:LOCALAPPDATA\Android\Sdk\build-tools\36.0.0\apksigner.bat" verify --print-certs '.\build\app\outputs\flutter-apk\app-debug.apk'
   ```

   Nếu SDK nằm chỗ khác, đổi đường dẫn `apksigner.bat` theo `flutter doctor -v`. Dùng đúng dòng `certificate SHA-1 digest`, không dùng SHA‑256 của file. **Android client** đăng ký `package + SHA‑1` với Google, nhưng app Android vẫn dùng **Web Client ID** làm `GOOGLE_WEB_CLIENT_ID` để lấy ID token.[1][12]

## 3. Bật đăng nhập và cấu hình URL quay về

1. Tại **Supabase → Authentication → Sign In / Providers → Google**, bật Google và nhập **Web Client ID + Web Client secret**. Nếu nhập nhiều client ID theo hướng dẫn dashboard thì Web ID đứng đầu. Giữ **Skip nonce checks** ở trạng thái **tắt**; app Android đã gửi nonce để Supabase xác minh.[1]
2. Bật **Allow new users to sign up** trong cài đặt Authentication để lần đầu đăng nhập Google tự tạo tài khoản.[11] Không tạo mật khẩu hay thêm hàng tài khoản thủ công; dùng người dùng không gắn thêm provider khác để thử ghép CQ4 (Edge kiểm tra phiên chỉ có danh tính Google).
3. Tại **Authentication → URL Configuration**, giữ nguyên **Site URL** và các redirect đang phục vụ web cũ. Chỉ thêm `http://localhost:8080/` vào **Redirect URLs** khi cần thử trên máy. Nếu project chưa có Site URL phù hợp và chỉ dùng thử cục bộ, có thể đặt Site URL đó. Không dùng wildcard ở môi trường phát hành.[2] Google nhận URL callback của Supabase; Supabase mới đưa người dùng về URL web của Chống Quên. Khi thử web, giữ nguyên tab qua lượt đăng nhập để không mất thông tin PKCE.

## 4. Build có cấu hình và mở thử

**Bản APK debug hiện có để xem giao diện không tự nhận cấu hình Google.** Điền file JSON ngoài dự án, ví dụ `%LOCALAPPDATA%\ChongQuen\cq-build.json`. Chỉ có ba giá trị công khai sau; thay tất cả placeholder bằng dữ liệu đúng project:

```json
{
  "SUPABASE_URL": "https://<project-ref>.supabase.co",
  "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_<phan-con-lai-cua-khoa>",
  "GOOGLE_WEB_CLIENT_ID": "<web-client-id>.apps.googleusercontent.com"
}
```

Để mở nơi lưu file trong **PowerShell**:

```powershell
$Cfg = "$env:LOCALAPPDATA\ChongQuen\cq-build.json"
New-Item -ItemType Directory -Force (Split-Path $Cfg) | Out-Null
notepad.exe $Cfg
```

Sau khi lưu file thật (đuôi `.json`, không phải `.json.txt`), chạy từ thư mục `bodoi/client`. Nếu máy chưa có gói Flutter của dự án, chạy `flutter pub get` một lần trước khi dùng `--no-pub`.

```powershell
Set-Location 'D:\aduino\pbl_3\lam_final\bodoi\client'
$Cfg = "$env:LOCALAPPDATA\ChongQuen\cq-build.json"
flutter build web --release --no-pub --no-web-resources-cdn --no-wasm-dry-run "--dart-define-from-file=$Cfg"
python -I -m http.server 8080 --bind 127.0.0.1 --directory '.\build\web'
```

Mở **`http://localhost:8080/`**, vào **Tài khoản → Đăng nhập bằng Google**, chọn A. Không mở `index.html` bằng `file://` hay thay `localhost` bằng `127.0.0.1` khi chưa cập nhật URL trong dashboard. Web chính thức cần phục vụ `build/web/` qua HTTPS.[2]

Khi đã vào được web, mở **PowerShell khác** để build và cài Android:

```powershell
Set-Location 'D:\aduino\pbl_3\lam_final\bodoi\client'
$Cfg = "$env:LOCALAPPDATA\ChongQuen\cq-build.json"
flutter build apk --debug --no-pub "--dart-define-from-file=$Cfg"
$Adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
& $Adb devices -l
# Thay đúng serial nếu dùng máy khác; chỉ cài trên máy đã cho phép USB debugging.
& $Adb -s 'LMV600VMac0958f5' install -r '.\build\app\outputs\flutter-apk\app-debug.apk'
```

Nếu `adb` báo chữ ký không khớp, dừng; không gỡ ứng dụng chỉ để cài tiếp vì thao tác đó xóa dữ liệu app. APK debug chỉ dùng thử; bản phát hành của repo chưa cấu hình khóa ký riêng.

## 5. Nghiệm thu theo thứ tự

| Bước | Làm gì | Kết quả cần thấy |
|---|---|---|
| Web, tài khoản A | Đăng nhập Google lần đầu, mở **Nhóm**, tạo một nhóm thử. | Email A hiện trong **Tài khoản**. Auth Users có A; DB tạo đúng một nhóm mặc định **Chưa phân nhóm**, nhóm mặc định trống không cần hiện trên màn Nhóm. Nhóm thử hiện sau khi tải lại. |
| Android, cùng A | Đăng nhập cùng Google, mở **Nhóm** và làm mới. | Có đúng nhóm đã tạo trên web. Tải lại web trong cùng tab và mở lại app để kiểm tra phục hồi phiên. |
| Tài khoản B | Mở phiên trình duyệt riêng; đăng nhập B. Sau đó thử đăng xuất A trên Android và đăng nhập B. | B không thấy nhóm, thẻ hay lịch sử của A. Khi đăng xuất không còn dữ liệu A trên màn hình. |
| Thẻ thường CQ4 | Trên Android, đăng nhập A, mở **Thẻ thường → Thêm thẻ → Quét Bluetooth**. Chọn đúng thẻ mới; khi LED sáng liên tục, nhấn và thả nút trên thẻ. | App báo **Đã liên kết** sau khi máy chủ xác nhận. Làm mới web của A thấy đúng một thẻ. Web không quét hoặc phát âm qua BLE. |
| Nhóm đã có thẻ | Tạo nhóm, đưa ít nhất hai thẻ CQ4 vào, bật chống quên, chọn **Đồng bộ thẻ ở gần** trên Android. | Mỗi thẻ chỉ hiện **Đã áp dụng** khi có biên nhận hợp lệ. Xem [các ca BLE thực tế](kiem-tra-ble.md) và [ca nhận chủ/reset](kiem-tra-thu-quyen-so-huu.md). |
| Lịch sử (`010`) | Nhận lịch sử từ thẻ khi Android mất mạng, sau đó kết nối lại. | Android lưu bản chờ; web thấy đúng một báo cáo đã xác minh. Giờ nhận không phải giờ sự kiện. |

**Giới hạn hiện tại:** đăng nhập Google thật, lịch sử Supabase online và ghép trên bo chưa được nghiệm thu với bản này. Nếu bo giữ khóa đời cũ, chỉ dùng [đường tạo ID CQ4 bằng nút vật lý](../firmware/README.md) sau khi chủ bo xác nhận; không xóa NVS. **Thẻ đặc biệt** hiện chỉ có bản đồ nền, chưa có vị trí, cảnh báo hay lịch sử hành trình; không cần Google Maps API key để chạy bản này.[13]

## Lỗi thường gặp

| Dấu hiệu | Kiểm tra trước |
|---|---|
| **Chưa thiết lập đăng nhập** | Kiểm tra đúng APK/web build lại với file cấu hình. `SUPABASE_URL` phải là gốc HTTPS, `SUPABASE_PUBLISHABLE_KEY` phải có tiền tố `sb_publishable_`. Android còn cần Web Client ID, web cần HTTPS hoặc localhost. |
| `redirect_uri_mismatch` | So **Authorized redirect URIs** ở Google với **Callback URL** ở Supabase. |
| Google xác thực xong nhưng quay sai trang | So **Redirect URLs** ở Supabase với `http://localhost:8080/` hoặc URL HTTPS thực tế. Kiểm tra host, cổng, đường dẫn và dấu `/`. |
| `access_denied` / đăng ký bị tắt | Kiểm tra Google **Audience** và cài đặt **Allow new users to sign up** của Supabase. |
| Android không lấy được ID token | Kiểm tra package, SHA‑1 của APK thực sự đang cài, Web Client ID và Android client cùng Google Cloud project. Không bật **Skip nonce checks** để thử qua lỗi. |
| Google đã vào nhưng không tải được nhóm | Xác nhận Project URL/key cùng project, migration `001`–`009` đã áp và RLS còn bật. Không dùng `service_role` trong APK/web. |
| Vào kho được nhưng ghép không xong | Kiểm tra firmware CQ4 có quảng bá, quyền Thiết bị ở gần, bản `cq-ownership` và tài khoản chỉ dùng Google. Đăng nhập Google thành công không đồng nghĩa đã xác nhận quyền sở hữu thẻ. |

## Phụ lục bảo trì bản cũ — không dùng cho CQ4

<details>
<summary>Đăng ký thẻ bằng ID cũ</summary>

Bản Android và web hiện tại không thêm bằng ID. Phần dưới chỉ giữ để bảo trì sổ thẻ cũ; không dùng để ghép CQ4. Không áp lại migration đã chạy hoặc xóa dữ liệu cũ.

1. Trong **SQL Editor** của đúng project Chống Quên, áp [migration 008](../supabase/migrations/202611300008_registered_tag_id.sql) một lần. Nếu project đã có `004` nhưng chưa đủ đến `007`, chạy [gói SQL 005–007](../supabase/deploy-cq3/cap-nhat.sql) trước, không cần triển khai Edge Function. Nếu quản lý migration bằng CLI thì dùng migration gốc qua CLI, không trộn với SQL Editor.
2. Với bản `ordinary-c3` hỗ trợ ID, mở serial monitor đúng bo ở 115200 và đọc dòng `CQ ID: …` lúc khởi động; ghi mã này lên nhãn bo. Trong **Authentication → Users**, chọn đúng tài khoản Google và sao chép **User UID**. Chạy câu SQL bằng tài khoản quản trị, thay cả hai placeholder:

   ```sql
   select public.cq_register_tag_id('<User UID>'::uuid, '<ID trên bo>');
   ```

3. Trên bản Android/web trước khi bỏ luồng ID, chọn **Tải lại kho**. Thẻ xuất hiện trong **Chưa phân nhóm**. Đặt tên và chuyển nhóm trong kho. Chạy lại cho cùng tài khoản không tạo thẻ trùng; **Gỡ thẻ** giữ lịch sử và không gửi lệnh xóa xuống bo.

Không cần quét, ghép Bluetooth, nhấn nút, tạo khóa hay đổi Google Auth để thêm ID. Đăng ký chỉ thêm vào kho; chưa xác nhận cấu hình đã tới bo. Giữ nguyên Edge Function hiện có nếu còn quản lý thẻ CQ2/CQ3.

</details>

<details>
<summary>Cấp danh tính CQ2 qua USB</summary>

**Đăng ký bằng ID thì bỏ qua mục này.** Chỉ dùng hướng dẫn dưới đây để bảo trì hệ thống CQ2 cũ.

Thực hiện trên **project thử** khi đã có migration và bản firmware nhận chủ tương ứng. Các thao tác bên dưới tạo khóa và thay đổi dịch vụ/thiết bị: kiểm tra project, cổng USB và bo đích trước khi chạy. Không dùng khóa minh họa cho thiết bị thật.

1. Tạo **một** cặp khóa ký P‑256 (`prime256v1`) cho backend bằng công cụ mật mã chuẩn. Cất khóa riêng trong kho bí mật có quyền truy cập giới hạn. Secret `CQ_OWNERSHIP_SIGNING_KEY_PKCS8_BASE64` của Edge Function nhận **Base64 chuẩn có padding của PKCS#8 DER**, không phải nguyên văn PEM. Trích khóa công khai dạng **SEC1 không nén**: đúng 65 byte, mở đầu `04`; biểu diễn bằng 130 ký tự hex thường. Chỉ khóa công khai được dùng để build ESP32. Không đổi cặp khóa sau khi phát hành nếu chưa có quy trình cập nhật toàn bộ thẻ.
   Có thể tạo đúng hai định dạng bằng Node.js, không cần thư viện. Chạy một lần **trong thư mục riêng đã giới hạn quyền truy cập, ngoài repo và ngoài thư mục đồng bộ**. Lệnh không ghi đè khóa có sẵn và không in khóa riêng:

   ```powershell
   node -e "const {generateKeyPairSync}=require('node:crypto'),{writeFileSync}=require('node:fs'); const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}); const {x,y}=publicKey.export({format:'jwk'}); const hex=Buffer.concat([Buffer.from([4]),Buffer.from(x,'base64url'),Buffer.from(y,'base64url')]).toString('hex'); writeFileSync('cq-signing.env','CQ_OWNERSHIP_SIGNING_KEY_PKCS8_BASE64='+privateKey.export({type:'pkcs8',format:'der'}).toString('base64')+'\n',{flag:'wx',mode:0o600}); console.log(hex);"
   ```

   Dòng in ra là **khóa công khai cho firmware**. File `cq-signing.env` là **bí mật**; trên Windows dùng quyền truy cập thư mục/ACL, không dựa vào `mode:0o600`. Không dán giá trị secret vào dòng lệnh. Sau khi chuyển vào kho bí mật, giữ hoặc dọn bản cục bộ theo chính sách của bạn.

2. Triển khai Edge Function **`cq-ownership`** từ thư mục `bodoi` bằng Supabase CLI. Nếu chưa có `supabase/config.toml`, chạy `supabase init` một lần; sau đó `supabase login` và `supabase link --project-ref '<project-ref-thu>'`. Kiểm tra project đích, nạp secret bằng `supabase secrets set --env-file '<duong-dan-rieng>/cq-signing.env'`, rồi chạy `supabase functions deploy cq-ownership`. Function dùng `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` được cấp trong môi trường Edge và secret ký riêng. Giữ các giá trị đặc quyền trong Edge Secrets. Function tự kiểm bearer token với Supabase Auth trên mọi yêu cầu; nếu gateway không hỗ trợ định dạng JWT của project, dùng `supabase functions deploy cq-ownership --no-verify-jwt` **chỉ với đúng phiên bản có kiểm tra này**. Nếu dùng domain Auth riêng với `iss` khác mặc định, đặt `CQ_OWNERSHIP_AUTH_ISSUER` theo issuer Supabase thực sự phát, không phải issuer Google. Sau deploy, yêu cầu thiếu phiên phải bị từ chối; không dùng khóa quản trị để mô phỏng phiên người dùng. Luồng nhận chủ yêu cầu tài khoản chỉ có phương thức đăng nhập Google; khi tái dùng project cũ có tài khoản đã liên kết provider khác, thử bằng tài khoản Google riêng thay vì vô hiệu hóa phương thức đăng nhập đang dùng.
3. Trong `bodoi/firmware`, đặt `CQ_SERVER_PUBLIC_HEX` thành khóa công khai **khớp** backend rồi build mới `ordinary-c3`, xác minh flash 4 MB và chọn đúng cổng trước khi nạp. Ví dụ PowerShell, sau khi thay đường dẫn và giá trị:

   ```powershell
   $env:CQ_SERVER_PUBLIC_HEX = '<130-ky-tu-hex-cua-khoa-cong-khai>'
   & "$env:USERPROFILE\.platformio\penv\Scripts\platformio.exe" run -e ordinary-c3
   ```

   Không đặt private key vào biến build. Dùng thư mục build mới khi đổi khóa công khai để CMake đọc giá trị mới. Nếu không cấu hình khóa công khai, firmware không được nhận chủ; bản build vẫn có thể dùng kiểm tra khám phá/xác nhận nút. Khi đã xác nhận đúng bo và flash 4 MB, dùng cùng môi trường build để nạp: `pio run -e ordinary-c3 -t upload --upload-port <COM-dung>`. Lệnh thay firmware và khởi động lại bo, không cần xóa toàn flash.
4. Cấp danh tính qua trạm USB tin cậy. Ngắt kết nối BLE, mở cổng **USB Serial/JTAG gốc của ESP32‑C3**, gửi một dòng trống rồi gửi `CQ2 PUBLIC` kèm ký tự kết dòng. Chờ `CQ2 PRESS`, rồi nhấn ngắn và thả nút trên đúng bo trong 25 giây. Dùng khóa công khai 130 hex trên dòng `CQ2 PUB …`. Khóa riêng được tạo và giữ trên thẻ; thao tác không đọc khóa riêng. Đóng serial monitor trước lần nạp tiếp theo. Không dùng giá trị thu từ máy quét Bluetooth thay cho giá trị đọc trên trạm USB.
5. Đăng ký **khóa công khai** của đúng bo từ SQL Editor có quyền quản trị. `device_id` là SHA‑256 của **65 byte** đã giải mã hex, không phải hash của chuỗi 130 ký tự. Không cấp quyền cho app chạy câu SQL này.

   ```sql
   with usb as (select decode('<130-ky-tu-hex-cong-khai-cua-the>', 'hex') as pub)
   insert into public.cq_devices(device_id, public_key)
   select sha256(pub), pub from usb
   returning encode(device_id, 'hex');
   ```

Bản USB thử nghiệm không cam kết chống trích khóa bởi người đọc trực tiếp flash. Không bật secure boot, mã hóa flash hoặc ghi eFuse chỉ để thử luồng. Ghi nhận riêng kết quả build, kết quả trên bo và kết quả dịch vụ thật.

</details>

## Sources

[1] https://supabase.com/docs/guides/auth/social-sign-in/auth-google — Sign in with Google
[2] https://supabase.com/docs/guides/auth/redirect-urls — Redirect URLs
[3] https://supabase.com/docs/guides/local-development/cli/getting-started — Supabase CLI
[4] https://supabase.com/docs/guides/deployment/database-migrations — Deploy database migrations
[5] https://supabase.com/docs/guides/functions/deploy — Deploy to Production
[7] https://support.google.com/cloud/answer/15549945?hl=en — Manage App Audience - Google Cloud Platform Console Help
[8] https://supabase.com/docs/guides/api/api-keys — API keys
[10] https://supabase.com/docs/guides/functions/auth — Securing Edge Functions
[11] https://supabase.com/docs/guides/auth/general-configuration — General configuration
[12] https://developer.android.com/identity/sign-in/credential-manager-siwg-implementation — Add dependencies to your app
[13] https://operations.osmfoundation.org/policies/tiles — Tile Usage Policy
[14] https://supabase.com/docs/guides/functions/secrets — Environment variables
