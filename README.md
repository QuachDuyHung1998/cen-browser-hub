# Cen Browser Hub 1.5.2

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

1. Chọn **Tạo profile**, nhập tên và email nếu cần. Email dùng để tìm kiếm trong danh sách profile và được lưu trong bản sao lưu cấu hình. Nhóm, thẻ phân loại và ghi chú là tùy chọn. Thẻ giúp tìm và lọc profile theo nhiều nhãn, phân cách bằng dấu phẩy.
2. Trong **Proxy**, dán nhanh chuỗi `host:port:user:pass` hoặc `http://user:pass@host:port` rồi chọn **Điền**, hoặc nhập từng trường. Chọn **HTTP** cho `http://` (phổ biến nhất) và **HTTPS** cho `https://` (proxy bọc TLS).
3. Trong **Chống phát hiện**:
   - **Nhân trình duyệt**: Mặc định ở chế độ **Tự động** (nếu máy có `Fingerprint Chromium.app` hoặc `Chromium.app` của Fingerprint-Chromium trong `/Applications`, app tự động dùng nhân Antidetect C++; nếu chưa cài sẽ chạy Google Chrome chuẩn). Cũng có thể chỉ định đường dẫn `.app` riêng.
   - **Mã vân tay (Seed)**: Mỗi profile được cấp sẵn một mã số riêng cố định để tạo vân tay phần cứng nhất quán qua các lần mở (khi nhân bản profile sẽ tự sinh Seed mới).
   - **Đồng bộ theo IP**: Khi bật tự động, ngay lúc đo IP qua proxy, ứng dụng ghi nhận quốc gia, múi giờ và tọa độ của IP để đồng bộ `Intl.DateTimeFormat`, `Date`, ngôn ngữ web và `Geolocation` cho toàn bộ tab của profile mà không tiêm mã JavaScript giả lập vào trang.
4. Trong **Trình duyệt**, chọn ngôn ngữ web, trang mở đầu (mỗi URL một dòng), kích thước cửa sổ và thư mục tải xuống. Khi tự khớp ngôn ngữ theo IP đang bật, trường ngôn ngữ đóng vai trò dự phòng khi chưa xác định được quốc gia IP.

Bấm **Lưu và kiểm tra IP** để đo IP và vị trí bằng trình duyệt tạm chạy ẩn. Khi profile chưa ghim IP, đối chiếu kết quả rồi chọn **Lưu và mở**. Ứng dụng đo lại trong phiên thật trước khi mở trang. Với profile đã ghim, kiểm tra từ trạng thái đã đóng sẽ trả về trạng thái đã đóng. Bấm **Mở** khi muốn sử dụng. **⌘Q** thoát cửa sổ quản lý trong khi tiến trình nền tiếp tục duy trì các phiên đang chạy.

### Quản lý nhiều profile

- Dùng **⌘** hoặc **Shift** để chọn nhiều dòng, sau đó kiểm tra IP, đóng phiên hoặc đổi nhóm. Tối đa ba profile trong mỗi đợt kiểm tra. Bấm sao để đánh dấu yêu thích. Có thể tìm theo email và sắp xếp theo tên, lần mở gần nhất hoặc hạn proxy.
- Trong **Quản lý proxy**, lưu địa chỉ HTTP/HTTPS và tên đăng nhập. Khi tạo profile, chọn máy chủ từ thư viện và nhập mật khẩu riêng. Thư viện hiển thị cả các proxy đang dùng chưa được lưu. Ngày hết hạn dùng chung cho các profile có cùng giao thức, máy chủ, cổng và tài khoản. Cảnh báo hiện khi còn tối đa bảy ngày hoặc đã hết hạn.
- Khi sửa kết nối trong lúc phiên đang chạy, bảng ưu tiên IP ghim của phiên hiện tại. Lệnh **Kiểm tra IP** đo phiên này. Menu sao chép phân biệt IP phiên, IP đã lưu và IP đo được. Bấm **Mở lại** để áp dụng cấu hình mới. Thao tác này sẽ đóng tab và ngắt lượt tải đang chạy.
- Chọn một dòng rồi bấm **Lịch sử** để xem tối đa 40 sự kiện gần nhất. **Đo dung lượng** tính kích thước tệp trong thư mục trình duyệt. Sau khi đóng phiên có thể **Dọn cache**. Chức năng này chỉ dọn các thư mục Cache, Code Cache, GPUCache, ShaderCache và GrShaderCache.

