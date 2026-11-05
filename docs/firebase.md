# Firebase、FCM、APNs 和 Web Push

## 数据原则

推送只用于唤醒和导航。服务器发送固定文案“收到一条新消息”，data payload 仅包含：

```text
type, version, messageId, conversationId, senderUserId, kind
```

不得加入消息正文、文件名、`encryptedPayload`、签名、设备信封或任何密钥。FCM/APNs 接受请求不代表消息已送达；只有客户端获取消息后提交的业务回执才是 `DELIVERED`。

## 创建 Firebase 应用

在同一 Firebase 项目中分别创建 Android、iOS 和 Web App：

- Android package name 和生成平台工程的 `applicationId` 一致。
- iOS bundle ID 与 Xcode Runner target 一致。
- Web App 获取 API key、app ID、sender ID、project ID、auth domain 和 storage bucket。
- Cloud Messaging 中创建 Web Push VAPID key。
- 为 iOS 在 Firebase 控制台上传 APNs authentication key；私钥只保存在 Firebase/安全凭据系统中。

客户端使用 dart-defines 构造 `FirebaseOptions`，不需要把 service-account 放进应用。不同平台通常有不同的 `FIREBASE_APP_ID`，应分别构建。

## Android

运行 `bootstrap_platforms.ps1` 后确认：

- `minSdk = 23`
- INTERNET、CAMERA、RECORD_AUDIO、POST_NOTIFICATIONS 权限
- Android 13+ 首次登录会出现系统通知权限请求
- 真机有 Google Play Services，且后台限制未阻止测试

构建时传 Android App 的公共 Firebase 参数。服务端凭据不进入 APK/AAB。

## iOS/APNs

必须在 macOS/Xcode 的 Runner target 中启用：

- Push Notifications
- Background Modes → Remote notifications
- 正确开发团队、bundle ID 和 provisioning profile

在 Firebase 上传匹配团队的 APNs key。模拟器不能覆盖全部 APNs 行为，必须真机验证前台、后台和 terminated 三种状态。

## Web Push

先生成 Flutter Web 平台，再执行：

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

脚本生成 `web/firebase-messaging-sw.js`，使用固定 Firebase Web SDK 13.1.0。Caddy 提供 HTTPS 和允许 Firebase 所需连接的 CSP。浏览器仍会要求用户授权通知。

## 服务端 ADC

服务端通过 `google-auth-library` 和 FCM HTTP v1 使用 Application Default Credentials。不要提交 service-account JSON。生产设置：

```env
FCM_ENABLED=true
FIREBASE_PROJECT_ID=your-project-id
PUBLIC_APP_URL=https://chat.example.com
PUSH_TOKEN_ENCRYPTION_KEY_BASE64=<canonical-base64-of-32-random-bytes>
```

将 service-account 文件放在仓库外，然后使用可选 Compose override：

```powershell
docker compose `
  --env-file .env.production `
  -f compose.production.yaml `
  -f compose.firebase.yaml `
  up -d --build
```

`FIREBASE_CREDENTIALS_FILE` 指向宿主机绝对路径。容器只读挂载为 `/run/secrets/firebase-service-account.json`。生产更推荐云工作负载身份，避免长期 JSON key。

FCM token 在数据库中使用独立 AES-256-GCM key 加密，并绑定 user/device/session。退出、session 失效和设备撤销后不会再选择该 token。日志不得记录 token 或凭据。

## 排查

- 客户端显示“未配置 Firebase”：检查全部 `FIREBASE_*` 参数，Web 还要 VAPID key。
- 服务端 PUT token 返回 503：检查 `FCM_ENABLED`、项目 ID、token 加密 key 和 ADC。
- Web 无通知：确认 HTTPS、通知权限、`firebase-messaging-sw.js` 可直接访问及 service worker scope。
- iOS 无后台通知：检查 APNs key、capabilities、provisioning profile 和真机日志。
- 点击 Web 通知未打开应用：检查 `PUBLIC_APP_URL` 是公开 HTTPS 地址。
