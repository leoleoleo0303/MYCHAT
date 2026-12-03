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
| POST | `/auth/verify-password` | `{password}`，核对当前用户密码：正确 204，错误 403（不用 401，避免客户端当作会话过期）。客户端开启本地加密备份前调用 |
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
| POST | `/messages/:id/recall` | 发送者 2 分钟内撤回：删除密文、签名和全部设备信封，返回 `{id, conversationId, recalledAt}`；超时 409，非发送者 403，重复撤回幂等 |
| PUT | `/messages/:id` | 发送者 24 小时内编辑 `TEXT` 消息：请求体与 `POST /messages` 相同（`clientMessageId` 必须沿用原值），信封必须覆盖所有成员的全部活跃设备；返回更新后的消息（含 `editedAt`）。非发送者 403，超时或已撤回/删除 409，非文字 400 |
| DELETE | `/messages/:id?scope=me\|all` | `me`：只对自己隐藏（同账号所有设备）；`all`：发送者对所有人删除，不限时间、不留提示，删除密文和信封。返回 `{id, conversationId, scope}`，重复删除幂等 |
| POST | `/messages/clear` | `{conversationId}`：清空自己的聊天记录（此刻之前的消息对自己不可见，对方不受影响），返回 `{conversationId, clearedAt}` |
| GET | `/messages/unread` | 总未读和分会话未读 |
| POST | `/files` | multipart 上传 `ciphertext` + `conversationId` |
| GET | `/files/:fileId` | 授权下载密文字节 |
| PUT | `/push/fcm-token` | 当前 user/device/session 注册 FCM token |
| DELETE | `/push/fcm-token` | 注销当前设备推送 token |
| POST | `/circles` | 创建圈子 `{name, description?, visibility: PUBLIC\|PRIVATE}` |
| GET | `/circles/search?q=` | 搜索公开圈子；`q` 为空返回最新 30 个 |
| GET | `/circles/mine` | 我加入的圈子 |
| GET / PATCH / DELETE | `/circles/:id` | 详情（私密圈子对非成员 404）/ 圈主或管理员修改 / 圈主解散 |
| POST | `/circles/:id/join` | 直接加入公开圈子，返回 `{status: JOINED, circle}` |
| POST | `/circles/:id/leave` | 退出（圈主不能退出） |
| GET / POST | `/circles/:id/members` | 成员列表 / 管理员直接添加自己的好友 `{userId}` |
| PATCH / DELETE | `/circles/:id/members/:userId` | 圈主设置 `{role: ADMIN\|MEMBER}` / 管理员移出 |
| PATCH | `/circles/:id/members/:userId/access-level` | 设置阅读等级 `{level: 0..3}` |
| GET / POST | `/circles/:id/posts` | 按 `level` 取消息倒序分页（`cursor`、`limit≤50`）/ 发布 `{body, level: 0}` |
| GET | `/circles/:id/post-devices?level=1` | 查询符合该等级的已注册且未撤销设备公钥 |
| POST | `/circles/:id/encrypted-posts` | 发布加密消息 `{id, level, encryptedPayload, signature, envelopes}` |
| DELETE | `/circles/:id/posts/:postId` | 作者或管理员删除 |
| GET / POST | `/circles/:id/posts/:postId/comments` | 明文消息评论正序分页 / 发布评论 `{body≤1000}` |
| DELETE | `/circles/:id/posts/:postId/comments/:commentId` | 作者或管理员删除 |
| GET | `/short-videos?mode=&q=&keywords=&offset=&snapshot=` | 短视频信息流，每页 12 条。`mode`：`recommended`（默认）/`following`/`saved`。`q` 匹配标题、标签、发布者，`keywords` 为客户端用 AI 解析出的附加词。返回 `{items, nextOffset, snapshot}`，翻页时回传 `snapshot` 保持顺序稳定 |
| POST | `/short-videos` | multipart：`id`（客户端生成的 UUID v4，重复提交幂等）、`caption≤200`、`tags`（逗号或空格分隔，最多 8 个、每个 ≤24 字）、`video`（MP4/MOV，≤1 GiB，≤3 分钟）。服务端解析 `moov/mvhd` 校验时长并确认有视频轨 |
| GET | `/short-videos/:id/playback` | 返回 15 分钟有效、只能播放这一条视频的 `{token}` |
| GET | `/short-videos/:id/media?token=` | 无需 Bearer，凭播放 token 读取视频，支持 `Range` 断点（206）。供播放器直接使用 |
| PUT | `/short-videos/:id/like`、`/short-videos/:id/save` | `{enabled: boolean}`，幂等 |
| PUT | `/short-videos/authors/:userId/follow` | `{enabled: boolean}` 关注或取关发布者，不能关注自己 |
| PUT | `/short-videos/:id/watch` | `{milestone: 1\|2}`：1 表示有效观看，2 表示看完或接近看完。用于推荐 |
| GET / POST | `/short-videos/:id/comments` | 评论正序分页（每页 30）/ 发布评论 `{body≤500}` |