### Nhập, sao lưu và khôi phục

**Sao lưu → Nhập JSON hoặc CSV** nhận tệp JSON cũ hoặc CSV UTF-8. Hai cột bắt buộc là `name` và `proxy`. Tên cột khác có thể bỏ. CSV không chứa mật khẩu. Nhập mật khẩu ở phần sửa profile sau khi nhập.

~~~csv
name,email,proxy,username,group,tags,ip,pages,note
Studio 01,studio@example.com,https://proxy.example:8443,studio,Video,"ưu tiên,video",192.0.2.10,https://www.youtube.com/,Kênh chính
~~~

Màn hình xác nhận báo số ID và IP trùng. Mặc định, ứng dụng đặt lại thư mục tải xuống theo từng profile trên máy hiện tại. Chỉ giữ đường dẫn từ tệp khi đã kiểm tra. Giới hạn tệp nhập và yêu cầu đã mã hóa là 128 MiB, mỗi profile tối đa 8 MiB. Danh sách trả về theo từng trang tối đa 128 dòng.

Ứng dụng lưu tối đa năm bản cấu hình cục bộ trong thư mục **Backups** cạnh **profiles.json**. Chọn **Sao lưu → Khôi phục bản tự lưu** sau khi đã đóng mọi phiên. Khôi phục thay thế cấu hình và thư viện proxy. Nếu tệp chính không đọc được, ứng dụng cho chọn bản tự lưu hoặc nhập JSON và giữ tệp lỗi riêng. Bản tự lưu có lịch sử và tham chiếu Keychain. Có thể cần nhập lại mật khẩu. Bản JSON xuất thủ công chỉ chứa cấu hình profile, không chứa lịch sử, mật khẩu, thư viện proxy độc lập hoặc dữ liệu trình duyệt. Xóa dữ liệu trình duyệt sẽ không thể khôi phục cookie bằng bản cấu hình.

IP ghim cần một proxy hoặc VPN có IP đầu ra ổn định cho mọi đích đến. Khi lần xác minh gần nhất đã quá 45 giây, kết nối web mới sẽ chờ ứng dụng đo lại IP. Cột **Lần đo gần nhất** hiển thị địa chỉ và thời điểm đo. Với proxy xoay IP theo từng kết nối, trang web có thể thấy địa chỉ khác với dịch vụ đo. Khi đổi giao thức của proxy có xác thực, hãy nhập lại mật khẩu.

Sau khi nhập bản sao lưu, hãy chọn lại ứng dụng trình duyệt riêng trong **Sửa profile → Chống phát hiện** nếu cần. Nếu lần đo chỉ trả về địa chỉ IP, Cen Browser Hub chỉ dùng lại vị trí đã xác minh cho chính IP đó.

### Dùng tệp OpenVPN cho một profile

1. Mở **Tạo profile** hoặc **Sửa profile**, vào **Proxy → OpenVPN** rồi bấm **Chọn tệp .ovpn…**.
2. Nếu nhà cung cấp VPN cấp tên đăng nhập và mật khẩu, nhập cả hai vào form. Nếu dùng chứng chỉ, để trống tên đăng nhập. Giữ tệp cấu hình và các tệp chứng chỉ, khóa mà nó tham chiếu ở vị trí ban đầu.
3. Để trống **DNS qua VPN** để dùng DNS của máy chủ. Nếu muốn dùng DNS riêng, chọn **Chọn DNS** hoặc nhập tối đa ba địa chỉ IPv4 hoặc IPv6, cách nhau bằng dấu phẩy.
4. Với profile mới, bấm **Lưu và kiểm tra IP**. Với profile vừa sửa, bấm **Lưu**, đóng phiên cũ nếu đang chạy, rồi chọn **Kiểm tra IP**. Đối chiếu IP hiển thị với IP mong đợi trước khi chọn **Lưu và mở**.

