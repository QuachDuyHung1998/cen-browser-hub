# Cen Browser Hub

Ứng dụng macOS quản lý các profile trình duyệt độc lập có proxy HTTP/HTTPS hoặc OpenVPN, IP cố định riêng và cơ chế chống phát hiện (Antidetect) kết hợp hai lớp:
1. **Đồng bộ môi trường theo vị trí IP** (Múi giờ POSIX + CDP, Ngôn ngữ `Locale`/`Accept-Language` và tọa độ `Geolocation`) trên cả Google Chrome chuẩn lẫn nhân Antidetect.
2. **Tách biệt vân tay phần cứng tầng C++** (Canvas, WebGL, AudioContext, ClientRects, Font, CPU, Hệ điều hành) theo hạt giống (`Seed`) cố định cho từng profile khi cài thêm nhân **Fingerprint Chromium**.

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

1. Chọn **Tạo profile**, nhập tên. Nhóm, thẻ phân loại và ghi chú là tùy chọn. Thẻ giúp tìm và lọc profile theo nhiều nhãn, phân cách bằng dấu phẩy.
2. Trong **Proxy**, dán nhanh chuỗi `host:port:user:pass` hoặc `http://user:pass@host:port` rồi chọn **Điền**, hoặc nhập từng trường. Chọn **HTTP** cho `http://` (phổ biến nhất) và **HTTPS** cho `https://` (proxy bọc TLS).
3. Trong **Chống phát hiện**:
   - **Nhân trình duyệt**: Mặc định ở chế độ **Tự động** (nếu máy có `Fingerprint Chromium.app` hoặc `Chromium.app` của Fingerprint-Chromium trong `/Applications`, app tự động dùng nhân Antidetect C++; nếu chưa cài sẽ chạy Google Chrome chuẩn). Cũng có thể chỉ định đường dẫn `.app` riêng.
   - **Mã vân tay (Seed)**: Mỗi profile được cấp sẵn một mã số riêng cố định để tạo vân tay phần cứng nhất quán qua các lần mở (khi nhân bản profile sẽ tự sinh Seed mới).
   - **Đồng bộ theo IP**: Khi bật tự động, ngay lúc đo IP qua proxy, ứng dụng ghi nhận quốc gia, múi giờ và tọa độ của IP để đồng bộ `Intl.DateTimeFormat`, `Date`, ngôn ngữ web và `Geolocation` cho toàn bộ tab của profile mà không tiêm mã JavaScript giả lập vào trang.
4. Trong **Trình duyệt**, chọn ngôn ngữ web, trang mở đầu (mỗi URL một dòng), kích thước cửa sổ và thư mục tải xuống. Khi tự khớp ngôn ngữ theo IP đang bật, trường ngôn ngữ đóng vai trò dự phòng khi chưa xác định được quốc gia IP.

Bấm **Lưu và kiểm tra IP** để đo IP và vị trí qua proxy, sau đó chọn **Lưu và mở**. **⌘Q** thoát cửa sổ quản lý trong khi tiến trình nền tiếp tục duy trì các phiên đang chạy.

IP ghim cần một proxy hoặc VPN có IP đầu ra ổn định cho mọi đích đến. Khi lần xác minh gần nhất đã quá 45 giây, kết nối web mới sẽ chờ ứng dụng đo lại IP. Cột **Lần đo gần nhất** hiển thị địa chỉ và thời điểm đo. Với proxy xoay IP theo từng kết nối, trang web có thể thấy địa chỉ khác với dịch vụ đo. Khi đổi giao thức của proxy có xác thực, hãy nhập lại mật khẩu.

Sau khi nhập bản sao lưu, hãy chọn lại ứng dụng trình duyệt riêng trong **Sửa profile → Chống phát hiện** nếu cần. Nếu lần đo chỉ trả về địa chỉ IP, Cen Browser Hub chỉ dùng lại vị trí đã xác minh cho chính IP đó.

### Dùng tệp OpenVPN cho một profile

1. Mở **Tạo profile** hoặc **Sửa profile**, vào **Proxy → OpenVPN** rồi bấm **Chọn tệp .ovpn…**.
2. Nếu nhà cung cấp VPN cấp tên đăng nhập và mật khẩu, nhập cả hai vào form. Nếu dùng chứng chỉ, để trống tên đăng nhập. Giữ tệp cấu hình và các tệp chứng chỉ, khóa mà nó tham chiếu ở vị trí ban đầu.
3. Với profile mới, bấm **Lưu và kiểm tra IP**. Với profile vừa sửa, bấm **Lưu**, đóng phiên cũ nếu đang chạy, rồi chọn **Kiểm tra IP**. Đối chiếu IP hiển thị với IP mong đợi trước khi chọn **Lưu và mở**.

