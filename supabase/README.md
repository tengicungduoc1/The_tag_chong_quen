# Cơ sở dữ liệu Chống Quên

Áp các migration còn thiếu theo thứ tự tên, từ `202611290001_chong_quen.sql` đến `202611300009_cq4_runtime.sql`, trước khi triển khai `supabase/functions/cq-ownership`. `deploy-cq3/` là gói cũ đến `007`, không dùng cho CQ4. RLS giữ dữ liệu theo chủ. Client không được tự thêm thẻ, ghi biên nhận hoặc nhập báo cáo BLE. Kho hoạt động lọc `cq_tags.revoked_at is null`; lịch sử vẫn giữ tên thẻ đã gỡ.

Migration `005` xếp cấu hình mới cho các thành viên còn hoạt động khi một thẻ bị thu hồi trong nhóm thường, không đổi xác nhận cũ của phần cứng. Không áp lại các migration trước để cập nhật project đã có schema.

`cq_edit_tag` lưu tên và nhóm trong một giao dịch, chỉ cho chủ sửa thẻ đang hoạt động. Đổi tên không tăng phiên bản cấu hình. Chuyển nhóm tăng phiên bản mong muốn của thẻ chuyển và các thành viên đang hoạt động trong nhóm thường bị ảnh hưởng. Nhóm thường tối đa 16 thẻ; nhóm mặc định không chống quên và không áp giới hạn này. RPC không ghi `applied_version`.

Migration `006` bổ sung `cq_edit_tag_appearance` để lưu màu, biểu tượng cùng tên và nhóm. Nếu màu hoặc biểu tượng không hợp lệ, cả giao dịch bị hủy. Chỉ đổi ngoại hình không xếp cấu hình mới cho thẻ. Trước khi áp `006`, app vẫn đọc kho và sửa tên, nhóm qua RPC cũ.

## Edge Function `cq-ownership`

- `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`: biến môi trường Supabase Edge. Khóa service role chỉ dành cho RPC nội bộ, không đưa vào app/web.
- `CQ_OWNERSHIP_SIGNING_KEY_PKCS8_BASE64`: Base64 chuẩn có padding của khóa riêng P-256 dạng PKCS#8 DER, không phải PEM. Lưu trong Edge Secrets. Firmware build với **khóa công khai tương ứng** dạng SEC1 không nén (65 byte, bắt đầu `04`). Không thay khóa đang dùng nếu chưa có quy trình cập nhật firmware cho toàn bộ thẻ.
- `CQ_OWNERSHIP_AUTH_ISSUER` (tùy chọn): issuer chính xác trong access token của **Supabase**, mặc định `${SUPABASE_URL}/auth/v1` (bỏ dấu `/` cuối URL gốc). Nếu project dùng issuer Auth khác do custom domain, đặt đúng issuer của project, không đặt issuer Google. Edge luôn xác thực bearer qua `${SUPABASE_URL}/auth/v1/user`, sau đó so issuer, chủ phiên, role, và kiểm tra Google là phương thức duy nhất của tài khoản; hỗ trợ AMR `oauth` và `oidc`. Dùng `--no-verify-jwt` chỉ khi triển khai phiên bản có kiểm tra này.

Migration `007` thêm luồng CQ3. Máy chủ tạo thử thách dùng một lần, ràng buộc đúng tài khoản, khóa công khai của thẻ và đời reset. Thẻ tự tạo danh tính; Edge kiểm chữ ký rồi ghi kho trong một giao dịch. CQ3 **không cần** `CQ_OWNERSHIP_SIGNING_KEY_PKCS8_BASE64` hay cấp danh tính qua USB. Khóa ký hiện hữu vẫn cần cho CQ2. CQ3 không chứng nhận xuất xứ phần cứng; chỉ dùng cho nhóm tin cậy. Không chuyển thẻ CQ2 sang CQ3 tự động.

## Hợp đồng CQ4 (`009`)

