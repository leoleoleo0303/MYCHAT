# 本地开发与构建

## 前置工具

- Node.js `>=24.11.0`、npm `>=11`
- Flutter SDK（Dart SDK 随附）
- Docker Desktop（PostgreSQL、Redis、coturn）
- iOS 构建必须使用装有 Xcode 的 macOS；Linux 桌面必须在 Linux 主机构建；Windows 可开发服务端、Web、Android 和 Windows 桌面。
- Windows 桌面需 Visual Studio 2022 “使用 C++ 的桌面开发”，Android 需 Android SDK。

## 服务端与本地依赖

```powershell
Copy-Item .env.example .env
Copy-Item .\apps\server\.env.example .\apps\server\.env
docker compose up -d postgres redis coturn
npm install
npm run server:typecheck
npm run server:build
```

让 `DATABASE_URL`、`REDIS_URL` 与根 `.env` 的密码一致。首次本地开发可用 `DB_SYNCHRONIZE=true`；生产禁止。服务端开发进程需在自己的终端启动：

```powershell
npm run server:dev
```

健康检查是 `http://localhost:3000/api/health`。密文附件和头像分别写入 `FILE_STORAGE_PATH` 与 `AVATAR_STORAGE_PATH`。

## Flutter 平台与依赖

```powershell
powershell -ExecutionPolicy Bypass -File .\apps\client\tool\bootstrap_platforms.ps1
Set-Location .\apps\client
flutter pub get
flutter analyze
```

脚本不会覆盖业务源码，会补 Android 相机/录音/通知权限和 iOS 用途说明。完整平台要求见 `apps/client/tool/PLATFORM_NOTES.md`。

## 本地运行

Web：

```powershell
flutter run -d chrome --dart-define=API_BASE_URL=http://localhost:3000/api
```

Android 模拟器不能用宿主机 `localhost`：

```powershell
flutter run -d emulator --dart-define=API_BASE_URL=http://10.0.2.2:3000/api
```

Windows 桌面：

```powershell
flutter run -d windows --dart-define=API_BASE_URL=http://localhost:3000/api
```

Windows/Linux 构建细节和桌面端能力差异见 `apps/client/tool/PLATFORM_NOTES.md`。

真机使用开发机的局域网地址或测试 HTTPS 域名。终端用户不会看到该地址；它由开发者在构建时注入。Web 扫码、通话和 Push 只能在 localhost 或 HTTPS 安全上下文使用。

## 本地 Firebase（可选）

没有 Firebase 配置时，应用会自动关闭 Push，其他功能不受影响。需要测试推送时：

1. 按 [`firebase.md`](firebase.md) 配置 Firebase、APNs 和 ADC。
2. Web 先运行 `tool/configure_firebase_web.ps1`。
3. 为当前平台传入全部 `FIREBASE_*` dart-defines；Web 还要传 `WEB_PUSH_VAPID_KEY`。
4. 服务端设置 `FCM_ENABLED=true`、`FIREBASE_PROJECT_ID`、`PUBLIC_APP_URL`、32-byte `PUSH_TOKEN_ENCRYPTION_KEY_BASE64` 和可信 ADC 凭据。

Push 只有通用“收到一条新消息”文案和 ID 元数据，不含消息正文、文件名、密钥或密文。

## 自动化测试

```powershell
Set-Location .\apps\client
flutter test --no-pub test/app_config_test.dart test/message_payload_test.dart test/e2ee_file_test.dart

# 端到端：用客户端服务层对真实服务端跑注册、好友、加密文字/文件/位置、
# 引用回复、撤回、已读回执、实时事件和 token 轮换（会在目标服务器上创建测试账号）
flutter test --no-pub test/live_server_test.dart `
  --dart-define=LIVE_SERVER=true `
  --dart-define=API_BASE_URL=http://localhost:3000/api
```

## Windows 构建注意

- 没开 Windows"开发者模式"时，Flutter 无法创建插件符号链接（`Building with plugins requires symlink support`）。先运行 `flutter pub get`，失败后执行 `powershell -File tools\link-flutter-plugins.ps1` 用目录联接代替，再重新 `flutter pub get` 即可构建。
- `firebase_core` 的 Windows 插件静态链接 Firebase C++ SDK 14.1.0，它用较新的 MSVC STL 编译。Visual Studio 2022 17.13（MSVC 14.43）链接时报 `__std_find_first_of_trivial_pos_1` 未解析，需要升级到 17.14 或更新版本。
- 中文 Windows 上 `windows/CMakeLists.txt` 已加 `/utf-8`，否则插件源码触发 C4819 并被 `/WX` 当成错误。

## Android 构建注意

本机网络到 Maven Central / Google Maven 的 Java TLS 握手会偶发中断。工作区的 `GRADLE_USER_HOME`（`.cache\gradle\gradle.properties`，不入库）里配置了本机代理和下载重试；换网络后按需修改。

## 建议人工验证场景

- 两个账号完成普通好友申请和二维码邀请。
- 设置备注后好友、会话和聊天标题一致。
- 上传/删除头像，另一账号可鉴权读取新版本。
- 前台、后台、进程终止三种 Push；点击后进入正确会话。
- 收件端拉取后显示“已送达”，打开当前聊天后发送端显示“已读”。
- 双方各两台设备，确认 envelope 覆盖和用户级回执聚合。
- 文件 hash 不匹配、签名失败和缺失 envelope 均不能伪装为成功解密。
- STUN 直连和 TURN-only 网络下分别完成音频/视频通话。
- 通话中任一方挂断、拒接、45 秒未接、对方忙线、网络断开时，双方通话界面都自动关闭。
- 发送图片和视频，对方能预览和播放；Windows/Linux 端视频改为保存。
- 用真实 AI 服务商分别测试关闭、审核发送、自动发送、意图说明、AI 生图和素材库；双方都开自动发送时不会互相无限回复。
- 发送位置：首次弹出系统定位权限；对方收到位置卡片并能用高德地图打开；关闭系统定位时给出"去设置"。
- 引用回复显示引用内容；原消息被撤回后引用处显示"引用的消息已撤回"。
- 2 分钟内撤回：双方实时显示"撤回了一条消息"，未读数随之减少；超过 2 分钟提示不能撤回。
- 好友申请、接受、删除无需手动刷新即可在对方各设备上出现；服务端重启后客户端自动重连并补拉消息。
- 圈子：公开/私密、直接加入/审核加入、群聊加解密、帖子评论、移出成员后立即无法读取。

## 数据库升级

已有本地数据库升级到新版本：

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\local-postgres.ps1 migrate
```

它按顺序执行 `infrastructure/postgres/migrations/*.sql`，每个只执行一次（记录在 `schema_migrations` 表），每个脚本在单个事务中执行。执行前建议先用 `pg_dump` 备份。

## 上线前仍需完成

- API/登录/邀请/头像/附件/圈子/发帖限流、账号验证、封禁和内容举报（圈子帖子尤其需要）。
- 对象存储、备份恢复、监控告警和数据保留策略。
- 短期 TURN credentials 和单设备通话抢答。
- 用经审计的 Signal/MLS 替换 `e2ee-v1`，完成独立安全评估。
