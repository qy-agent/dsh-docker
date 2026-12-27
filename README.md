# dsh-docker

构建预装 dsh-mnemon、腾讯官方 QQ 机器人插件和可选轻量桌面的 DeepSeek Harness Web 镜像。用户 home 固定为 `/home/node`，插件、配置、记忆、会话、浏览器数据和工作区都通过一个目录持久化。主程序放在 `/opt/dsh`，更换镜像后沿用用户数据。

## 快速启动

需要 Docker Engine 和 Docker Compose v2.24 或更新版本。

默认拉取公开镜像 `ghcr.io/qy-agent/dsh-docker:latest`，支持 amd64、arm64，Docker 会自动选择当前机器的架构。将 [compose.yaml](compose.yaml) 和 [.env.example](.env.example) 放到部署目录，执行：

```sh
cp .env.example .env
docker compose up -d
docker compose logs -f dsh
```

启动时会拉取最新镜像，用户数据保存到部署目录的 `./data`。更换镜像后，已安装的内置插件自动同步到镜像指定版本。

需要固定镜像版本时，修改 `.env` 中的 `DSH_IMAGE`，使用发布的版本标签或 `sha-<完整提交 SHA>` 标签。更新镜像并重建容器：

```sh
docker compose pull
docker compose up -d
```

用日志中打印的完整登录链接进入 DSH，默认访问地址为 `http://localhost:3080/`。API Key 可以填写到 `.env` 的 `DEEPSEEK_API_KEY`，也可以进入 DSH 的模型设置后保存。安装插件、打开界面不需要模型 Key；调用模型需要配置凭据。

启动后，进入“设置 → QQ 机器人”，使用手机 QQ 扫码绑定。机器人凭据保存在持久化 profile 的配置中，机器人状态、媒体与默认工作区保存在 `/home/node/.dsh-qqbot`。

