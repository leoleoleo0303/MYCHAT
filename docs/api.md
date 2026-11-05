# API 与实时事件速查

REST 默认开发基址是 `http://localhost:3000/api`；生产使用 `https://<CHAT_DOMAIN>/api`。除健康检查、注册、登录和刷新外，均要求 `Authorization: Bearer <accessToken>`。

## REST

| 方法 | 路径 | 用途 |
|---|---|---|
| GET | `/health` | 健康检查 |
| POST | `/auth/register` | 注册并登记设备公钥 |
| POST | `/auth/login` | 登录并登记/恢复设备 |
| POST | `/auth/refresh` | 轮换 refresh/access token |
| POST | `/auth/logout` | 撤销当前 session |
| GET | `/users/me` | 当前用户，含 `avatarVersion` |
| GET | `/users/search?q=` | 搜索用户 |
| GET | `/users/me/devices` | 自己的设备（含已撤销） |
| DELETE | `/users/me/devices/:deviceId` | 撤销其他设备 |
| GET | `/users/conversations/:id/devices` | 会话全部成员的活跃公钥 bundle |
| PUT | `/users/me/avatar` | multipart `avatar`，规范化为 512×512 WebP |
| DELETE | `/users/me/avatar` | 删除自己的头像 |
| GET | `/users/:userId/avatar` | 鉴权获取头像字节，支持 ETag |
| POST | `/friends/requests` | 发送好友申请 |
| GET | `/friends/requests/inbox` | 收到的待处理申请 |
| GET | `/friends/requests/outbox` | 发出的待处理申请 |
| PATCH | `/friends/requests/:id/accept` | 接受申请 |
| PATCH | `/friends/requests/:id/reject` | 拒绝申请 |
| POST | `/friends/invites` | 创建短期二维码邀请 |
| GET | `/friends/invites` | 列出自己的邀请，不返回 token |
| POST | `/friends/invites/redeem` | 在 body 中兑换邀请 token |
| DELETE | `/friends/invites/:id` | 撤销自己的邀请 |
| GET | `/friends` | 好友列表，含当前用户私有 `remark` |
| PUT | `/friends/:userId/remark` | 设置私有备注 |
| DELETE | `/friends/:userId/remark` | 清除私有备注 |
| DELETE | `/friends/:userId` | 删除好友 |
| POST | `/conversations/direct` | 创建或获取好友直聊 |
| GET | `/conversations` | 会话列表，含备注名和 `unreadCount` |
| POST | `/messages` | 保存密文消息、设备信封、收件人回执与推送 outbox |
| GET | `/messages?conversationId=&cursor=&limit=` | 密文消息倒序分页，含聚合 receipt |
| PATCH | `/messages/receipts` | 批量幂等更新 `DELIVERED`/`READ` |
| GET | `/messages/unread` | 总未读和分会话未读 |
| POST | `/files` | multipart 上传 `ciphertext` + `conversationId` |
| GET | `/files/:fileId` | 授权下载密文字节 |
| PUT | `/push/fcm-token` | 当前 user/device/session 注册 FCM token |
| DELETE | `/push/fcm-token` | 注销当前设备推送 token |
| POST | `/circles` | 创建圈子 `{name, description?, visibility: PUBLIC\|PRIVATE, joinMode: OPEN\|APPROVAL}` |
| GET | `/circles/search?q=` | 搜索公开圈子；`q` 为空返回最新 30 个 |
| GET | `/circles/mine` | 我加入的圈子 |
| GET / PATCH / DELETE | `/circles/:id` | 详情（私密圈子对非成员 404）/ 圈主或管理员修改 / 圈主解散 |
| POST | `/circles/:id/join` | `{message?}`，返回 `{status: JOINED\|PENDING, circle}` |
| POST | `/circles/:id/leave` | 退出（圈主不能退出） |
| GET / POST | `/circles/:id/members` | 成员列表 / 管理员直接添加自己的好友 `{userId}` |
| PATCH / DELETE | `/circles/:id/members/:userId` | 圈主设置 `{role: ADMIN\|MEMBER}` / 管理员移出 |
| GET | `/circles/:id/requests` | 待审核申请（管理员） |
| POST | `/circles/:id/requests/:requestId` | `{approve: boolean}` |
| GET / POST | `/circles/:id/posts` | 帖子倒序分页（`cursor`、`limit≤50`）/ 发帖 `{body≤4000}` |
| DELETE | `/circles/:id/posts/:postId` | 作者或管理员删除 |
| GET / POST | `/circles/:id/posts/:postId/comments` | 评论正序分页 / 评论 `{body≤1000}` |
| DELETE | `/circles/:id/posts/:postId/comments/:commentId` | 作者或管理员删除 |

圈子会话的 `type` 为 `GROUP`，`/conversations` 中 `otherUser` 为 null，`circle` 为 `{id, name, memberCount, role}`。圈子消息的信封必须覆盖所有成员的全部活跃设备（最多 2000 个信封，JSON 上限 1 MB）；成员只能拉取 `joinedAt` 之后的消息；发送方自己的圈子消息 `receipt` 额外带 `readCount/recipientCount`。

二维码创建请求默认 `{ "expiresInSeconds": 300, "singleUse": true }`，返回的 `qrPayload` 是 `mywechat://friend-invite?token=...`。token 只返回一次，数据库只保存 SHA-256。兑换代表邀请者与扫码者双方同意，因此直接建立好友关系。

回执请求：

```json
{
  "conversationId": "uuid-v4",
  "messageIds": ["uuid-v4"],
  "status": "DELIVERED"
}
```

回执按收件人用户聚合：任一设备确认即进入 `DELIVERED`；任一设备在前台当前聊天确认即进入 `READ`。状态只能单调前进，`READ` 同时蕴含 `DELIVERED`。FCM 接受推送不等于消息送达。

JSON DTO 禁止额外字段。消息 `protocolVersion` 必须为 `e2ee-v1`；设备平台和业务枚举使用大写。标准 Base64 字段必须保留规范 padding。

## Socket.IO

- Namespace：服务 origin 的 `/realtime`，不是 `/api/realtime`。
- Engine.IO 网络路径：`/socket.io`，生产由 Caddy 代理。
- Transport：WebSocket。
- 握手：`auth: { token: "Bearer <accessToken>" }`。
- access token 刷新后客户端使用新 token 自动重连。

客户端发送：

- `message:send`：与 REST `POST /messages` 相同。
- `message:receipts:update`：与 REST `PATCH /messages/receipts` 相同。
- `call:offer|answer|ice|end`：WebRTC 信令。

客户端接收：

- `message:new`：只含消息元数据，收到后通过 REST 同步完整密文和当前设备信封。
- `message:receipts`：发送者和确认者各设备收到的批量聚合回执。
- `conversation:unread`：`conversationId/unreadCount/totalUnreadCount`。
- `circle:changed`：`{circleId, conversationId|null}`，圈子资料、成员或申请变化，客户端重新拉取。
- `circle:posts`：`{circleId, postId}`，帖子或评论变化。
- `call:offer|answer|ice|end`：原信令加本次事件发送者 ID。
- `connect:error`、`connect_error`、`exception`：错误通知。

通话事件成功 ack 只表示服务端完成授权和路由，不表示对方已收到或接听。
