# 系统架构

## 目标与边界

本仓库实现一对一即时通讯 MVP：Android、iOS、Web 登录，头像和好友备注，普通/二维码加好友，端到端加密文字和文件，送达/已读回执，跨平台推送，以及一对一音频/视频通话。暂不包含群聊、账号找回、朋友圈、支付、小程序和内容举报系统。

## 组件

```mermaid
flowchart LR
  C[Flutter Android / iOS / Web] -->|HTTPS JSON + 密文附件| W[Caddy 443]
  C <-->|WSS Socket.IO| W
  W --> API[NestJS API + Realtime]
  C <-->|WebRTC DTLS-SRTP| P[另一客户端]
  API --> PG[(PostgreSQL)]
  API --> FS[(密文附件与规范化头像)]
  API --> R[(Redis Socket 广播)]
  API --> F[FCM HTTP v1]
  F --> N[FCM / APNs / Web Push]
  C -.STUN/TURN.-> T[coturn]
```

- Flutter：保存设备私钥，执行 `e2ee-v1`，管理 REST/Socket、头像、二维码、回执、推送导航和 WebRTC。
- Caddy：自动 HTTPS、HSTS、安全响应头、Flutter Web 静态站点，以及 `/api` 和 `/socket.io` 反向代理。
- NestJS：认证授权、好友/邀请、会话、设备公钥、密文/信封、回执、未读、头像、附件、推送 outbox 和通话信令。
- PostgreSQL：所有持久业务数据；生产初始 schema 位于 `infrastructure/postgres/init/001-schema.sql`。
- Redis：Socket.IO 多实例 user room 广播；不可用时可降级为单实例。
- FCM HTTP v1：Android/Web 推送，并由 Firebase 将 iOS 消息交给 APNs。推送只有通用通知和消息 ID 元数据。
- coturn：复杂 NAT 下中继仍由 DTLS-SRTP 保护的 WebRTC 数据包。

## 自动连接

发布构建把 API、Socket、STUN/TURN 和 Firebase 公共配置编译进客户端。用户不输入 IP：

```text
chat.example.com -> Caddy -> Flutter Web / NestJS
turn.example.com -> coturn
```

客户端恢复 session 后自动连接 Socket，access token 轮换后自动重连；离线期间的密文由数据库保存，重新上线后通过 REST 同步。

## 消息、回执和推送

发送消息的同一数据库事务会创建：

1. `Message` 密文元数据；
2. 每台活跃设备的 `MessageEnvelope`；
3. 收件人用户级 `MessageReceipt`；
4. FCM 开启时的 `PushOutbox`。

事务提交后才广播 `message:new` 和未读数。客户端实际拉到消息后确认 `DELIVERED`；应用处于前台且聊天路由当前可见时确认 `READ`。回执不进入加密正文，也不修改签名。推送 worker 用 `FOR UPDATE SKIP LOCKED` 抢占任务，失败指数退避；FCM 接受不更新业务回执。

FCM token 绑定 user/device/session，并以服务端独立 AES-256-GCM key 加密保存。logout、session 过期或 device revoke 后不会再选择该注册。服务账号通过 Application Default Credentials 挂载，不进入仓库或镜像。

## 头像、备注和二维码

- 头像上传经 Sharp 解码、像素限制、旋转和 512×512 WebP 规范化；storage key 不对外暴露，读取要求登录。
- 好友备注单独按 owner 存储，只返回给设置备注的用户。
- 二维码 token 是 32 个随机字节的 base64url 表示，默认 5 分钟且单次使用；数据库只保存 hash，兑换时行锁保证并发安全。

## E2EE 与文件

发送者读取双方未撤销设备公钥，为随机内容密钥生成每设备信封并签名。服务端只保存密文。文件先在客户端用独立 AES-256-GCM key 加密，服务端只接收密文字节；文件名和 file key 位于端到端加密消息内。

## 音视频

Socket.IO 只转发授权后的 SDP/ICE。媒体优先点对点，不经过 NestJS；失败时 coturn 中继加密数据包。当前信令向目标用户所有在线设备广播，尚未实现单设备抢答状态机。

## 生产边界

生产 Compose 支持新数据库首次初始化，不是通用升级迁移系统。已有数据库升级前必须编写、审核并备份迁移。正式上线还需要对象存储、多地区备份、限流/封禁/举报、推送与通话真机矩阵、短期 TURN 凭据、密钥透明，以及经审计的 Signal Double Ratchet 或 MLS。
