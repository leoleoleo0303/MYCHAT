# 工作区本地工具链（不占用 C 盘）

本机 C 盘空闲空间很小，因此开发工具和大体积缓存都安装在当前工作区所在的 D 盘。

## 目录约定

```text
d:\desk\workspace\mywechat\
├─ .tools\flutter\     Flutter SDK（约 2.5 GB）
├─ .tools\docker\      Docker Desktop 程序文件
├─ .docker-data\       Docker 的 WSL 虚拟磁盘：镜像、卷、构建缓存
└─ .cache\
   ├─ pub\             Dart/Flutter 包缓存
   ├─ gradle\          Android 构建缓存
   └─ temp\            构建临时文件
```

这些目录都已加入 `.gitignore`，不会进入版本库。

## 安装 Flutter

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\install-flutter.ps1
```

脚本会下载官方归档、校验发布方公布的 SHA-256，然后解压到 `.tools\flutter`。下载支持断点续传：中断后重新运行即可继续，不会从头开始。校验不通过时不会解压。

## 每次开发前激活

在 PowerShell 会话中点源该脚本：

```powershell
. .\tools\use-local-toolchain.ps1
```

它只修改当前会话，不写入系统 PATH，并把以下变量指向 D 盘：

- `FLUTTER_ROOT`
- `PUB_CACHE`
- `GRADLE_USER_HOME`
- `TEMP` / `TMP`

未激活就直接运行 `flutter` 会提示找不到命令，这是预期行为。

## 安装 Docker Desktop

必须在**管理员** PowerShell 中运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\install-docker-desktop.ps1
```

脚本会启用 WSL 2 平台（不安装额外 Linux 发行版），下载官方安装器，然后以下列路径安装：

- 程序文件：`.tools\docker`
- WSL 虚拟磁盘：`.docker-data`

需要管理员权限的原因：首次启用 WSL 2 是一次性机器级操作；而只有全机安装模式支持 `--installation-dir`，每用户模式会强制安装到 `%LOCALAPPDATA%`，也就是 C 盘。

建议传入官方公布的安装器校验和，脚本会在安装前核对：

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\install-docker-desktop.ps1 -Sha256 '<官方 SHA-256>'
```

校验和见 [Docker Desktop release notes](https://docs.docker.com/desktop/release-notes/)。

## C 盘仍会占用的部分

以下内容由 Windows 和 Docker 固定写入系统盘，安装参数无法重定向：

- WSL 平台组件和 Linux 内核，约数百 MB
- Docker Desktop 的设置、登录凭据和日志，位于 `%APPDATA%`、`%LOCALAPPDATA%`
- Windows 可选功能本身

容器镜像、卷和构建缓存这些真正会持续增长的数据都在 `.docker-data`。

## 释放空间

```powershell
# 清理 Docker 未使用的镜像、容器、网络和构建缓存
docker system prune -a

# 清理 Flutter 构建产物
Remove-Item -Recurse -Force .\apps\client\build

# 清理下载缓存
Remove-Item -Recurse -Force .\.cache\temp
```

`docker system prune -a` 会删除未使用的镜像，下次构建需要重新拉取。
