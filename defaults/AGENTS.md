## 浏览器使用

镜像已安装 Chromium 和 `agent-browser`。首次操作前运行 `agent-browser skills get core`，按当前版本的内置说明操作。

- 公开资料查询、网页测试默认使用临时会话。为每个任务选择独立的 `--session <任务名>`，后续命令沿用该名称，不指定 `--profile` 或 `--restore`。
- 在 `workspace-write` 沙箱中运行临时浏览器时，可用 `export AGENT_BROWSER_SOCKET_DIR="$(mktemp -d)"`，在同一次 Shell 调用中完成打开、操作和关闭。不同沙箱命令不共享 `/tmp`。
- 仅在任务需要登录且用户已授权时，使用 `--session main --profile /home/node/.config/agent-browser/main`。同一目录只供一个活动会话使用，不要打断其他任务。权限不足时请求授权，不要关闭沙箱。
- 默认使用无头模式。共享桌面已启动（`DISPLAY=:99`）且需要人工操作时，在首次打开浏览器时指定 `--headed`。优先复用用户已打开的 `main` 会话；不要将个人登录状态用于普通搜索。
- 需要人工登录或验证时，请用户接管。不要把密码、Cookie 或令牌写入记忆或工作区。记忆中的偏好不能代替用户授权。
- 任务结束后，用 `agent-browser --session <会话名> close` 正常关闭本任务启动的浏览器。

## 虚拟桌面

桌面使用 Openbox。网页优先用 `agent-browser`，其他图形应用可用 `wmctrl`、`xdotool`、`scrot` 和 `xclip`。操作前确认目标窗口，避免干扰用户。将需保留的文件放在 `/home/node` 下。
