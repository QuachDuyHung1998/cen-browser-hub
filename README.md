# Cen Proxy

Ứng dụng macOS quản lý các profile Google Chrome có proxy HTTP hoặc HTTPS và IP cố định riêng. Giao diện dùng tiếng Việt. Có thể dùng cùng lúc nhiều profile cho các website khác nhau.

## Mở ứng dụng

Trên Mac Apple Silicon chạy macOS 14 trở lên, cài Google Chrome rồi mở **dist/Cen Proxy.app**. Có thể kéo ứng dụng vào Applications. Bản đóng gói được ký ad-hoc để dùng trên máy cá nhân. Nếu chính sách của máy yêu cầu bản dựng nội bộ, có thể build từ mã nguồn bằng Command Line Tools của Apple.

~~~sh
sh scripts/package.sh
~~~

## Tạo và sử dụng profile

1. Chọn **Tạo profile**, nhập tên. Nhóm, thẻ và ghi chú là tùy chọn. Các thẻ phân cách bằng dấu phẩy.
2. Trong **Proxy**, chọn giao thức theo địa chỉ sau `curl --proxy`. Chọn **HTTP** cho `http://` và **HTTPS** cho `https://`, rồi điền máy chủ và cổng. Cả hai loại proxy đều mở được trang HTTPS. Với proxy HTTP, thông tin xác thực Basic đi qua kết nối chưa mã hóa giữa Mac và proxy. Nếu nhà cung cấp xác thực Basic, điền tài khoản và mật khẩu. Nếu họ xác thực bằng IP mạng nhà, để trống hai trường. **Ghi nhớ trong macOS Keychain** cho phép dùng lại mật khẩu sau khi tiến trình nền kết thúc.
3. Có thể để trống **IP cố định**. Chọn **Lưu và kiểm tra IP**. Một phiên Chrome mới sẽ đo IP qua proxy. Kiểm tra con số ở hàng profile, rồi chọn **Lưu và mở**. App đo lại trước khi ghi nhận. Nếu nhà cung cấp đã giao một IP cụ thể, có thể điền trước để đối chiếu ngay lần đầu.
4. Trong **Trình duyệt**, chọn ngôn ngữ web, trang mở đầu (mỗi URL một dòng), vị trí, kích thước cửa sổ và thư mục tải xuống. Mặc định, tệp tải về nằm trong một thư mục con riêng của **Downloads/CenProxy**.

Bấm vào hàng để xem kết quả kiểm tra, lý do bị chặn và thao tác cho phiên. Nút **Mở** đưa phiên hiện tại lên trước. **Đóng phiên** đóng các tab Chrome của riêng profile đó. **⌘Q** thoát giao diện quản lý trong khi tiến trình nền duy trì các phiên và lượt tải. Mở lại app để xem trạng thái.

## Đổi proxy, nhân bản và khôi phục

- **Sửa profile** cho phép đổi tên, nhóm và cài đặt. Mỗi profile có một mã cố định nên đổi tên giữ được dữ liệu đăng nhập. Sau khi đổi máy chủ, cổng hoặc tài khoản proxy, điền mật khẩu tương ứng và đóng rồi mở lại phiên. Khi biểu mẫu xóa IP cũ, có thể đo và xác nhận lại IP mới.
- **Nhân bản cài đặt** sao chép nhóm, thẻ, ngôn ngữ, danh sách trang mở đầu và bố cục cửa sổ. Gán proxy cho bản mới rồi đăng nhập website trong cửa sổ mới.
- **Lỗi xác thực 407** thường liên quan đến thông tin Basic hoặc danh sách IP do nhà cung cấp cho phép. **Lỗi TLS** yêu cầu kiểm tra địa chỉ, cổng, chứng chỉ và loại dịch vụ. Nếu lệnh curl dùng proxy HTTP, chọn **Sửa profile → Proxy → HTTP**, lưu rồi đóng và mở lại phiên.
- **Sai IP hoặc trùng IP** khóa đường truyền profile đang được kiểm tra. Đối chiếu IP đã lưu với thông tin nhà cung cấp. Proxy xoay có thể đổi IP giữa các kết nối. Bản này được thiết kế cho gói proxy gán IP cố định.
- Khi proxy gặp lỗi đường truyền, app ngắt các kết nối của profile. Khôi phục proxy, chọn **Thử lại**, rồi tiếp tục lượt tải trong website nếu website hỗ trợ. Một số website yêu cầu chọn lại tệp.
- Khi dịch vụ đo IP lỗi, lượt tải trên kết nối còn hoạt động có thể tiếp tục. Các lệnh mở hoặc kết nối mới chờ xác minh. Nếu máy chủ đích đóng một đường hầm bình thường, app kiểm tra IP trước khi cấp đường hầm thay thế.
- Sau khi đăng xuất macOS hoặc khởi động lại máy, mở lại các profile cần dùng. Nếu chọn giữ mật khẩu chỉ trong bộ nhớ, nhập lại trong **Sửa profile**.

