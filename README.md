# MiKeepAlive

Dylib nạp vào Mi Fitness bằng TrollFools (iPhone 14 Pro Max, iOS 16.3.1, arm64 + arm64e).
Build bằng GitHub Actions. Không Substrate, không đụng đăng nhập/mạng/dữ liệu của app.

- Vòng 1 (dò, đạt 22/12/2026): Mi Fitness 3.56.1 (build 2), UIBackgroundModes có audio, bluetooth-central, location, remote-notification, fetch; quyền vị trí authorizedAlways.
- Vòng 2 (giữ sống bằng audio): chỉ phát vòng im lặng khi app ở nền (kể cả iOS mở app ngầm qua Bluetooth), về foreground thì dừng. Playback + mixWithOthers, không Now Playing, không remote command. Tự phát lại sau gián đoạn/mediaServicesWereReset/app đổi session, kiểm tra mỗi 60 giây. App đang ghi âm/thoại thì không giành session. Log Documents/mikeepalive.log (tối đa 200 KB, nhịp sống 5 phút), chạm 3 ngón để xem. Chưa thêm location.
