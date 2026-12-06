# Windows + iPhone 免费安装路线

这条路线不购买 App、不需要本地 Mac，也不需要付费 Apple Developer Program：GitHub Actions 使用 macOS runner 生成无签名 IPA，Windows 上的 AltStore Classic 使用普通 Apple ID 给 IPA 做个人签名并安装到 iPhone。

## 必须接受的限制

- 普通 Apple ID 安装的 App 只有 7 天有效期；到期前需要让 iPhone 和运行 AltServer 的 Windows 电脑处于同一普通局域网并刷新。
- 同一设备最多同时保留 3 个侧载 App，AltStore 本身也占一个名额。
- iOS 16 或更高版本必须启用“开发者模式”。
- 不要把 Apple ID、密码或签名材料写进 GitHub 仓库或 Actions Secrets；本工作流只构建无签名 IPA，不需要任何 Apple 凭据。

## 第一步：免费云构建 IPA

1. 注册或登录 GitHub。
2. 新建一个仓库。公开仓库的标准 GitHub-hosted runner 免费；私人仓库可使用 GitHub Free 每月包含的 Actions 配额。为了避免意外收费，不添加付款方式，或在 Billing 中把 Actions 预算设为 0。
3. 把 `LunaPodsBridge` 目录里的全部内容上传到仓库根目录，确认下面的文件存在：

   ```text
   .github/workflows/build-ios-unsigned.yml
   ios/project.yml
   ios/LunaPods/
   ```

4. 打开仓库的 `Actions` 页面，选择 `Build unsigned iOS IPA`。
5. 点击 `Run workflow`，等待 `Build LunaPods unsigned IPA` 变绿。
6. 构建成功后打开仓库的 `Releases` 页面，进入最新的 `LunaPods unsigned` 预发布版本。
7. 直接下载 `LunaPods-unsigned.ipa`。它没有证书，不能直接点击安装，这是正常现象。

工作流不含自动 push 或 Apple 账号登录，只读取仓库源码并把 IPA 发布为 GitHub Release 附件。这里刻意不使用 Actions Artifact，避免免费账号的 Artifact 存储配额阻止 IPA 上传。

## 第二步：Windows 安装 AltStore Classic

按 AltStore 官方 Windows 指南操作：

1. 从 Apple 官网安装桌面版 iTunes 和 iCloud；官方指南优先要求非 Microsoft Store 版本。
2. 从 AltStore 官网下载并安装 AltServer for Windows。
3. 用 USB 把 iPhone 接到电脑，解锁并选择“信任此电脑”。
4. 在 iTunes 中为这部 iPhone 启用“通过 Wi-Fi 与此 iPhone 同步”。
5. 以管理员身份运行 AltServer，从任务栏图标选择 `Install AltStore` 和你的 iPhone。
6. 按 AltStore 提示登录普通 Apple ID。AltStore 官方说明凭据只发送给 Apple；仍建议使用启用了双重认证的专用 Apple ID。
7. 在 iPhone 上进入“设置 → 通用 → VPN 与设备管理”，信任该开发者。
8. 进入“设置 → 隐私与安全性 → 开发者模式”，开启并按提示重启。

官方指南：<https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows>

## 第三步：侧载 LunaPods

1. 把 `LunaPods-unsigned.ipa` 保存到 iPhone 的“文件”App，例如 iCloud Drive 或“在我的 iPhone 上”。
2. 打开 AltStore → `My Apps`，点击左上角 `+`，选择该 IPA。
3. 等待 LunaPods 出现在桌面。首次启动时允许“运动与健身”和“本地网络”。
4. 把支持头部追踪的 AirPods 连接到 iPhone并佩戴。

## 第四步：连接 Luna

先在普通 Wi-Fi 下完成安装与签名，然后：

1. 让 Windows 电脑和 iPhone 都连接 Luna Ultra 热点。
2. 保持 Luna 亮屏，退出 USB 文件传输页面。
3. 在项目目录运行：

   ```powershell
   npm run probe:ucd2
   npm run start:luna
   ```

4. 记下终端打印的 `iPhone target`，应类似 `192.168.42.x:43152`。
5. 在 LunaPods 中填写该 IP，端口 `43152`，点击“连接桥接器”。
6. 点击“启动头部追踪”，目视正前方后点击“以当前朝向回中”。
7. 打开电脑仪表盘 `http://127.0.0.1:43153`，先做小幅度方向测试。

## 每 7 天刷新

在签名到期前，把 iPhone 和 Windows 电脑接回能正常互通的家庭/办公 Wi-Fi，启动 AltServer，然后在 iPhone 的 AltStore 中点击 `Refresh All`。刷新不需要重新运行 GitHub Actions；只有源码改变时才需要重新构建 IPA。

如果 App 已过期，重新连接 USB，用 AltServer 重装 AltStore，再侧载同一个 IPA 即可。