短视频推荐只使用短视频数据：最近 30 天的观看里程碑按标签累计兴趣权重，排序依次为搜索命中数、未看过、兴趣权重、发布时间。私聊、圈子和 AI 设置不参与推荐。上传的视频存放在 `FILE_STORAGE_PATH/short-videos/`；生产环境 nginx 为 `/api/short-videos` 单独放开 1025 MB 请求体并关闭请求缓冲。

公开圈子的 `level: 0` 消息对登录用户可见。私密圈子的明文消息与原有帖子仅成员可见。旧客户端提交 `{body}` 时仍按圈内消息保存。

圈主默认拥有三级阅读权限。管理员可调整普通成员在自己权限范围内的等级。高级别成员可阅读低级别消息。发布加密消息时，客户端为每台符合等级要求的设备封装内容密钥。读取时同时核验当前成员等级和发送时保存的设备信封。升级权限或注册新设备后，从后续消息开始接收。加密消息使用独立的签名上下文 `circle-post:<id>:<level>`。

圈子里的群聊会话类型为 `GROUP`，`/conversations` 返回 `otherUser: null` 和 `circle: {id, name, memberCount, role}`。群聊消息为发送时所有成员的活跃设备封装密钥，最多 2000 个信封，JSON 上限 1 MB。成员可拉取 `joinedAt` 之后的群聊消息，发送方回执另含 `readCount/recipientCount`。

群聊和私聊发送成功后，服务器会在 PostgreSQL 中保存密文、设备信封和回执。接收设备重新联网后，客户端在打开会话或实时连接恢复时分页补拉并在本机解密。Socket.IO 通知在线设备有更新，配置 FCM 时推送队列可提醒接收方。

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

## 加密载荷类型（客户端约定，服务端不可见）

都在 `e2ee-v1` 密文内，服务端只看到 `kind`：

| `kind` | 明文 `type` | 字段 |
|---|---|---|
| `TEXT` | `text` | `text`、`sentAt`，可选 `ai: true`、`reply: {id, sender, preview}`（引用回复） |
| `TEXT` | `location` | `lat`、`lng`（WGS-84）、可选 `accuracy`（米）、`label`（≤80 字）、`sentAt` |
| `TEXT` | `cipher` | `scheme`（`b64`/`hex`/`rot13`/`morse`/`rev`/`lock`）、`data`（编码后的文字，≤64 KiB）、可选 `hint`（口令提示）、`sentAt` |
| `FILE` | `file` | 见 `e2ee-v1.md` |

位置和密文消息使用 `TEXT` 类型，服务端无法区分文字、位置和密文。旧版客户端会把不认识的 `type` 显示为"无法解密"。

密文消息的编码在端到端加密之内进行，双方默认只看到 `data` 的乱码，需在本机解码：`lock` 为 `MWC1:` + Base64(salt 16B ‖ nonce 12B ‖ AES-256-GCM 密文 ‖ tag)，密钥由 PBKDF2-HMAC-SHA256（60000 次）从口令派生；`rot13` 同时把 CJK 统一汉字区旋转半圈；`morse` 不区分大小写，非 ASCII 字符写成括号内的十六进制码点。

JSON DTO 禁止额外字段。消息 `protocolVersion` 必须为 `e2ee-v1`；设备平台和业务枚举使用大写。标准 Base64 字段必须保留规范 padding。

## 本地加密存储与备份（仅客户端）

服务端不参与，也看不到其中任何内容。

**本地保险库**：`<应用支持目录>/vault/<用户名>/`，每个文件用账户本地密钥（32 字节，存在系统安全存储）以 XChaCha20-Poly1305 加密，关联数据为 `mychat-vault-v1|<相对路径>`。

