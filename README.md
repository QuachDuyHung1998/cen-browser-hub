# Cen Browser Hub 1.6.0

Ứng dụng macOS quản lý các profile trình duyệt độc lập hỗ trợ proxy **HTTP**, **HTTPS**, **SOCKS5** và đường hầm **OpenVPN** cô lập theo từng phiên, kết hợp cơ chế chống phát hiện (Antidetect) hai lớp:
1. **Đồng bộ môi trường theo vị trí IP** (Múi giờ POSIX + CDP, Ngôn ngữ `Locale`/`Accept-Language` và tọa độ `Geolocation`) trên cả Google Chrome chuẩn lẫn nhân Antidetect.
2. **Tách biệt vân tay phần cứng tầng C++** (Canvas, WebGL, AudioContext, ClientRects, Font, CPU, RAM, Hệ điều hành, WebRTC) theo hạt giống (`Seed`) cố định cho từng profile khi cài thêm nhân **Fingerprint Chromium**.

## Mở ứng dụng

Trên Mac Apple Silicon chạy macOS 14 trở lên, cài **Google Chrome** (hoặc thêm **Fingerprint Chromium** vào `/Applications` nếu cần tách biệt vân tay phần cứng C++) rồi mở **dist/Cen Browser Hub.app**. Có thể kéo ứng dụng vào `/Applications`. Nếu cần tự build từ mã nguồn:

~~~sh
sh scripts/package.sh
~~~