- `cq-ownership`, `op: cq3_begin`: gửi `public_key` (65 byte SEC1 không nén, hex thường) và `generation` (`1..2147483647` như CQ3). Trả `{step: 'challenge', challenge}`; `challenge` là `body88` dạng hex. Sau xác nhận nút, `op: cq3_finish` nhận `public_key` và `proof`: hex thường 336 ký tự của `body88 || sig64 || cap16`. ECDSA P-256/SHA-256 ký `body88 || cap16`, chữ ký thô `r || s`, capability không được toàn 0. Proof CQ3 304 ký tự vẫn được hỗ trợ cho thẻ CQ3. Trả `{step: 'linked', tag_id}`; gửi lại proof hợp lệ cùng đời không sinh hàng trùng. CQ4 không cần khóa ký máy chủ, USB hay đăng ký ID trên dashboard.
- `cq_tags.ble_id` khác `null` nhận diện CQ4: `CQ-` + 16 ký tự hex hoa của 8 byte đầu `SHA256(SHA256(public65) || generation_BE32)`. `tx_power` là `0` thấp, `1` vừa, `2` cao; mặc định `1`. `claim_protocol` giữ `3`; gỡ dùng `op: cq3_remove` với `tag_id`. Khi claim đời reset mới của cùng khóa với capability mới, hàng cũ và lịch sử giữ nguyên chủ, hàng cũ được đánh dấu đã gỡ; hàng mới vào **Chưa phân nhóm**. Reset khi offline không cập nhật máy chủ cho tới lúc claim lại.
- RPC chủ thẻ `cq4_context(p_tag_id uuid)` trả `{ble_id, token, config, members, desired_version}`. `token` là `cap16` (32 hex thường). `config` là 48 hex thường của `[LE32 desired_version, group_key16, LE16 mask, self_slot u8, tx_power u8]`. `members` chỉ gồm CQ4 hoạt động, dạng `[{id,slot}]`, slot `0..15` theo UUID tăng dần. Nhóm mặc định hoặc tắt trả `[]`; nhóm bật chỉ có một CQ4 trả chính thẻ ở slot `0`. Cả hai trường hợp có khóa, mask và self slot bằng 0. Nhóm bật đủ hai thẻ CQ4 trở lên dùng chung khóa đến lần đổi thành viên hoặc bật/tắt nhóm; không dùng `desired_version` riêng làm khóa chung.
- RPC chủ thẻ `cq4_set_power(p_tag_id uuid, p_level integer)` trả void. Chỉ đổi `desired_version` của thẻ nếu mức thực sự đổi; không xoay khóa nhóm. RLS của `cq_tags` không mở quyền ghi trực tiếp. Capability và khóa nhóm không đọc trực tiếp từ bảng hoặc qua RLS; không log, cache HTTP hay truyền access token Supabase/Google qua BLE.
- `cq-ownership`, `op: cq4_ack`: gửi `tag_id`, `ack` (136 hex thường của `LE32 version || sig64`). Thẻ chỉ ký sau khi lưu cấu hình, ký đúng `UTF8('cq4-ack-v1') || cap16 || config24` (không NUL). Edge xác thực Google, đọc snapshot service-only rồi kiểm chữ ký. Giao dịch ghi ACK kiểm lại chủ, trạng thái, phiên bản và config hiện tại; thành công trả `{step: 'applied', version}`, gửi lại cùng bản hiện tại không ghi lại. `409 stale_config`: đọc ngữ cảnh mới; `403 invalid_proof`: chữ ký không khớp; `403 not_found`: không có CQ4 hoạt động của chủ. Hai RPC ACK nội bộ không gọi từ app.

## Lịch sử CQ4 (`010`)

Sau `009`, áp `202612010010_cq4_history.sql` và cập nhật Edge `cq-ownership` trong môi trường được xác nhận. `op: cq4_history` nhận `tag_id` và `report` (184 hex thường, `CQR1`). Edge kiểm chữ ký P-256 của đúng thẻ; SQL kiểm lại chủ, đời liên kết, roster đã xác nhận của phiên bản báo cáo và chống trùng theo `(owner_id, observer_id, boot, seq)`. Bảng `cq4_history` chỉ đọc theo RLS; `received_at` là giờ máy chủ nhận, `uptime_ms` tính từ lúc thẻ khởi động. Không chuyển dữ liệu này thành `observed_at` hay tọa độ giả.

Migration chỉ sao lưu được roster đang được xác nhận; không đoán roster cũ không còn dữ liệu. Báo cáo có chữ ký nhưng thiếu roster, thẻ đã gỡ hoặc sai đời liên kết không tự nhập. Các quan sát cũ giữ nguyên. Thu hồi trên máy chủ không tự liên lạc với bo ngoại tuyến.

## Đăng ký danh tính từ USB (chỉ CQ2)

Sau khi đọc khóa công khai **của thẻ** trên trạm USB tin cậy, chạy SQL dưới đây bằng tài khoản quản trị project thử đã áp migration. Không truyền khóa riêng, tên BLE hoặc MAC. So sánh ID trả về với SHA-256 tính độc lập từ 65 byte trên trạm USB.

```sql
with usb(public_key) as (values (decode('<130-ky-tu-hex-cong-khai-tu-USB>', 'hex')))
insert into public.cq_devices(device_id, public_key)
select sha256(public_key), public_key from usb
returning encode(device_id, 'hex');
```

Chỉ thực hiện tạo khóa, cấp danh tính, deploy và áp migration online sau khi xác nhận riêng môi trường đích. Quy trình Android, web, Google và USB: [Cài đặt Supabase và Google](../docs/cai-dat-supabase-google.md).

## Kiểm tra cục bộ

Node 24 trở lên; dùng PGlite đã có cục bộ. Chạy từ thư mục `bodoi`:

```powershell
$env:CQ_PGLITE_DIR = '<duong-dan-den-goi-PGlite-da-cai>'
node --test 'supabase/tests/*.test.mjs'
```

Bộ SQL dùng PGlite trong bộ nhớ với các role và `auth.uid()` tối thiểu. Bài CQ4 áp toàn bộ migration, chạy handler qua WebCrypto với khóa thử tạm, mô phỏng HTTP Auth/PostgREST và gọi SQL dưới role thực trong DB cục bộ. Bộ này không nghiệm thu OAuth, Supabase hay thiết bị thật.