| 路径 | 格式 | 内容 |
|---|---|---|
| `messages/<会话ID>/<yyyy-MM>.jsonl` | JSON Lines | 每行一条：`id`、`clientMessageId`、`conversationId`、`senderUserId`、`senderDeviceId`、`kind`、`createdAt`、可选 `editedAt`/`recalledAt`，以及 `content`（上表的解密后明文） |
| `files/<fileId>.<扩展名>` | 原始格式 | 本机看过或发出的附件（图片、视频、文档），默认最多 256 MiB |
| `conversations.json` | JSON | 会话标题索引 |

撤回、删除、清空和编辑会同步到保险库；"立即备份"会把所有会话的历史拉下来存一份。

**备份文件** `MYChat-<用户名>.mychat`：

- 位置：Android 在 `Download/MYChat/`（经 MediaStore 写入，卸载应用后仍在）；Windows/Linux/macOS 在 `文档/MYChat/`；iOS 在应用的"文稿"目录（"文件"App 可见）。网页版只能手动导出和导入。
- 有变化后约 2 分钟、或应用切到后台时自动写入。完整备份（含附件）为 `MYChat-<用户名>-full-<时间>.mychat`，需手动导出。
- 格式：`MYCHATBK` + u32 头部长度 + 明文 JSON 头部（账户、Argon2id 参数、盐、包裹后的本地密钥），之后每个条目为 u16 路径长度 + 路径 + u32 长度 + XChaCha20-Poly1305 密文（关联数据绑定备份 ID 和路径），以 u16 0 结束。最后一个条目 `manifest.json` 列出其余条目的路径、长度和 SHA-256，读取时全部校验通过才写入本机。
- 本地密钥用登录密码经 Argon2id（19 MiB，2 轮）派生的密钥包裹；包裹的关联数据绑定用户名、用户 ID 和 KDF 参数，改动头部即无法解锁。

| 备份内路径 | 格式 | 内容 |
|---|---|---|
| `keys/device.json` | JSON | 设备 X25519/Ed25519 密钥对。恢复后以同一设备登录，服务端保存的历史消息可重新解密 |
| `settings/ai.json` | JSON | AI 助手设置（含用户自己的 API Key） |
| `settings/ai-conversations.json` | JSON | 各会话的 AI 设置 |
| `settings/other.json` | JSON | 其他本机设置（原样保存） |
| `ai/chat.jsonl` | JSON Lines | 与 AI 的对话记录 |
| `ai/intents.json` | JSON | 意图说明 |
| `ai/media-index.json`、`ai/media/<id>.<扩展名>` | JSON、原始格式 | AI 素材库 |
| `messages/…`、`conversations.json`、`files/…` | 同保险库 | `files/` 只在完整备份中 |

重装后登录时，如果本机没有该账户的设备密钥，登录页会提示选择备份文件；用登录密码解锁后先写回设备密钥、设置和历史，再以原设备登录。登录后也可在"我 → 本地加密备份 → 从备份恢复"导入；若备份里的设备密钥与本机不同，会切换回备份中的设备并撤销本机新建的设备。

## Socket.IO

- Namespace：服务 origin 的 `/realtime`，不是 `/api/realtime`。
- Engine.IO 网络路径：`/socket.io`，生产由 Caddy 代理。API 挂在路径前缀下时（如 `https://deeprl.cn:18080/chat/api`），客户端自动改用 `/chat/socket.io`，也可用 `--dart-define=REALTIME_PATH` 覆盖。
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
- `message:recalled`：`{id, conversationId, recalledAt}`，会话全部成员收到；已撤回消息不计未读，列表中 `recalledAt` 非空、`encryptedPayload` 为空。
- `message:edited`：`{id, conversationId, editedAt}`，会话全部成员收到，客户端重新拉取该消息并解密。
- `message:removed`：`{id, conversationId, scope}`，`scope=all` 时全部成员收到，`scope=me` 时只有删除者的各设备收到。
- `conversation:cleared`：`{conversationId, clearedAt}`，只有清空者的各设备收到。
- `conversation:unread`：`conversationId/unreadCount/totalUnreadCount`。
- `circle:changed`：`{circleId, conversationId|null}`，圈子资料、成员或申请变化，客户端重新拉取。
- `circle:posts`：`{circleId, postId}`，帖子或评论变化。
- `call:offer|answer|ice|end`：原信令加本次事件发送者 ID。
- `connect:error`、`connect_error`、`exception`：错误通知。

通话事件成功 ack 只表示服务端完成授权和路由，不表示对方已收到或接听。