Để tạo ZIP phát hành cho máy khác, dùng chứng chỉ **Developer ID Application** và một profile xác thực đã lưu bằng `xcrun notarytool store-credentials` trong Keychain. Lệnh sau ký app cùng hai helper, gửi bản dựng cho Apple xét duyệt, gắn vé notarization rồi tạo **dist/Cen Browser Hub.zip**. [Tài liệu notarization của Apple](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

~~~sh
CEN_SIGN_IDENTITY='Developer ID Application: Tên nhà phát triển (TEAMID)' \
CEN_NOTARY_PROFILE='cen-notary' sh scripts/package.sh --distribute
~~~

## Tạo và sử dụng profile

1. Chọn **Tạo profile** (`⌘N`), nhập tên, email, nhóm, thẻ phân loại và ghi chú nếu cần.
2. Trong tab **Proxy & IP**:
   - Hỗ trợ 4 loại kết nối: **HTTP**, **HTTPS** (proxy bọc TLS), **SOCKS5** (chuyển tiếp TCP và phân giải tên miền từ xa qua SOCKS5 chống rò rỉ DNS) và **OpenVPN** (`.ovpn`).
   - Có thể bấm **Dán** để tự tách nhanh chuỗi `host:port:user:pass`, `http://user:pass@host:port` hoặc `socks5://user:pass@host:port`, chọn từ **Thư viện Proxy**, và bấm **Kiểm tra thử Proxy** ngay trong biểu mẫu để xem độ trễ (`ms`), IP ra cùng mã quốc gia trước khi lưu.
   - Mật khẩu mặc định được lưu an toàn vào **macOS Keychain**.
   - Chọn **Chế độ xác minh IP** phù hợp:
     - **Ghim IP cố định (Xác nhận thủ công)**: Mỗi profile giữ một IP đầu ra độc nhất và dừng xác nhận trước lần mở đầu tiên.
     - **Tự động ghim IP cố định lần đầu**: Tự lưu ghim IP ngay ở lần mở đầu tiên nếu IP chưa trùng với profile khác, sau đó mở thẳng trang web.
     - **Proxy xoay IP (Động)**: Dành cho proxy dân cư / mobile xoay IP liên tục; không khóa phiên khi IP đổi và hỗ trợ tùy chọn **Khóa mã quốc gia** (ví dụ `US`, `VN`, `JP`) để tự động chặn lưu lượng nếu IP xoay lạc sang nước khác.
3. Trong tab **Chống phát hiện**:
   - **Nhân trình duyệt**: Mặc định **Tự động** (ưu tiên `Fingerprint Chromium.app` trong `/Applications`, nếu chưa cài sẽ dùng Google Chrome chuẩn).
   - **Vân tay phần cứng & WebRTC**: Tùy chỉnh Seed, Hệ điều hành (`macOS`, `Windows`, `Linux`), Thương hiệu (`Chrome`, `Edge`, `Opera`, `Vivaldi`), Số nhân CPU, Bộ nhớ RAM và Chính sách WebRTC.
   - **Đồng bộ theo IP**: Khớp tự động Múi giờ, Ngôn ngữ web và tọa độ Geolocation theo quốc gia/vị trí của IP đầu ra mà không tiêm script giả lập vào DOM trang web.
4. Trong tab **Trình duyệt & Tiện ích**:
   - Chọn ngôn ngữ dự phòng, trang mở đầu, thư mục tải xuống, kích thước/tọa độ cửa sổ (tự động xếp lệch vị trí cho profile mới và tự ghi nhớ vị trí cửa sổ khi đóng phiên).
   - Gắn thêm các thư mục **Tiện ích mở rộng (Unpacked Extensions)** riêng cho profile hoặc bật tiện ích dùng chung cho toàn bộ profile.

### Quản lý đa phiên, Cookie, Chẩn đoán & Menu Bar

- **Thanh thống kê & Bộ lọc thông minh**: Lọc nhanh các phiên *Đang hoạt động*, *Yêu thích*, *Cần chú ý* (phiên lỗi hoặc proxy sắp hết hạn), lọc theo giao thức (`HTTP`, `HTTPS`, `SOCKS5`, `OpenVPN`), trạng thái và thẻ.
- **Thao tác hàng loạt & Quản lý cửa sổ**: Chọn nhiều dòng bằng **⌘** hoặc **Shift** để **Mở phiên**, **Kiểm tra IP**, **Chia lưới cửa sổ**, **Gán Proxy**, **Đổi nhóm**, **Gắn thẻ**, **Đóng phiên** hoặc **Chuyển vào Thùng rác**. Menu **Cửa sổ** trên thanh công cụ và trên **macOS Menu Bar** cho phép chia lưới đều màn hình (`⌥⌘G`) hoặc xếp tầng (`⌥⌘C`) mọi cửa sổ đang mở.
- **Quản lý Cookie (JSON & Netscape)**: Đọc, sao chép, xuất/nhập tệp hoặc dán trực tiếp cookie ở cả hai định dạng **JSON** (EditThisCookie / Cookie-Editor) và **Netscape HTTP Cookie File** ngay cả khi profile đang mở hoặc đang đóng (chế độ ngoại tuyến chặn mạng hoàn toàn).
- **Trang Tự chẩn đoán Vân tay**: Bấm **Chẩn đoán** trên profile để mở tab kiểm tra nội bộ hiển thị trực quan IP, Quốc gia, Múi giờ `Intl`/`Date`, Locale, WebRTC ICE, `navigator.webdriver` và mã băm thực tế của Canvas, WebGL, AudioContext, ClientRects, Font.
- **Thư viện Proxy nâng cao**: Lưu mật khẩu proxy vào Keychain để dùng chung cho nhiều profile, hỗ trợ **Dán hàng loạt** nhiều dòng proxy và **Kiểm tra tất cả** để đo độ trễ cùng quốc gia ngay trong thư viện.

### Sao lưu mã hóa AES-256, Thùng rác & Dọn dữ liệu

- **Sao lưu mã hóa AES-256-GCM (`.cenbackup`)**: Vào **Sao lưu → Sao lưu mã hóa AES-256 & Dọn dữ liệu** để đóng gói toàn bộ Profile, Thư viện Proxy, mật khẩu trong Keychain và tùy chọn đính kèm **Cookies & Local Storage** (bỏ qua Cache nặng) vào một tệp được mã hóa bằng mật khẩu (PBKDF2-HMAC-SHA256 200.000 vòng + AES-256-GCM).
- **Nhập/Xuất JSON & CSV**: Tương thích ngược với các bản sao lưu JSON cũ và tệp CSV UTF-8 (`name,email,proxy,username,group,tags,ip,pages,note`).
- **Thùng rác & Dọn dữ liệu mồ côi**: Profile chuyển vào **Thùng rác** giữ nguyên cấu hình, mật khẩu và dữ liệu trình duyệt để khôi phục bất kỳ lúc nào. Công cụ **Dọn dữ liệu mồ côi** quét thư mục `Profiles/` để gắn lại hoặc xóa sạch các thư mục không còn liên kết.

### Dùng tệp OpenVPN cho một profile

1. Mở **Tạo profile** hoặc **Sửa profile**, vào **Proxy & IP → OpenVPN** rồi bấm **Chọn tệp .ovpn…**.
2. Nhập tài khoản/mật khẩu VPN nếu có, hoặc để trống nếu dùng chứng chỉ.
3. Có thể để trống **DNS qua VPN** (tự dùng DNS của máy chủ VPN kèm cơ chế dự phòng Google Public DNS khi danh sách DNS trống) hoặc chọn DNS riêng (Cloudflare, Google, Quad9).

Bản Apple Silicon đóng gói sẵn [OvpnLane v0.0.5](https://github.com/debba/ovpnlane/releases/tag/v0.0.5), mở đường hầm riêng ở không gian người dùng mà không cần quyền quản trị hay thay đổi kết nối mạng toàn hệ thống.

### Tự động hóa (Local REST & CDP API)

Vào **Tự động hóa (API)** ở thanh bên để bật máy chủ điều khiển cục bộ trên `127.0.0.1` (yêu cầu header `Authorization: Bearer <API_TOKEN>`):

- `GET /api/v1/status` — Trạng thái tiến trình nền và nhân Antidetect.
- `GET /api/v1/profiles` — Danh sách profile, trạng thái và IP.
- `POST /api/v1/profiles/<ID>/open` · `close` · `check` — Mở, đóng hoặc kiểm tra IP profile.
- `GET` / `POST /api/v1/profiles/<ID>/cookies` — Xuất hoặc nạp Cookie tự động.
- `POST /api/v1/profiles/<ID>/cdp` — Gửi lệnh Chrome DevTools Protocol (`{"method": "...", "params": {...}}`) trực tiếp tới phiên đang mở.

## Kiểm thử

~~~sh
sh scripts/test.sh
~~~

Khi đã cài Fingerprint Chromium, chạy thêm kiểm thử vân tay phần cứng C++:

~~~sh
sh scripts/test.sh --antidetect
~~~

Kiểm thử tích hợp OpenVPN đầu cuối với Docker Desktop:

~~~sh
python3 Tests/check_openvpn.py
~~~
