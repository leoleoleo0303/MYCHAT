# MYChat

跨平台加密即时通讯 MVP。Flutter 客户端覆盖 Android、iOS、Web、Windows 和 Linux；NestJS 服务端提供账号、好友、多设备、公钥目录、直聊、加密附件、消息回执、推送和 WebRTC 信令。

## 已实现

- 注册、登录、refresh token 轮换、按账户隔离的设备密钥
- 用户头像、私有好友备注、搜索和好友申请
- 服务端签发的短期单次二维码邀请，扫码后建立好友关系
- 一对一会话、离线密文消息、未读数、已发送/已送达/已读状态
- `e2ee-v1` 客户端加密文字消息和多设备密钥信封
- 客户端 AES-256-GCM 加密文件、SHA-256 校验、授权下载解密
- 一对一音频/视频通话，STUN/TURN 与 WebRTC DTLS-SRTP
- Android、iOS、Web 的 FCM/APNs/Web Push 接入和通知会话导航
- Caddy 单域名 HTTPS/WSS、PostgreSQL、Redis、coturn 生产容器配置
- 图片、视频消息加密传输和预览
- 位置消息：一次性获取当前位置（不后台定位），坐标在密文内，一键用高德地图打开或复制坐标
- 引用回复（引用内容在密文内）和 2 分钟内撤回（服务端同时删除密文与全部设备信封）
- 本机 AI 助手：OpenAI 兼容服务商（含 DeepSeek、通义千问、Kimi、智谱、Ollama），关闭/审核发送/自动发送三种模式、防循环和频率保护、一键暂停、意图猜测说明、AI 生图、素材库
- 圈子：公开/私密、直接加入/审核加入、最多 200 人的端到端加密群聊、帖子和评论
- Android/iOS/Web/Windows/Linux 中文 Material 3 自适应界面（桌面端无离线 Push，用粘贴邀请链接代替扫码）

终端用户不需要输入 IP、端口或服务器地址。发布构建将 `https://chat.example.com/api` 等域名编译进应用，DNS 负责把域名解析到服务器。

## 项目结构

```text
mywechat/
├─ apps/
│  ├─ client/                       # Flutter 跨平台客户端
│  └─ server/                       # NestJS REST + Socket.IO 服务
├─ infrastructure/
│  ├─ caddy/                        # HTTPS/WSS 和 Flutter Web
│  ├─ docker/                       # 服务端/Web 多阶段镜像
│  └─ postgres/init/001-schema.sql  # 新数据库初始 schema
├─ docs/
├─ compose.yaml                     # 本地 PostgreSQL、Redis、coturn
├─ compose.production.yaml          # 生产完整编排
└─ compose.firebase.yaml            # 可选 Firebase ADC 凭据挂载
```

## 本地开始

1. 阅读 [`docs/development.md`](docs/development.md) 并配置根目录及服务端 `.env`。
2. 使用 `docker compose up -d postgres redis coturn` 启动本地依赖。
3. 执行 `npm install`，再在自己的终端运行 `npm run server:dev`。
4. 安装 Flutter 后运行 `apps/client/tool/bootstrap_platforms.ps1`，再执行 `flutter pub get` 和 `flutter run`。

## 当前部署

线上地址 `https://deeprl.cn:18080/chat/`（挂在 deeprl.cn 已有的 HTTPS 站点下，复用证书，无需改 DNS）。部署代码和步骤见 [`deploy/README.md`](deploy/README.md)。客户端构建时使用：

```text
--dart-define=API_BASE_URL=https://deeprl.cn:18080/chat/api
```

## 文档

- [架构与数据流](docs/architecture.md)
- [`e2ee-v1` 协议与安全边界](docs/e2ee-v1.md)
- [REST 与 Socket.IO 速查](docs/api.md)
- [AI 助手、图片视频消息和圈子](docs/ai-and-circles.md)
- [Windows 本地开发和客户端构建](docs/development.md)
- [Firebase、FCM、APNs 和 Web Push](docs/firebase.md)
- [域名、HTTPS 和容器生产部署](docs/production.md)

> `e2ee-v1` 是未审计的静态设备密钥 MVP 协议，不是 Signal，缺少前向保密、入侵后恢复和密钥透明。上线前必须替换为经审计的 Signal/MLS 实现并完成安全评估。当前项目不包含群语音/视频通话、支付、小程序、账号找回或内容举报系统；圈子帖子和评论不是端到端加密。

## 许可证 / License

本项目采用 [PolyForm Noncommercial License 1.0.0](LICENSE)：允许个人学习、研究和其他非商业用途；任何商业用途都需要事先取得作者书面授权，详见 [许可说明](COMMERCIAL-LICENSE.md)。

Licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE). Noncommercial use is free; any commercial use requires a separate written license. See [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md).