## Kiểm thử

~~~sh
sh scripts/test.sh
~~~

Bộ kiểm thử chạy với Command Line Tools, Python 3, OpenSSL và Google Chrome. Hai phiên Chrome headless dùng thư mục tạm và một proxy HTTP và một proxy HTTPS mô phỏng chạy trên loopback. Mỗi proxy dẫn đến một máy chủ HTTPS thử. Chứng chỉ thử chỉ được tin trong lần chạy kiểm thử. Các phép thử bao gồm đăng ký IP lần đầu, tách cookie, lưu cookie qua lần mở lại, lỗi xác thực, sai IP, trùng IP, ngắt lượt tải A, B tiếp tục tải khi dịch vụ đo IP lỗi, và kiểm tra đường truy cập trực tiếp bằng một máy chủ quan sát cục bộ.

### Nghiệm thu với hai proxy thật

Trên một máy chủ Internet có tên miền và chứng chỉ TLS hợp lệ, chạy máy chủ thử kèm theo. Cho phép hai proxy kết nối đến cổng đã chọn. IP trong nhật ký lấy từ kết nối TCP đến Python, nên cần cho proxy thử kết nối trực tiếp tới tiến trình này.

~~~sh
python3 tools/probe_server.py --cert /path/to/fullchain.pem --key /path/to/private-key.pem --port 8443
~~~

Chương trình in đường dẫn riêng cho lần chạy. Mở đường dẫn bằng cả hai profile. Nhập nhãn A hoặc B và chọn tệp thử. Máy chủ ghi thời gian, IP nguồn, mã lượt tải, vị trí và số byte của từng phần, rồi bỏ dữ liệu đã nhận.

| Thao tác | Kết quả cần ghi nhận |
|---|---|
| Mở trang và bắt đầu tải từ cả A và B | Nhật ký duyệt trang và gửi tệp ghi đúng hai IP đầu ra. |
| Cắt riêng proxy A giữa lượt tải | A dừng. Máy chủ không thấy yêu cầu từ IP mạng nhà. B hoàn tất. Khôi phục A, kiểm tra lại IP rồi tiếp tục. |
| Thoát app bằng ⌘Q khi B đang tải, mở app lại | Cùng cửa sổ và lượt tải vẫn còn. Nút Mở đưa đúng phiên lên trước. |
| Sửa proxy trong lúc phiên đang mở | Phiên cũ giữ cấu hình ban đầu. Phiên khởi chạy sau khi đóng dùng cấu hình mới. |
| Tải tệp có kích thước thường dùng trong hai profile | Ghi nhận thời gian tải và áp lực bộ nhớ trong Activity Monitor trên Mac 16 GB. |

Dừng máy chủ thử bằng Ctrl+C sau khi nghiệm thu. Dung lượng proxy cần dựa trên tổng GB video mỗi tháng, số lượt tải lại và lưu lượng duyệt web.

## Dữ liệu và phạm vi

Giao diện SwiftUI giao tiếp với tiến trình nền qua Unix socket chỉ tài khoản macOS hiện tại có quyền truy cập. Mỗi Chrome dùng một thư mục dữ liệu, một cổng proxy loopback và một pipe DevTools riêng. Tiến trình nền đo IP từ tab HTTPS trong chính phiên Chrome qua **api64.ipify.org**. Nó chuyển tiếp yêu cầu web đến proxy đã gán theo giao thức đã chọn. Với proxy HTTPS, app xác thực chứng chỉ TLS của máy chủ proxy.

Thông tin profile nằm ở **~/Library/Application Support/CenProxy/profiles.json**, dữ liệu Chrome nằm trong **Profiles** cùng thư mục. Chrome Sync bị tắt cho các phiên app quản lý. Bản đầu sử dụng phiên bản Chrome và phần cứng thật của Mac. Việc tách dữ liệu trình duyệt vẫn dùng quyền đọc tệp của tài khoản macOS hiện tại. Kết quả đo là IP mà dịch vụ đo quan sát được tại thời điểm kiểm tra. Kiểm thử bằng máy chủ riêng giúp xác nhận đường truyền tới một đích khác trong điều kiện thực tế.
