# Astra Lab 0.1 — thử nghiệm điều khiển nội bộ

Đây là nhánh phát triển riêng, không phải sản phẩm OpenAI hay Apple.
Không sửa hoặc thay thế ứng dụng Skydive đã cài. Mã nguồn lớp truyền tải
dựa trên cell-use / DeviceHub và fork Skydive iOS; giữ nguyên LICENSE,
NOTICE và các giấy phép phụ thuộc. Không đóng gói giao diện, biểu tượng,
WebRTC, màn hình đăng nhập hay mã phiên ChatGPT của Skydive.

## Build
1. Trong dự án Codemagic hiện có, chọn branch `astra-lab`.
2. Chọn workflow **Astra Lab - Unsigned iOS IPA**. Không cần SSH/VNC hoặc highest priority.
3. Build rồi tải `astra-lab-unsigned.ipa`. Đây là IPA chưa ký; ký riêng
   bằng phương pháp cá nhân đang sử dụng. Bundle ID mặc định: `vn.astralab.localprobe`.
   Kiểm tra công cụ ký không đổi bundle ID thành ID của Skydive.
4. Giữ Developer Mode, chuẩn bị Developer Disk Image nếu cần, bật đúng profile VPN
   loopback nội bộ 10.7.0.1/32, Wi-Fi và quyền Local Network.
5. Mở Astra Lab, nhấn Bắt đầu kết nối. Ghép đôi mới nếu chưa có, theo mã hiển thị
   trong app. Trong Cài đặt iPhone chọn Developer Mode, ghép đôi Astra Lab.
   Không gửi mã ghép đôi hoặc mật khẩu Apple cho ai.
6. Khi thiết bị reachable, nhấn Kết nối. Chờ có ảnh và cảm ứng sẵn sàng.
7. Nhấn Chạy thử trên Máy tính, mở máy tính thường ở số 0 trong vòng 12 giây.
   Không chạm thêm. Đợi khoảng 20 giây rồi quay lại ứng dụng.
8. Chỉ khi xác nhận một lần chạm và OCR kiểm tra đúng kết quả 7, app hiện ảnh trước/sau.
   Nếu không, coi đây là phép thử chưa đạt; không tự gửi lại lệnh.

## Phạm vi
- Không đăng nhập ChatGPT, không dùng API key, không gửi ảnh/âm thanh tới AI.
- Chỉ thử một lần bấm phím 7 khi OCR nhận được đầy đủ bàn phím số và màn hình 0.
- Không xử lý mật khẩu, ngân hàng, tin nhắn, thanh toán hoặc điều khiển tùy ý.
- Ảnh bằng chứng ở bộ nhớ trong phiên app; nút xóa hoặc thoát hẳn app xóa ảnh.
- Không có voice, agent từ xa, chạy nền 24/7, tự mở khóa hay tự khởi động.
- iOS có thể kết thúc phiên chạy nền. VPN nội bộ và ghép đôi cần thử trên máy thật.
- Đây là bản chưa được compile bằng Xcode hoặc xác minh trên iPhone ở thời điểm tạo nhánh.
- Các thư mục upstream vẫn có trong repo vì lịch sử fork; app target chỉ biên dịch
  Examples/AstraLab và lớp routing, thư viện cần thiết. Chưa audit toàn bộ Rust/Swift bên thứ ba.
