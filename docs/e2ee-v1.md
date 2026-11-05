# `e2ee-v1` 协议说明

> 此协议用于 MVP 互操作演示，不是 Signal Protocol。它使用静态设备密钥，因此没有前向保密和入侵后恢复能力。未经过独立密码学审计，不应直接宣称达到生产级安全通讯标准。

## 设备密钥

每个账户在每台客户端设备生成：

- X25519：32-byte 私钥与 32-byte 公钥，用于设备间共享秘密。
- Ed25519：32-byte 私钥与 32-byte 公钥，用于发送设备签名。

公钥以 RFC 4648 标准、带规范 padding 的 Base64 上传。私钥按用户名隔离保存在 `flutter_secure_storage`，永不进入 HTTP、Socket.IO 或日志。

## 消息加密

1. 生成随机 32-byte 内容密钥 `K_message`。
2. 将 TEXT 或 FILE JSON 以 UTF-8 编码。
3. 使用 AES-256-GCM 和随机 12-byte nonce 加密。
4. 序列化为 `nonce(12) || ciphertext || tag(16)`，再编码为标准 Base64，作为 `encryptedPayload`。
5. 对会话双方每台未撤销设备执行密钥封装。

### 每设备密钥封装

```text
shared = X25519(senderEncryptionPrivate, recipientEncryptionPublic)
wrapKey = HKDF-SHA256(
  ikm = shared,
  salt = UTF8("mywechat-e2ee-v1-wrap"),
  info = UTF8(conversationId + "|" + senderDeviceId + "|" + recipientDeviceId),
  length = 32
)
wrappedKey = Base64(AES-256-GCM(wrapKey, randomNonce12, K_message))
```

`wrappedKey` 使用相同的 `nonce || ciphertext || tag` 拼接方式。发送请求中的 envelope 集合必须精确覆盖会话双方所有活跃设备，包括发送者当前设备和其他设备。

### 签名

发送设备对以下 UTF-8 字符串执行 Ed25519 签名：

```text
e2ee-v1\n
<clientMessageId>\n
<conversationId>\n
<senderDeviceId>\n
<TEXT|FILE>\n
<encryptedPayload>
```

64-byte 签名以标准 Base64 发送。接收端必须先使用消息携带的 sender device signing public key 验签，再解包内容密钥并解密。任何签名、Base64、GCM tag、schema 或设备信封错误都统一显示“无法在此设备解密”。

## 明文 schema

TEXT：

```json
{"v":1,"type":"text","text":"你好","sentAt":"2026-10-01T00:00:00.000Z"}
```

`text` 的 UTF-8 编码不得超过 16 KiB。

FILE（整个对象位于 `encryptedPayload` 内）：

```json
{
  "v": 1,
  "type": "file",
  "fileId": "uuid-v4",
  "name": "example.pdf",
  "mimeType": "application/octet-stream",
  "plainSize": 123,
  "cipherSize": 151,
  "cipherSha256": "lowercase-hex",
  "fileKey": "base64-32-byte-key",
  "sentAt": "2026-10-01T00:00:00.000Z"
}
```

文件本体由 `fileKey` 采用 AES-256-GCM 独立加密并以 `nonce || ciphertext || tag` 上传。默认明文上限为 `25 MiB - 28 bytes`；当前实现会将文件完整载入内存。

`mimeType` 取值：`application/octet-stream`（普通文件）、`image/jpeg|png|gif|webp`（内嵌图片预览）、`video/mp4|webm|quicktime`（视频播放）。其他值视为无法解密。

TEXT 和 FILE 都可带可选字段 `"ai": true`，表示由发送方的 AI 助手撰写。该字段在签名的密文内，服务器无法增删；只有字面值 `true` 才算 AI 消息。接收方的 AI 助手不会自动回复带此标记的消息。

圈子（GROUP 会话）沿用同一方案：每条消息的内容密钥分别包装给所有成员的所有活跃设备。新成员没有加入前消息的信封，服务器也不返回这些消息；被移出的成员此后不再收到信封。

## 已知安全边界

- 服务器可看到账号、好友关系、私有备注所属关系、设备数量、会话成员、消息时间/类型/大小、送达/已读时间、未读数量、附件大小、头像、IP、推送 token 的加密记录和通话信令元数据。推送服务可看到通用通知与消息/会话 ID，但看不到正文或文件密钥。
- 好友邀请二维码只是短期授权 token，不是 E2EE 身份安全码；它不能验证对方设备公钥。
- 公钥目录由服务器提供，当前没有安全码、设备 QR 核验、密钥透明或外部身份认证；恶意服务器存在首次密钥替换风险。
- 静态 X25519 不提供前向保密；设备私钥泄露可能影响该设备可访问的历史消息。
- 新设备没有旧消息 envelope，不能解密加入前历史。
- Web 私钥安全取决于 HTTPS、浏览器存储和站点无 XSS；必须部署严格 CSP，并禁止第三方脚本读取应用上下文。
- TURN 能看到连接元数据和流量大小，但中继的是 DTLS-SRTP 数据包。当前未实现群组 SFU 或额外 Insertable Streams 媒体层。
- TLS 仍是强制要求：E2EE 不保护认证 token、好友操作、公钥查询和服务端元数据接口。
- 用户启用 AI 助手后，相关会话的解密内容会从该用户设备发送给其选择的 AI 服务商。这超出了 E2EE 保护范围，由用户自行决定。
- 圈子帖子和评论是明文存储的社区内容，不受 E2EE 保护。
- 圈子成员和角色、加入时间、帖子数量对服务器可见。

上线前应替换为经审计的 Signal Double Ratchet/MLS 实现，并完成第三方安全评估、密钥验证、恢复设计、滥用防护和隐私合规审查。