Mỗi phiên mở một đường hầm riêng và gửi yêu cầu web cùng truy vấn DNS của các trang qua đường hầm đó. Chrome đang mở bên ngoài Cen Browser Hub tiếp tục sử dụng kết nối mạng hiện tại. Khi phát hiện VPN ngắt, Cen Browser Hub chặn lưu lượng của phiên. Khi đóng phiên, ứng dụng cũng đóng đường hầm.

Bản Apple Silicon đóng gói sẵn OvpnLane. Người dùng có thể mở profile trực tiếp mà không cần chạy OpenVPN Connect, Docker hoặc cấp quyền quản trị. Dùng cấu hình OpenVPN kiểu TUN. TAP, đăng nhập SSO qua trình duyệt, MFA tương tác và khóa riêng yêu cầu nhập cụm mật khẩu chưa được hỗ trợ. Khi nhập bản sao lưu, hãy chọn lại tệp và nhập lại mật khẩu nếu có. [OvpnLane v0.0.5](https://github.com/debba/ovpnlane/releases/tag/v0.0.5)

## Kiểm thử

~~~sh
sh scripts/test.sh
~~~

Bộ kiểm thử chạy tự động với hai phiên trình duyệt headless, kiểm tra tách chuỗi proxy, sao lưu/nhập, sinh mã vân tay riêng khi nhân bản, cờ khởi chạy Antidetect C++, đồng bộ múi giờ và ngôn ngữ thực tế theo IP proxy, không lộ cờ `navigator.webdriver`, tách cookie, dự phòng dịch vụ đo IP, ngắt truyền tải khi lỗi mạng và dọn dữ liệu khi xóa profile.

Khi đã cài Fingerprint Chromium, chạy lệnh dưới đây để kiểm tra tự nhận diện, hai profile qua proxy và dấu vân tay trên các cửa sổ trình duyệt tạm. Phép đo so sánh hai Seed, lặp lại cùng Seed sau khi mở lại, và kiểm tra lựa chọn hệ điều hành, thương hiệu cùng số nhân CPU.

~~~sh
sh scripts/test.sh --antidetect
~~~

Để kiểm tra OpenVPN đầu cuối, chạy lệnh bên dưới khi bộ kiểm thử trên đã hoàn tất và Docker Desktop đang chạy. Lệnh dựng máy chủ VPN cục bộ có DNS và trang HTTP/HTTPS riêng, ngắt máy chủ để kiểm tra cơ chế chặn, rồi dọn môi trường thử nghiệm.

~~~sh
python3 Tests/check_openvpn.py
~~~

### Nghiệm thu với hai proxy thật

~~~sh
python3 tools/probe_server.py --cert /path/to/fullchain.pem --key /path/to/private-key.pem --port 8443
~~~

Mở đường dẫn do máy chủ in ra trên hai profile đã ghim hai IP khác nhau. Tải một tệp ở mỗi profile và đối chiếu IP máy chủ ghi cho từng phần tải với IP đã ghim. Trong lúc tải, ngắt một proxy rồi kiểm tra profile còn lại vẫn tải đến hết. Khi nối lại proxy vừa ngắt, kiểm tra IP trước khi tiếp tục phần tải dở.

## Dữ liệu và phạm vi

Giao diện SwiftUI giao tiếp với tiến trình nền qua Unix socket riêng tư của tài khoản macOS hiện tại. Mỗi phiên dùng thư mục dữ liệu, cổng proxy loopback, biến môi trường múi giờ và đường ống DevTools riêng, đồng thời tắt QUIC, dự đoán DNS nền, Chrome Sync và UDP ngoài proxy.

Trên máy cài mới, danh sách profile nằm ở `~/Library/Application Support/CenBrowserHub/profiles.json`, dữ liệu trình duyệt ở thư mục `Profiles` bên cạnh và tệp tải xuống mặc định ở `~/Downloads/CenBrowserHub/<ID profile>/`.

Khi nâng cấp từ **Cen Proxy**, ứng dụng tự dùng lại các thư mục `CenProxy` đã có trong Application Support và Downloads. Bạn có thể mở lại các profile hiện tại và nhập các bản sao lưu JSON cũ.
