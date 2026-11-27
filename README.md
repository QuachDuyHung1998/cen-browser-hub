# Cen Proxy

Ứng dụng macOS quản lý các profile trình duyệt độc lập có proxy HTTP/HTTPS, IP cố định riêng và cơ chế chống phát hiện (Antidetect) kết hợp hai lớp:
1. **Đồng bộ môi trường theo vị trí IP** (Múi giờ POSIX + CDP, Ngôn ngữ `Locale`/`Accept-Language` và tọa độ `Geolocation`) trên cả Google Chrome chuẩn lẫn nhân Antidetect.
2. **Tách biệt vân tay phần cứng tầng C++** (Canvas, WebGL, AudioContext, ClientRects, Font, CPU, Hệ điều hành) theo hạt giống (`Seed`) cố định cho từng profile khi cài thêm nhân **Fingerprint Chromium**.

## Mở ứng dụng

Trên Mac Apple Silicon chạy macOS 14 trở lên, cài **Google Chrome** (hoặc thêm **Fingerprint Chromium** vào `/Applications` nếu cần tách biệt vân tay phần cứng C++) rồi mở **dist/Cen Proxy.app**. Có thể kéo ứng dụng vào `/Applications`. Nếu cần tự build từ mã nguồn:

~~~sh
sh scripts/package.sh
~~~

## Tạo và sử dụng profile

1. Chọn **Tạo profile**, nhập tên. Nhóm, thẻ và ghi chú là tùy chọn.
2. Trong **Proxy**, dán nhanh chuỗi `host:port:user:pass` hoặc `http://user:pass@host:port` rồi chọn **Điền**, hoặc nhập từng trường. Chọn **HTTP** cho `http://` (phổ biến nhất) và **HTTPS** cho `https://` (proxy bọc TLS).
3. Trong **Chống phát hiện**:
   - **Nhân trình duyệt**: Mặc định ở chế độ **Tự động** (nếu máy có `Fingerprint Chromium.app` hoặc `Chromium.app` của Fingerprint-Chromium trong `/Applications`, app tự động dùng nhân Antidetect C++; nếu chưa cài sẽ chạy Google Chrome chuẩn). Cũng có thể chỉ định đường dẫn `.app` riêng.
   - **Mã vân tay (Seed)**: Mỗi profile được cấp sẵn một mã số riêng cố định để tạo vân tay phần cứng nhất quán qua các lần mở (khi nhân bản profile sẽ tự sinh Seed mới).
   - **Đồng bộ theo IP**: Khi bật tự động, ngay lúc đo IP qua proxy, ứng dụng ghi nhận quốc gia, múi giờ và tọa độ của IP để đồng bộ `Intl.DateTimeFormat`, `Date`, ngôn ngữ web và `Geolocation` cho toàn bộ tab của profile mà không tiêm mã JavaScript giả lập vào trang.
4. Trong **Trình duyệt**, chọn ngôn ngữ mặc định, trang mở đầu (mỗi URL một dòng), vị trí, kích thước cửa sổ và thư mục tải xuống.

Bấm **Lưu và kiểm tra IP** để đo IP và vị trí qua proxy, sau đó chọn **Lưu và mở**. **⌘Q** thoát cửa sổ quản lý trong khi tiến trình nền tiếp tục duy trì các phiên đang chạy.

## Kiểm thử

~~~sh
sh scripts/test.sh
~~~

Bộ kiểm thử chạy tự động với hai phiên trình duyệt headless, kiểm tra tách chuỗi proxy, sao lưu/nhập, sinh mã vân tay riêng khi nhân bản, cờ khởi chạy Antidetect C++, đồng bộ múi giờ và ngôn ngữ thực tế theo IP proxy, không lộ cờ `navigator.webdriver`, tách cookie, dự phòng dịch vụ đo IP, ngắt truyền tải khi lỗi mạng và dọn dữ liệu khi xóa profile.

### Nghiệm thu với hai proxy thật

~~~sh
python3 tools/probe_server.py --cert /path/to/fullchain.pem --key /path/to/private-key.pem --port 8443
~~~

Mở đường dẫn do máy chủ in ra trên cả hai profile để đối chiếu IP đầu ra và kiểm tra ngắt kết nối độc lập khi tải tệp lớn.

## Dữ liệu và phạm vi

Giao diện SwiftUI giao tiếp với tiến trình nền qua Unix socket riêng tư của tài khoản macOS hiện tại. Mỗi phiên dùng thư mục dữ liệu, cổng proxy loopback, biến môi trường múi giờ và đường ống DevTools riêng, đồng thời tắt QUIC, dự đoán DNS nền, Chrome Sync và UDP ngoài proxy.

Thông tin profile nằm ở **~/Library/Application Support/CenProxy/profiles.json**, dữ liệu trình duyệt nằm trong **Profiles** cùng thư mục.
