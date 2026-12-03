# Flutter 平台初始化

安装 Flutter SDK 后，从仓库根目录运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\apps\client\tool\bootstrap_platforms.ps1
```

脚本在临时目录执行 `flutter create --platforms=android,ios,web,windows,linux`，只复制缺失的 `android/`、`ios/`、`web/`、`windows/`、`linux/` 和 `.metadata`；已有平台目录、`pubspec.yaml` 和 `lib/` 不会被覆盖。

自动检查：

- Android：INTERNET、CAMERA、RECORD_AUDIO、POST_NOTIFICATIONS，`minSdk = 23`。
- iOS：最低 iOS 15（Firebase 要求）、相机/麦克风用途、`remote-notification` background mode。
- Web：生成官方模板；摄像头、麦克风、service worker 和 Push 必须使用 localhost 或 HTTPS。
- Windows / Linux：生成官方桌面模板。

## 平台能力差异

| 能力 | Android | iOS | Web | Windows | Linux |
| --- | --- | --- | --- | --- | --- |
| 文字、文件、加密、回执 | ✓ | ✓ | ✓ | ✓ | ✓ |
| 音频/视频通话 | ✓ | ✓ | ✓ | ✓ | ✓ |
| 扫码加好友 | ✓ | ✓ | ✓ | 粘贴邀请链接 | 粘贴邀请链接 |
| 离线 Push | FCM | APNs | Web Push | 无 | 无 |
| 发送位置 | ✓ | ✓ | ✓（需 HTTPS） | ✓（需在系统"隐私→位置"中开启） | ✓（需 GeoClue2） |

定位只在用户点"位置"时获取一次。Android 申请 `ACCESS_FINE/COARSE_LOCATION`，iOS 使用 `NSLocationWhenInUseUsageDescription`，Web 需要页面响应头 `Permissions-Policy: geolocation=(self)`（Caddyfile 和 `deploy/templates/mywechat-chat.conf` 已配置）。

`firebase_messaging` 和 `mobile_scanner` 没有 Windows/Linux 实现，客户端在桌面端自动关闭 Push，并把扫码按钮换成“粘贴邀请链接”。对方在“我的 → 显示我的好友二维码”弹窗里点“复制邀请链接”发给桌面端即可。桌面端在线时仍通过 WebSocket 实时收消息和来电。

## Windows 构建

需要 Visual Studio 2022 的“使用 C++ 的桌面开发”工作负载，并开启 Windows“开发者模式”（设置 → 系统 → 开发者选项；Flutter 在 Windows 上构建带插件的 Windows/Android 应用都需要符号链接权限，开启后立即生效，不用重启）。`firebase_core` 的 Windows 插件会下载约 960 MB 的 Firebase C++ SDK 14.1.0；为避免每个构建目录各下载一份，可以先放到 `.cache\firebase\firebase_cpp_sdk_windows`，`tools\use-local-toolchain.ps1` 会自动设置 `FIREBASE_CPP_SDK_DIR`：

```powershell
New-Item -ItemType Directory -Force .cache\firebase
curl.exe -L -o .cache\firebase\firebase_cpp_sdk_windows_14.1.0.zip https://dl.google.com/firebase/sdk/cpp/firebase_cpp_sdk_windows_14.1.0.zip
tar.exe -xf .cache\firebase\firebase_cpp_sdk_windows_14.1.0.zip -C .cache\firebase
. .\tools\use-local-toolchain.ps1
Set-Location apps\client
flutter build windows --release --dart-define=API_BASE_URL=https://chat.example.com/api
```

产物在 `apps\client\build\windows\x64\runner\Release\`，分发时需要整个目录。

## Linux 构建

只能在 Linux 主机上构建（Flutter 不支持在 Windows 交叉编译 Linux 桌面）。Ubuntu/Debian 依赖：

```bash
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libstdc++-12-dev libsecret-1-dev libjsoncpp-dev
flutter build linux --release --dart-define=API_BASE_URL=https://chat.example.com/api
```

运行时需要 `libsecret`（密钥保存，桌面需有 gnome-keyring 或 KWallet）和 `zenity`（文件选择对话框）。产物在 `build/linux/x64/release/bundle/`。

iOS 的 Push Notifications 和 Background Modes capability 与签名团队绑定，脚本不能安全代替 Xcode 配置。请在 macOS/Xcode 的 Runner target 中启用：

- Push Notifications
- Background Modes → Remote notifications

## Firebase Web service worker

先运行平台初始化，再用 Firebase 控制台的 Web App 公共值执行：

```powershell
powershell -ExecutionPolicy Bypass -File .\apps\client\tool\configure_firebase_web.ps1 `
  -ApiKey '<public-api-key>' `
  -AppId '<web-app-id>' `
  -MessagingSenderId '<sender-id>' `
  -ProjectId '<project-id>' `
  -AuthDomain '<project>.firebaseapp.com' `
  -StorageBucket '<project>.firebasestorage.app' `
  -WebPushVapidKey '<public-vapid-key>'
```

该脚本生成 `web/firebase-messaging-sw.js`，固定加载 Firebase Web SDK 13.1.0。输入均是 Firebase 客户端公共标识；绝不能向脚本提供 service-account JSON、私钥或 APNs key。

## 构建参数

```text
--dart-define=API_BASE_URL=https://chat.example.com/api
--dart-define=REALTIME_URL=https://chat.example.com/realtime
--dart-define=STUN_URL=stun:stun.example.com:3478
--dart-define=TURN_URL=turn:turn.example.com:3478
--dart-define=TURN_USERNAME=<limited-username>
--dart-define=TURN_PASSWORD=<limited-password>
--dart-define=FIREBASE_API_KEY=<public-api-key>
--dart-define=FIREBASE_APP_ID=<platform-app-id>
--dart-define=FIREBASE_MESSAGING_SENDER_ID=<sender-id>
--dart-define=FIREBASE_PROJECT_ID=<project-id>
--dart-define=FIREBASE_AUTH_DOMAIN=<project>.firebaseapp.com
--dart-define=FIREBASE_STORAGE_BUCKET=<bucket>
--dart-define=WEB_PUSH_VAPID_KEY=<public-vapid-key>
```

Firebase 配置不完整或初始化失败时，客户端自动关闭推送但保留登录、聊天、文件和通话。当前 TURN 用户名/密码会存在发布产物中，只应使用权限受限、可轮换的凭据；更完整的生产方案应由后端签发短期 TURN REST credentials。

文件加密当前是内存实现，默认明文上限为 `25 MiB - 28 bytes`。头像输入默认不超过 2 MiB，服务端会规范化为 WebP。
