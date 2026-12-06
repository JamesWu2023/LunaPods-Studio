# Luna Codex Studio / Windows 桌面联动

This is an explicitly started, one-job-at-a-time Windows worker. It uses the Codex CLI already installed and signed in on this computer. It does not copy or print the CLI login. The worker never executes text returned by the model.

这是一个需要用户手动启动的 Windows worker，每次只处理一个任务。它使用这台电脑已安装并登录的 Codex CLI，不复制或显示 CLI 登录信息，也不会执行模型返回的文字。

## Start / 启动

1. On the iPhone, open Luna's desktop pairing screen and note the HTTPS address, eight-digit pairing code, and SHA-256 certificate fingerprint.
2. On first connection, inspect the phone certificate in the browser's certificate viewer and compare its SHA-256 fingerprint with the value shown by Luna. Do not proceed if they differ.
3. In PowerShell, from this repository folder, start the worker (the fingerprint is public certificate metadata; the pairing code is entered only at the prompt):

```powershell
node bridge/codex-studio.mjs --url https://PHONE-IP:PORT --fingerprint SHA256_HEX
```

4. Type the eight-digit code at the hidden prompt. Press `Ctrl+C` to stop.

1. 在 iPhone 打开 Luna 的桌面配对页，记下 HTTPS 地址、8 位配对码和 SHA-256 证书指纹。
2. 首次连接时，在浏览器证书查看器里核对手机显示的 SHA-256 指纹；不一致就不要继续。
3. 在仓库目录的 PowerShell 里运行上面的命令。指纹只是公开证书信息；配对码只在隐藏输入提示中输入。
4. 输入 8 位配对码。按 `Ctrl+C` 停止。

## Images and privacy / 图片与隐私

By default, jobs containing a photo are rejected. To allow photo-based `travel_guide` and `follow_target` tasks for this run, add `--allow-images` after reviewing the request:

```powershell
node bridge/codex-studio.mjs --url https://PHONE-IP:PORT --fingerprint SHA256_HEX --allow-images
```

Images are limited to JPEGs up to 4,000,000 bytes. A job image is written to a new temporary directory, passed to the signed-in Codex CLI, and deleted when that job finishes or fails. The image and task text are sent to the Codex service through the CLI. No real photo or live model request is used by the automated tests.

默认会拒绝带照片的任务。若确认要在本次运行中启用 `travel_guide` 和 `follow_target` 图片任务，再加 `--allow-images`。JPEG 最大 4,000,000 字节；图片仅写入本次任务的临时目录，任务成功或失败后删除。图片和任务文字会通过 CLI 发送给 Codex 服务。自动化测试不会上传真实照片，也不会调用真实模型。

Supported task names are `photo_grade`, `camera_move`, `travel_guide`, `follow_target`, text-only `focus_cues`, and text-only `acoustic_command`. Photos are accepted only for `travel_guide` and `follow_target`. Jobs use an isolated temporary working directory, read-only sandbox, ephemeral CLI session, disabled shell/app/browser features, strict JSON output schema, and a 90-second process timeout. The phone API receives only the final UTF-8 output string or a short error code.

支持的任务名：`photo_grade`、`camera_move`、`travel_guide`、`follow_target`，以及纯文本 `focus_cues`、`acoustic_command`。仅 `travel_guide` 和 `follow_target` 可带照片。每个任务使用独立临时工作目录、只读沙箱、临时 CLI 会话、关闭 shell/app/browser 等工具、JSON Schema 输出约束和 90 秒进程超时。手机 API 只会收到最终 UTF-8 输出字符串或短错误码。

The phone uses a self-signed certificate. This worker makes no global TLS setting changes: it opens a dedicated TLS socket, verifies the displayed SHA-256 fingerprint and hostname, and only then creates the HTTP request containing the pairing code. The verified fingerprint is the trust anchor for that one connection.

手机使用自签名证书。worker 不修改全局 TLS 设置：它先建立独立 TLS 连接，校验手机展示的 SHA-256 指纹和主机名，校验通过后才创建带配对码的 HTTP 请求。该指纹只作为这条连接的信任依据。