Từ bản 1.5.1, **Dùng Google DNS khi VPN không cấp DNS** mặc định bật cho cả profile cũ và mới. Khi OvpnLane xác nhận danh sách DNS trống, ứng dụng đóng đường hầm đầu tiên và kết nối lại tối đa một lần với [Google Public DNS](https://developers.google.com/speed/public-dns/docs/using). Google nhận tên miền truy vấn qua VPN. Khi đo thành công, **Lịch sử** ghi rõ nếu đã dùng DNS dự phòng. Có thể tắt tùy chọn này trong **Sửa profile → Proxy → OpenVPN**. DNS nhập riêng luôn được ưu tiên và tắt cơ chế dự phòng.

VPN có thể kết nối thành công nhưng không tra được tên miền của dịch vụ đo IP. [OvpnLane](https://github.com/debba/ovpnlane/blob/v0.0.5/README.md#curl-and-dns) không dùng DNS hệ thống để phân giải tên miền đích. Nếu gặp lỗi **SOCKS 4**, hãy kiểm tra DNS và khả năng truy cập máy đích từ VPN. Nếu VPN đã cấp DNS nhưng máy chủ DNS đó không phản hồi, hãy chọn thủ công một DNS được mạng VPN cho phép rồi đo lại. Việc đổi DNS giữ nguyên IP ghim và xóa kết quả đo của cấu hình cũ.

Mỗi phiên mở một đường hầm riêng và gửi yêu cầu web cùng truy vấn DNS của các trang qua đường hầm đó. Chrome đang mở bên ngoài Cen Browser Hub tiếp tục sử dụng kết nối mạng hiện tại. Khi phát hiện VPN ngắt, Cen Browser Hub chặn lưu lượng của phiên. Khi đóng phiên, ứng dụng cũng đóng đường hầm.

Bản Apple Silicon đóng gói sẵn OvpnLane. Người dùng có thể mở profile trực tiếp mà không cần chạy OpenVPN Connect, Docker hoặc cấp quyền quản trị. Dùng cấu hình OpenVPN kiểu TUN. TAP, đăng nhập SSO qua trình duyệt, MFA tương tác và khóa riêng yêu cầu nhập cụm mật khẩu chưa được hỗ trợ. Khi nhập bản sao lưu, hãy chọn lại tệp và nhập lại mật khẩu nếu có. [OvpnLane v0.0.5](https://github.com/debba/ovpnlane/releases/tag/v0.0.5)

## Kiểm thử

~~~sh
sh scripts/test.sh
~~~

Các ca hồi quy gồm truyền 1.000 profile qua nhiều trang, hủy kiểm tra, khôi phục JSON lỗi, kiểm tra cache, nhập CSV và đọc cấu hình profile cũ. Trình giả lập OvpnLane kiểm tra DNS máy chủ, DNS riêng, dự phòng IPv4/IPv6, lỗi xác thực và lỗi SOCKS bằng trình duyệt ẩn với máy chủ HTTPS cục bộ.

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

## Cập nhật ứng dụng

Vào **Sao lưu → Cập nhật ứng dụng**. Bản dựng cục bộ cho phép kiểm tra GitHub Releases thủ công hoặc khi khởi động nếu đã bật tùy chọn. Chức năng này chỉ lấy thông tin phiên bản công khai của kho QuachDuyHung1998/cen-browser-hub.

Bản phân phối hỗ trợ [Sparkle](https://sparkle-project.org/documentation/publishing/). Chạy **sh scripts/prepare-sparkle.sh** để tải bộ công cụ đã cố định phiên bản và kiểm tra checksum. Dùng **.build/sparkle/2.11.1/bin/generate_keys** để thiết lập khóa ký trên máy phát hành nếu chưa có. Giữ khóa riêng trong Keychain. Khi chạy **sh scripts/package.sh --distribute**, ngoài biến ký Developer ID và notarization, đặt **CEN_UPDATE_PUBLIC_KEY** bằng khóa công khai Sparkle và **CEN_UPDATE_FEED** bằng địa chỉ HTTPS của appcast. Đặt ZIP đã ký trong thư mục phát hành, dùng công cụ **generate_appcast** cùng bộ khóa để tạo appcast và phát hành cả ZIP lẫn appcast trên máy chủ. Người dùng có thể bật kiểm tra và tải tự động từ giao diện cập nhật.
