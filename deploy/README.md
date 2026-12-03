# 单机部署（Ubuntu + systemd + nginx + PostgreSQL）

适用于已运行其他业务、没有 Docker 的共享服务器。MyWechat 挂在已有 HTTPS 站点的一个路径下（当前为 `https://deeprl.cn:18080/chat/`），复用现有域名和证书，不需要改 DNS。容器化部署见 [`docs/production.md`](../docs/production.md)。

> 腾讯云对这台机器的 443 握手不通（站点配置注释也说明 443 被安全组挡住），所以使用已放行的 18080。以后 443 可用时，把 `deploy.config.json` 的 `publicUrl` 改为 `https://deeprl.cn/chat`、`nginxListenPort` 改为 `443`，重新执行 `site` 和 `release`。

## 服务器布局

| 内容 | 位置 |
| --- | --- |
| 发布包（保留最近 3 个） | `/opt/mywechat/releases/<id>`，`/opt/mywechat/current` 指向当前版本 |
| 密文附件、头像 | `/var/lib/mywechat/{encrypted,avatars}`（仅 `mywechat` 用户可读写） |
| 服务端配置和密钥 | `/etc/mywechat/server.env`（首次 setup 在服务器上生成，不下发到本地） |
| API 进程 | systemd `mywechat-api`，只监听 `127.0.0.1:3100`，内存上限 512 MB |
| 数据库 | 现有 PostgreSQL 中独立的 `mywechat` 角色和库 |
| nginx | `/etc/nginx/snippets/mywechat-chat.conf`，并在 `deeprl.cn` 站点的 `:18080` server 块中加一行带 `# mywechat-include` 标记的 `include` |
| nginx 备份 | `/etc/nginx/mywechat-backup/`（每次 `site` 前自动备份；`nginx -t` 失败自动还原） |
| 交换文件 | `/swapfile` 2 GB（`swappiness=10`） |

## 首次部署

```powershell
cd deploy
npm install
$env:MYWECHAT_SSH_PASSWORD = '<SSH 密码>'   # 或在 deploy.config.json 设置 identityFile

node deploy.mjs check     # 只读检查
node deploy.mjs swap 2G   # 可选：主机内存紧张时加交换文件
node deploy.mjs setup     # 用户、目录、数据库、密钥、systemd
node deploy.mjs site      # 把 /chat 挂到现有 nginx 站点
node deploy.mjs release   # 本地构建服务端和 Web，上传、迁移、切换、健康检查

Remove-Item Env:MYWECHAT_SSH_PASSWORD
```

默认配置在 `deploy.config.example.json`；要覆盖时复制为 `deploy.config.json`（已忽略提交）。

## 日常

```powershell
node deploy.mjs release   # 发布新版本（健康检查失败自动回滚）
node deploy.mjs status    # 服务状态与健康检查
node deploy.mjs logs      # 最近 100 行服务日志
node deploy.mjs rollback  # 切回上一版（不回滚数据库迁移）
node deploy.mjs build     # 只在本地打包，不连接服务器
```

数据库迁移放在 `infrastructure/postgres/migrations/*.sql`，`release` 按文件名顺序各执行一次（单事务），记录在 `schema_migrations`。

## 客户端指向服务器

客户端在构建时写入地址，用户无需输入。Socket.IO 路径会自动跟随 API 前缀（`/chat/socket.io`）：

```powershell
$api = '--dart-define=API_BASE_URL=https://deeprl.cn:18080/chat/api'
flutter build web     --release --base-href /chat/ $api   # release 命令已自动执行
flutter build windows --release $api
flutter build apk     --release $api
flutter build ipa     --release $api
flutter build linux   --release $api
```

## 撤销部署

```bash
sudo systemctl disable --now mywechat-api
sudo sed -i '/# mywechat-include/d' /etc/nginx/sites-available/deeprl.cn && sudo nginx -t && sudo systemctl reload nginx
sudo rm -f /etc/nginx/snippets/mywechat-chat.conf /etc/systemd/system/mywechat-api.service
# 数据（确认不再需要后再删）：/opt/mywechat /var/lib/mywechat /etc/mywechat，数据库 mywechat
```

## 安全

- SSH 密码只从环境变量读取，不写入文件。服务器主机指纹首次连接时记录在 `deploy/.known_host`，之后不一致会拒绝连接。
- 建议改用 SSH 密钥登录并关闭密码登录，然后在 `deploy.config.json` 填 `identityFile`。