默认只运行 DSH Web，不启动桌面或 noVNC，也不需要桌面密码。如需图形界面，见[启用虚拟桌面](#启用虚拟桌面)。

## 启用虚拟桌面

三种模式都只使用 `compose.yaml`，在 `.env` 中选择：

| 运行方式 | `DSH_DESKTOP_ENABLED` | `DSH_NOVNC_ENABLED` | 适用场景 |
|---|---|---|---|
| 默认 | `0` | `0` | 无头浏览器、命令行任务 |
| 仅虚拟桌面 | `1` | `0` | 运行图形程序，不开放远程桌面 |
| 可接管的桌面 | `1` | `1` | 通过浏览器查看和操作完整桌面 |

启用 noVNC 时，还需在 `.env` 中将 `DSH_NOVNC_PASSWORD` 设为独立随机密码（恰好 8 位英文字母或数字），不要复用其他账号密码。此前使用桌面附加配置的用户，升级时请在 `.env` 中将两个开关都设为 `1`。

修改配置后执行以下命令。要停用桌面，将两个开关设为 `0` 后再次执行：

```sh
docker compose up -d
```

使用本地构建的镜像时，执行 `DSH_IMAGE=dsh-docker:local docker compose up -d --pull never`。

启用 noVNC 后，默认在宿主机打开 `http://127.0.0.1:6080/vnc.html`，点击连接并输入桌面密码。连接后会显示带有右键提示的 DSH 壁纸。Openbox 默认没有任务栏，**右键点击桌面**可打开 `Chromium · main` 或终端，`Alt+Tab` 切换窗口。旧版镜像的空桌面是纯黑色，也可直接右键打开菜单。关闭 noVNC 网页只会断开查看，不会关闭桌面程序。

**从可信局域网访问桌面**：在 `.env` 中将 `DSH_NOVNC_PUBLISH_ADDRESS` 设为 Docker 宿主机的局域网 IP，例如 `DSH_NOVNC_PUBLISH_ADDRESS=192.168.1.10`。执行 `docker compose up -d` 后，其他设备用浏览器打开 `http://192.168.1.10:6080/vnc.html`。可用 `docker compose port dsh 6080` 核对实际映射。此设置独立于 DSH Web 的 `DSH_PUBLISH_ADDRESS`，不需要同时开放 Web。

即使关闭 noVNC，Docker 仍会占用映射端口；如有冲突，在 `.env` 中修改 `DSH_NOVNC_PORT`（默认 `6080`）。`6080` 提供的是浏览器界面，不是原生 VNC 服务。原生 VNC 的 `5900` 端口仅监听容器回环地址，不对外发布。

桌面只随 `web` 命令启动。可在 `.env` 修改分辨率 `DSH_DESKTOP_RESOLUTION`（默认 `1440x900`，宽高各 100～4096）和色深 `DSH_DESKTOP_DEPTH`（`16` 或 `24`，默认 `24`）。直接使用 `docker run` 启用 noVNC 时，需显式启用两个开关、传入独立密码并使用 `-p 127.0.0.1:6080:6080`。

**仅限可信的单用户环境。** noVNC 的密码与 DSH 登录独立，静态页面不要求密码，连接桌面时才验证。默认 HTTP/WebSocket 不加密，勿直接暴露到公网或不可信的容器网络；远程访问请用 SSH 隧道等加密连接。共享桌面的进程和能访问该显示的 Agent 可以看到同一个屏幕、剪贴板和登录状态，能操作终端；文件沙箱不隔离桌面输入。不要将不可信任务与个人账号放在同一桌面。

## 镜像内容

| 组件 | 固定版本或内容 |
|---|---|
| 基础镜像 | Node.js `24.22.3` / Debian Bookworm slim |
| pnpm | `11.28.5` |
| DSH | `0.3.0-rc.5`（上游 `latest` 版本） |
| dsh-mnemon | `0.5.67` |
| QQ 机器人插件 | `@tencent-connect/dsh-qqbot@0.5.6` |
| Mnemon CLI | `@mnemon-dev/mnemon@0.2.15` |
| 浏览器自动化 | Debian Chromium、`agent-browser@0.45.0`，支持 amd64、arm64 |
| 可选桌面 | Xvfb、Openbox、xterm、x11vnc、noVNC、websockify、xdotool、wmctrl、xclip、scrot |
| Python | Debian Python 3.11、uv `0.9.11`、python-docx、openpyxl、python-pptx、pypdf |
| GitHub CLI | Debian `gh`，支持 amd64、arm64 |
| 日常工具 | Bash、Git、SSH、curl、rg、jq、zip/unzip、ffmpeg、中文字体 |
| 运行辅助 | tini、gosu、bubblewrap（`bwrap`，供 DSH 沙箱使用）；保留 DSH 随包交付的原生依赖 |

Node 依赖使用两个提交到仓库的 `pnpm-lock.yaml`；Python 依赖使用包含校验哈希的 `python/requirements.lock`。Python 库安装在镜像的 `/opt/dsh-python` 虚拟环境中，`python` 已加入 PATH。

原生依赖所需的安装脚本在各自的 `pnpm-workspace.yaml` 中明确允许，编译工具只安装到构建阶段。最终镜像使用基础运行阶段和已构建的依赖。

构建阶段删除预装 Node 包的调试 source map；`node-pty` 仅保留当前平台的预编译文件；LibreOffice Kit 的 frame-forwarding 模块只有 macOS 和 Windows 预编译文件，Linux 从不加载，一并删除；agent-browser 的平台包可执行文件通过相对符号链接指向 `agent-browser` 包内的副本，内置技能相对该位置查找。清理由 `scripts/prune-dependencies.mjs` 在依赖复制进最终镜像之前完成；缺少当前平台的预编译文件或两份二进制不一致时构建直接失败。Python 下载缓存保存在构建缓存挂载中，虚拟环境使用独立文件，不依赖该缓存。浏览器、Office 渲染、中文字体和运行所需的原生依赖继续保留；预装包的 source map 不随镜像交付。

主程序安装必需的 peer 依赖；插件 profile 使用 DSH 的默认策略，复用宿主提供的框架依赖。

镜像默认启用 `web` profile 中的两个插件。Mnemon CLI 单独提供默认本地记忆后端。DSH 的 Office 渲染使用随 npm 依赖交付的 LibreOffice Kit。Chromium 和 agent-browser 在构建时安装，启动后可以直接进行无头浏览器自动化。Chromium 使用 Debian 软件仓库的版本，实际版本记录在 `/opt/dsh-image/versions.json`。

### 浏览器自动化

agent-browser 已加入 PATH，默认通过 `AGENT_BROWSER_EXECUTABLE_PATH=/usr/bin/chromium` 使用镜像内的浏览器，无需再执行 `agent-browser install`。例如：

```sh
docker compose exec --user node dsh agent-browser open https://example.com
docker compose exec --user node dsh agent-browser snapshot -i
docker compose exec --user node dsh agent-browser screenshot /home/node/workspaces/default/example.png
docker compose exec --user node dsh agent-browser close
```

默认使用临时浏览器，不全局指定 `--profile`。并行任务使用不同的 `--session 名称`，每条命令沿用对应名称。`--session` 只区分运行中的会话，不持久化账号。代理可通过 `agent-browser skills get core` 读取与安装版本对应的内置说明。Mnemon 可记住使用偏好，不用它存储密码、Cookie 或令牌。

需要长期登录时，使用唯一的 `main` Profile。桌面右键菜单首次启动 Chromium 时只打开一个空白标签页，再次点击会唤起已有窗口，保留当前页面。下面的 `tab list` 命令会启动或复用同一会话并列出标签页。`docker compose exec` 不继承入口脚本动态设置的 `DISPLAY`，因此需要显式传入：

```sh
docker compose exec --user node -e DISPLAY=:99 dsh agent-browser --session main --headed --profile /home/node/.config/agent-browser/main --args --no-startup-window tab list
docker compose exec --user node dsh agent-browser --session main snapshot -i
docker compose exec --user node dsh agent-browser --session main close
```

无头使用时省略 `-e DISPLAY=:99` 和 `--headed`。同一 Profile 不要由多个实例并发使用，改变显示模式前先关闭会话。Compose 固定主机名为 `dsh`；正常停止 Web 时会尝试先关闭 `main` 再退出桌面。避免强制终止容器，不要让多个容器共用同一份 Home。持久 Cookie 和站点本地数据可以保留，但临时 Cookie、已过期的登录状态和运行中的程序不保证恢复。

默认 `workspace-write` 沙箱不放开整个 Home。临时任务可在同一次沙箱命令里用 `export AGENT_BROWSER_SOCKET_DIR="$(mktemp -d)"` 后完成打开、操作和关闭。使用主浏览器需要授权访问其会话目录和 Profile；权限不足时请求用户确认。桌面使用 `:99` 和容器内的 Xauthority，不挂载宿主机显示器或共享宿主机 `/tmp`。

Compose 为浏览器设置 `1gb` 的 `/dev/shm`。`agent-browser` 在容器中会自动添加 `--no-sandbox`。镜像通过 Debian 的 `/etc/chromium.d/dsh-sandbox` 启动配置移除该参数，让有头和无头浏览器都使用 Chromium 自身的沙箱。使用其他自动化库时，请指定 `/usr/bin/chromium`。

在浏览器打开 `chrome://sandbox/`，应看到 `You are adequately sandboxed.`。如果启动时报 `No usable sandbox!`，请确认以 `node` 用户运行，并检查宿主机是否支持非特权用户命名空间和[项目的容器配置](#dsh-沙箱)。直接用默认参数运行 `docker run` 可能不满足这些条件；镜像不会自动退回无沙箱模式。

### GitHub CLI

GitHub CLI 已加入 PATH，实际版本记录在 `/opt/dsh-image/versions.json`。以 `node` 用户登录后，可以使用 `gh` 管理 GitHub 仓库、Issue 和 Pull Request：

```sh
docker compose exec --user node dsh gh --version
docker compose exec --user node dsh gh auth login --hostname github.com --git-protocol https --web
docker compose exec --user node dsh gh auth status
```

登录配置保存在 `/home/node/.config/gh`，随现有 home 数据目录持久化。

## 持久化与目录

Compose 把宿主机 `./data` 挂载到容器 `/home/node`。因此容器中的 `~` 就是 `/home/node`：

数据目录挂载使用 `:Z`，为启用 SELinux 的 Docker/Podman 设置私有容器标签。在 Fedora 等系统上，这让容器可以访问宿主机的数据目录；标签由挂载配置处理，文件所有权由入口脚本初始化。

```text
/opt/dsh/                              DSH 主程序和镜像内置依赖
/opt/dsh-seed/AGENTS.md                默认全局指引
/opt/dsh-seed/profiles/web/             完整预装 profile，供初始化和内置插件更新
/opt/dsh-image/versions.json            镜像组件版本清单

/home/node/                            持久化 home
├── .dsh/
│   ├── profiles/web/                   用户插件、lockfile、启用列表、配置
│   ├── .credentials.yaml              DSH 管理的凭据
│   ├── sessions/                      会话
│   ├── storages/                      工作区等持久记录
│   └── attachments/                   附件
├── .dsh-qqbot/                        QQ 机器人状态与模型偏好
│   ├── media/                         QQ 媒体附件
│   └── workspace/                     QQ 默认工作区
├── .mnemon/                           记忆、档案、Provider 状态
├── .agents/                           共享 AGENTS.md 与 skills
├── .config/agent-browser/main/         主浏览器 Profile
├── Desktop/ Documents/ Downloads/      桌面、文档、下载
├── Pictures/ Videos/ Applications/     图片、视频、用户应用
├── .local/                            用户全局 CLI 与 pnpm 数据
├── .cache/
└── workspaces/
    └── default/                       Web 默认工作区
```

QQ 机器人默认使用 `/home/node/.dsh-qqbot/workspace`。如果希望 QQ 项目也集中在 `workspaces` 下，可以创建 `/home/node/workspaces/qqbot`，然后在插件配置中将 `cwd` 设为该目录。容器内工作区的绝对路径应保持稳定：mnemon 的集中工作区模式根据路径生成存储 ID。

入口脚本先准备持久化目录权限，随后以 `node` 用户（UID/GID `1000:1000`）运行。默认 Compose 保留这一初始化流程；若自行设置 `user: 1000:1000`，需要提前确保挂载目录及工作目录可写。恢复的旧目录如果属于其他 UID，可将 `DSH_FIX_PERMISSIONS=1` 用于一次启动，完成后恢复为 `0`。

### 全局 AGENTS.md

镜像将 [默认浏览器指引](defaults/AGENTS.md) 打包到 `/opt/dsh-seed/AGENTS.md`。每次启动时，如果 `~/.agents/AGENTS.md` 和 `~/.dsh/AGENTS.md` 都不存在，入口脚本就以 `node` 用户将默认文件复制到 `~/.agents/AGENTS.md`。已有部署升级时也会补齐，不受 `DSH_SYNC_PLUGINS` 影响。

可直接编辑宿主机的 `./data/.agents/AGENTS.md`。重启或更换镜像不会覆盖已有文件，也不会追加新指令。保留空文件可停用默认指引；需要恢复当前镜像的默认值时，先备份并移走该文件，确认另一处没有全局指令，再重启容器。

### 首次启动和镜像升级

镜像在构建阶段准备完整的预装 profile。首次启动时，入口脚本在锁保护下把它复制到 `.dsh/profiles/web`，保留包目录和相对符号链接，并通过目录重命名完成初始化。没有 `package.json` 的非空 profile 会报错并保留文件，便于人工修复。

默认 `DSH_SYNC_PLUGINS=1`。当镜像内置插件清单、锁文件或 CPU 架构改变时，入口脚本将已有 profile 中安装的内置插件同步到镜像的固定版本，包括降级镜像时的版本同步；用户额外安装的插件依赖、启用列表和 `cordis.patch.yml` 保留。用户移除的插件不会重新添加，禁用的插件继续禁用。首次采用此流程的旧部署也会自动同步，无需先执行插件更新命令。同一镜像的普通重启不会重复安装，期间手动修改的插件版本保留到下次镜像插件清单或锁文件改变。

只有内置插件、且依赖设置与预装 profile 一致时，更新直接复用镜像内已经安装的依赖，无需联网。有用户额外插件或自定义依赖设置时，在临时 profile 中用 pnpm 安装，优先使用持久化缓存，缺少的包需要访问对应的软件源。完成后才替换正式 profile，并在 `.dsh/profiles/.web-image-backup` 保留最近一次更新前的完整 profile；更新失败会终止启动并保留原目录，下次启动重新尝试。初始化、同步和中断恢复共用一个锁。

需要下载依赖的首次升级可能耗时较长，单次安装最多等待 5 分钟，镜像健康检查提供 6 分钟的启动宽限期。

需要完全自行管理内置插件版本时，在 `.env` 设置 `DSH_SYNC_PLUGINS=0`，然后重新创建容器。自动同步由镜像入口脚本默认启用，已有部署仅更新镜像也能使用。跨 CPU 架构迁移后，用户全局安装的其他原生 CLI 仍需在目标架构重新安装。

构建时从固定版本的 mnemon bundle 读取完整默认配置，再将 `remoteAccess` 设置为 `trusted-host`，允许经过 DSH 认证的远程界面管理记忆与设置。这份覆盖只写入首次初始化的 profile。DSH 的 patch 替换整个 `config` 对象，升级 mnemon 后应核对保留的配置与新默认值。

## 安装与更新用户插件

```sh
docker compose exec --user node dsh dsh plugin --profile web add -w 插件完整包名@版本
docker compose restart dsh
```

内置插件通常随镜像自动更新。需要临时手动指定版本时，例如：

```sh
docker compose exec --user node dsh dsh plugin --profile web add -w dsh-mnemon@0.5.67
docker compose exec --user node dsh dsh plugin --profile web add -w @tencent-connect/dsh-qqbot@0.5.6
docker compose restart dsh
```

依赖、lockfile、启用列表和配置都位于持久化 profile 中。其他 profile 的插件需要分别安装。用户通过 `npm install -g` 安装的 CLI 默认放到 `/home/node/.local`；通过 `pnpm add -g` 安装的 CLI 放到持久化的 `PNPM_HOME`。DSH 主程序仍由镜像管理。

已有部署从 dsh-im 切换到腾讯官方插件时，更新镜像和 `compose.yaml` 后执行：

```sh
docker compose exec --user node dsh dsh plugin --profile web remove -w @xmanrui/dsh-im
docker compose exec --user node dsh dsh plugin --profile web add -w @tencent-connect/dsh-qqbot@0.5.6
docker compose restart dsh
```

已有 profile 会保留原插件，需要执行上述命令完成切换，然后在“设置 → QQ 机器人”重新绑定。旧 IM 状态保留在数据目录中。

### DSH 沙箱

镜像安装 Debian 的 `bubblewrap` 包，提供 `/usr/bin/bwrap`，版本记录在 `/opt/dsh-image/versions.json`。Compose 设置 `seccomp=unconfined`、`apparmor=unconfined` 和 `systempaths=unconfined`，允许 `node` 用户通过非特权用户命名空间创建 bwrap 所需的挂载与 PID 命名空间，并在新 PID 命名空间中挂载 `/proc`。Docker 默认屏蔽或只读挂载的 `/proc` 子路径会让部分内核拒绝嵌套的 procfs 挂载，例如 Orange Pi 的 `6.1.43-rockchip-rk3588` 内核；`systempaths=unconfined` 解除这项限制。这会放开容器默认的 seccomp、AppArmor 和系统路径屏蔽/只读限制；DSH 命令的文件访问范围仍由 bwrap 挂载规则约束，应用以 `node` 用户运行。

默认 `DSH_PERMISSION_MODE=workspace-write`：工作区和显式授权的额外目录可写，其他路径只读，`/tmp` 为每次命令独立的临时目录。可通过 `DSH_PERMISSION_MODE` 修改应用启动默认值。宿主机内核必须支持并允许非特权用户命名空间。

直接使用 `docker run` 时，同样传入 `--security-opt seccomp=unconfined --security-opt apparmor=unconfined --security-opt systempaths=unconfined`。Podman 对应的系统路径选项是 `--security-opt unmask=ALL`。已有部署更新 `compose.yaml` 权限后，执行 `docker compose up -d --force-recreate dsh` 使设置生效；`docker compose restart` 会沿用旧权限。此修复只修改容器运行配置，无需重新构建镜像。

可在容器中以实际运行用户检查 bwrap：

```sh
docker compose exec --user node dsh bwrap \
  --ro-bind / / --dev /dev --unshare-pid --proc /proc --die-with-parent -- true
```

该检查成功时没有输出。如果报 `bwrap: Can't mount proc on /newroot/proc: Operation not permitted`，确认已更新 Compose 并重建容器，然后检查实际配置：

```sh
docker inspect "$(docker compose ps -q dsh)" \
  --format 'security={{json .HostConfig.SecurityOpt}} masked={{json .HostConfig.MaskedPaths}} readonly={{json .HostConfig.ReadonlyPaths}}'
```

`security` 应包含上述三项，`masked` 和 `readonly` 应为空数组或 `null`。只有前两项时，命名空间可能创建成功，但 `/proc` 挂载仍被内核拒绝；DSH 会因此判断 bwrap 不可用。

## 局域网与反向代理

DSH Web 和 noVNC 默认都仅发布到宿主机回环地址。以下配置只开放 DSH Web；桌面访问请单独设置 [noVNC 的发布地址](#启用虚拟桌面)。在 `.env` 中配置 Web 局域网访问，例如：

```dotenv
DSH_PUBLISH_ADDRESS=0.0.0.0
DSH_PUBLISH_PORT=3080
DSH_PUBLIC_URL=http://192.168.1.10:3080/
```

```sh
docker compose up -d
```

`DSH_PUBLIC_URL` 的访问地址会自动加入 DSH 的可信主机列表。需要允许额外域名时，使用 `DSH_TRUSTED_HOSTS`，例如 `nas.example.com,192.168.1.10:3080`。

DSH 拒绝 `--host 0.0.0.0`；入口脚本从容器网卡选择具体 IP，再传给 DSH。`DSH_PUBLISH_ADDRESS=0.0.0.0` 配置的是 Docker 宿主机端口发布。更改宿主机端口时，同时更新 `DSH_PUBLIC_URL`。

如果由已有反向代理提供 HTTPS，将 `DSH_PUBLIC_URL` 设为实际 HTTPS 根地址。代理需要转发 WebSocket，并保留与浏览器 Origin 一致的 Host。登录使用 DSH 自身的完整登录链接或设备配对。

### 出站代理

在 `.env` 中直接设置标准代理环境变量，大小写两种形式用于兼容不同工具：

```dotenv
HTTP_PROXY=http://proxy:8080
http_proxy=http://proxy:8080
HTTPS_PROXY=http://proxy:8080
https_proxy=http://proxy:8080
NO_PROXY=localhost,127.0.0.1,::1
no_proxy=localhost,127.0.0.1,::1
NODE_USE_ENV_PROXY=1
```

Compose 通过服务的 `env_file` 读取部署目录的 `.env`，将代理变量直接传入容器。文件中明确设置的代理值（包括空值）优先于宿主机的同名环境变量；不再通过 `${HTTP_PROXY}` 等表达式从启动 Compose 的 shell 获取代理。`NODE_USE_ENV_PROXY=1` 启用 Node.js 的环境代理支持，第三方工具根据自身对代理环境变量的支持使用代理。修改后执行 `docker compose up -d --force-recreate dsh` 重新创建容器，使配置生效；`docker compose restart` 会沿用旧环境变量。

这里的 `proxy` 必须是容器能够访问的代理地址，`localhost` 或 `127.0.0.1` 指向容器自身。代理运行在宿主机时，填写容器可访问的宿主机局域网 IP，并在代理软件中允许局域网连接。也可以在 `.env` 中设置标准 `ALL_PROXY` / `all_proxy`；不使用代理时，将大小写的 HTTP、HTTPS、ALL 代理变量都留空。

检查实际容器中的代理值：

```sh
docker compose exec dsh printenv HTTP_PROXY http_proxy HTTPS_PROXY https_proxy ALL_PROXY all_proxy
```

已有部署需要先更新 `compose.yaml`，仅拉取镜像不会改变旧 Compose 的变量来源。升级前可临时清除启动 Compose 进程的代理变量，强制使用 `.env` 中的 HTTP/HTTPS 代理；已有本地镜像时使用 `--pull never`：

```sh
env -u HTTP_PROXY -u http_proxy -u HTTPS_PROXY -u https_proxy -u ALL_PROXY -u all_proxy \
  docker compose --env-file .env up -d --force-recreate --pull never dsh
```

## 构建与验证

```sh
make build
make test
make smoke
```

有 Podman 时也可以使用：

```sh
make build CONTAINER_ENGINE=podman
make smoke CONTAINER_ENGINE=podman
```

`make test` 覆盖具体 IP 绑定、公开 URL 与可信地址、认证响应的健康检查、首次及并发初始化、内置插件自动同步、离线依赖复用、用户插件与禁用状态保留、安装失败回滚与中断恢复、符号链接、依赖清理脚本（source map、预编译文件与 agent-browser 去重及其失败保护），以及 Compose 中 `.env` 代理覆盖宿主机变量和空值禁用代理。`make smoke` 创建临时数据卷，启动 Web、验证原生终端与 agent-browser 内置技能可用，以 `node` 用户验证 DSH 实际选择 bwrap，以及工作区和额外目录写入、范围外写入拒绝、只读模式、独立 `/tmp` 与 PID 命名空间；随后验证 Chromium 与 agent-browser 的页面打开、中文快照、点击和截图，验证临时登录与 QQ 绑定页接口、安装一个本地测试插件、保存真实 Mnemon 记忆和 QQ 状态，模拟旧内置插件版本声明，再重建容器验证自动同步、lockfile、用户插件加载与数据保留。浏览器测试使用内嵌页面；测试不调用模型 API，结束后清理自己的容器和卷。

容器测试默认不使用代理。需要代理下载升级依赖时，可以设置 `DSH_TEST_HTTP_PROXY` 和 `DSH_TEST_HTTPS_PROXY`；登录与健康检查仍直接访问临时容器。

跨版本升级使用两个不同的镜像，在同一个临时 home 上验证：

```sh
make upgrade-test IMAGE=dsh-docker:local UPGRADE_FROM=ghcr.io/qy-agent/dsh-docker:latest
```

也支持 `CONTAINER_ENGINE=podman`。需要固定旧版本时，将 `UPGRADE_FROM` 改为旧版本的 `sha-<完整提交 SHA>` 标签或 digest。缺少的镜像会先拉取；两个引用解析为同一镜像时，测试直接报错。测试先在禁用网络的临时 home 上验证只有内置插件时的离线升级和配置保留，再在另一个 home 中用旧镜像安装本地插件、写入插件配置并保存记忆、QQ 状态与工作区，随后使用新镜像启动。它验证内置插件的版本和 lockfile 已同步到新镜像，同时比较用户插件依赖、启用列表、配置和插件文件，验证自定义插件及其配置实际加载，并在升级后的容器中验证 Web、QQ 绑定接口、原生终端、bwrap 和浏览器。整个过程只使用自己的临时容器和卷。

`.github/workflows/build.yml` 先运行单元测试，再运行 amd64 构建、持久化与跨版本升级测试，以及 arm64 构建。升级基线默认为当前仓库已发布的 `latest`，在新镜像构建前拉取并固定到 digest；可以通过仓库 Actions 变量 `DSH_UPGRADE_FROM` 或手动运行的 `upgrade_from` 输入指定其他旧镜像，输入优先于变量。首次发布或 fork 仓库时，需指定已有的兼容镜像作为基线；基线拉取或升级失败会阻止发布。

默认分支和 `v*` 标签的发布构建把每个架构的产物按 digest 写入 GHCR，amd64 测试直接运行该 digest。全部验证通过后，发布任务仅合并这两个构建产物的 manifest，更新多架构镜像标签，不再重新构建。镜像标签和版本信息在构建前生成，随被测试的镜像一起发布；同一分支的新工作流会取消尚未完成的旧工作流。

多架构镜像发布到 `ghcr.io/<账号或组织>/<仓库名>`，包含 `linux/amd64`、`linux/arm64`，默认分支更新 `latest` 和 `sha-<完整提交 SHA>` 标签。推送 `v*` 标签也会发布对应标签的镜像；语义版本标签另外生成版本号和主次版本标签，例如 `v1.2.3` 会生成 `v1.2.3`、`1.2.3`、`1.2`。Pull Request 和其他分支只构建验证，不写入 GHCR。

发布使用 GitHub 自动提供的 `GITHUB_TOKEN`，不需要额外配置 Registry Secret。本仓库的 GHCR 镜像已公开，部署方式见“快速启动”。

### 修改默认版本或插件组合

修改 `core/package.json` 中的主程序、Mnemon CLI 和 agent-browser 版本；修改 `profiles/web/package.json` 的插件依赖与 `dsh.profile.bundles`。默认插件应声明 DSH bundle。然后重新生成锁文件并验证：

```sh
make lock
make build
make test
make smoke
```

`make lock` 先构建 Dockerfile 的 `toolchain` 阶段，再在临时容器中运行固定版本的 pnpm、uv 和同一套 Python。修改 Python 库时编辑 `python/requirements.in`。修改 Node 或 uv 镜像版本时，同步调整 `Dockerfile` 和锁文件脚本的默认值；pnpm 版本同时记录在 Dockerfile 和 `core/package.json`。

如果构建使用宿主机回环代理，可以给临时构建容器指定网络，例如 Linux 上的：

```sh
make lock CONTAINER_ENGINE=podman CONTAINER_NETWORK=host
make build CONTAINER_ENGINE=podman CONTAINER_NETWORK=host
```

这个选项只作用于依赖生成和镜像构建。Compose 的 Web 服务使用其默认容器网络。

## 备份

停止服务后备份整个 `data/` 目录，恢复到同一挂载路径：

```sh
docker compose stop
tar -czf dsh-home-backup.tar.gz data
docker compose start
```

缓存可以重新下载。若备份中省略 profile 的 `node_modules`，应保留 `package.json`、lockfile 和配置，并在恢复后通过 `dsh plugin --profile web install` 重装依赖。完整 home 备份也包含用户登录与机器人凭据。

## 上游与许可证

- [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)：CLI、profile、home 路径、Web 绑定与认证。
- [dsh-mnemon](https://github.com/omdsh-dev/dsh-mnemon)：记忆存储与远程管理。
- [Mnemon CLI](https://github.com/mnemon-dev/mnemon)：默认本地记忆后端。
- [dsh-qqbot](https://github.com/tencent-connect/dsh-qqbot)：腾讯官方 QQ 机器人插件，npm 完整包名为 `@tencent-connect/dsh-qqbot`。

本仓库构建脚本使用 MIT 许可证。镜像内第三方组件适用各自的许可证。
