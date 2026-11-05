# 域名、HTTPS 和生产容器部署

## 用户无感连接

用户只安装应用或打开 `https://chat.example.com`。客户端发布包内置域名，不提供 IP 输入框：

```text
API_BASE_URL=https://chat.example.com/api
REALTIME_URL=https://chat.example.com/realtime
TURN_URL=turn:turn.example.com:3478
```

Socket namespace 是 `/realtime`，实际 Engine.IO 请求路径是 `/socket.io`。Caddy 自动代理后者并申请/续期 TLS 证书。服务器 IP 变化时只更新 DNS。

## DNS 和端口

部署前将以下 DNS A/AAAA 记录指向服务器：

- `CHAT_DOMAIN`，例如 `chat.example.com`
- `TURN_DOMAIN`，例如 `turn.example.com`

防火墙/云安全组只开放：

- TCP 80、443；UDP 443（HTTP/3，可选）
- TURN TCP/UDP 3478
- TURN UDP 49160–49200

不要公开 PostgreSQL 5432、Redis 6379 或 NestJS 3000。生产 Compose 把数据库和 Redis 放在 internal backend 网络。

## 配置

```powershell
Copy-Item .\infrastructure\production.env.example .\.env.production
```

编辑 `.env.production`：

- 设置真实域名和公网 IP。
- 为 PostgreSQL、Redis、JWT 和 TURN 使用不同随机密码。
- `DATABASE_URL`、`REDIS_URL` 中的特殊字符必须 URL 编码。
- 生成独立 32-byte Push token 加密 key，并以 canonical Base64 保存。
- Firebase 未准备好时保持 `FCM_ENABLED=false`。

不要提交 `.env.production`、Firebase service account、APNs key、TLS private key或数据库备份。

## 准备 Flutter Web

生产镜像需要先生成 `apps/client/web/`：

```powershell
powershell -ExecutionPolicy Bypass -File .\apps\client\tool\bootstrap_platforms.ps1
```

启用 Web Push 时还要运行 `configure_firebase_web.ps1`。其参数必须与 `.env.production` 的 Web Firebase 公共值一致。

## 首次启动

不启用 FCM：

```powershell
docker compose --env-file .env.production -f compose.production.yaml up -d --build
```

启用 FCM 并挂载仓库外 ADC 文件：

```powershell
docker compose `
  --env-file .env.production `
  -f compose.production.yaml `
  -f compose.firebase.yaml `
  up -d --build
```

查看状态：

```powershell
docker compose --env-file .env.production -f compose.production.yaml ps
```

Caddy 会在 DNS 生效且 80/443 可达后自动获取证书。访问：

```text
https://chat.example.com
https://chat.example.com/api/health
```

## 数据库说明

`infrastructure/postgres/init/001-schema.sql` 只在 PostgreSQL 数据目录为空时执行，适合全新部署。它不会升级已有数据库。对已有实例：

1. 创建并验证显式 migration；
2. 备份数据库和附件/头像卷；
3. 在预发布环境演练；
4. 再执行生产迁移。

禁止为了升级将生产 `DB_SYNCHRONIZE` 改为 true。

升级脚本在 `infrastructure/postgres/migrations/`，按文件名顺序各执行一次，执行记录写在 `schema_migrations` 表。全新安装的 `001-schema.sql` 已包含全部迁移。圈子功能需要 `002-circles.sql`：

```bash
docker compose -f compose.production.yaml exec -T postgres \
  pg_dump -U mywechat -d mywechat -Fc > backup-before-002.dump
docker compose -f compose.production.yaml exec -T postgres \
  psql -U mywechat -d mywechat -v ON_ERROR_STOP=1 -1 < infrastructure/postgres/migrations/002-circles.sql
```

`-1` 让整个脚本在一个事务里执行，失败会整体回滚。迁移后再部署新版服务端。

## 网页版 AI 助手与 CSP

网页版 AI 助手由浏览器直接请求 AI 服务商，Caddy 的 `Content-Security-Policy` 必须放行这些地址。默认放行 OpenAI、DeepSeek、通义千问、Kimi 和智谱。要换成别的服务商，在 `.env` 里设置空格分隔的完整来源列表：

```dotenv
AI_CONNECT_SRC=https://api.openai.com https://your-gateway.example.com
```

服务商本身还要允许浏览器跨域（CORS）。不支持跨域的服务商只能在手机和桌面客户端使用。返回图片下载地址（而不是 base64）的图片接口，其图片域名也需要加入列表。

## 持久化和备份

需要备份：

- `postgres-data`
- `app-storage`（密文附件和头像）
- `caddy-data`（证书和状态）

Redis 主要承载实时跨实例广播，不是消息真实来源；消息真实状态在 PostgreSQL。备份必须加密并定期执行恢复演练。

## 安全边界

- Caddy 强制 HTTPS/HSTS，并提供 CSP、nosniff、frame deny 和权限策略。
- NestJS、数据库和 Redis 不直接暴露公网。
- Web 客户端中的 Firebase公共配置和 TURN 凭据可被提取。TURN 凭据必须权限受限并定期轮换；后续应改为后端签发短期 TURN REST credentials。
- 当前头像和密文附件使用单机 volume。多实例部署前应迁移到受访问控制的对象存储。
- 当前 `e2ee-v1` 未经审计，不应作为生产安全承诺。
