# Luna Ultra USB 模式与控制协议

## 结论

- 传输照片/视频：在 Luna 屏幕选择“文件传输”。
- 测试云台控制协议：不要停留在文件传输模式；退出 USB 存储模式，开启 Luna Wi‑Fi，并让电脑连接 Luna 热点。
- 当前检测到的 USB 模式不提供云台控制端口。

## 2026-08-27 真机检测结果

Windows 从 USB 描述符读取到：

```text
Bus reported name : Luna Ultra
VID / PID         : 2E1A / 1009
Windows service   : USBSTOR
USB class         : 08 (Mass Storage)
Subclass          : 06 (SCSI transparent command set)
Protocol          : 50 (Bulk-Only Transport)
Composite device  : no
Logical units     : Internal, SD Card
Media state       : No Media
```

这表示相机只向电脑暴露了标准大容量存储接口。没有发现：

- USB Ethernet / RNDIS/NCM 网卡；
- COM 串口；
- ADB 接口；
- 自定义 vendor control interface；
- 可通过 USB 访问的 TCP/IP 路由。

USB 本身不承载 Luna 的 IP 网络。后续连接相机 Wi‑Fi 后，电脑取得 `192.168.42.x/24`，80 和 6666 曾成功开放；UCD2 只读握手也成功。若网卡仍显示 `192.168.42.x` 但 80/6666 同时超时，应检查相机是否休眠或停留在 USB/文件传输页面，不能仅凭旧 IP 判断 Wi‑Fi 控制服务仍在线。

## 自动检测

Windows 上在项目根目录运行：

```powershell
npm run probe:windows
```

如需在没有发现相机路由时仍强制测试已知端口：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File bridge/tools/probe-luna.ps1 -ForceNetworkProbe
```

JSON 输出：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File bridge/tools/probe-luna.ps1 -Json
```

主要判定结果：

| Verdict | 含义 |
|---|---|
| `wifi_control_ready` | 已连 Luna Wi‑Fi，TCP 6666 可达，可以继续 UCD2 握手测试 |
| `file_transfer_ready_control_unavailable` | DCIM 已挂载，只能传文件，不能控制云台 |
| `usb_mass_storage_waiting_for_media` | 已枚举为存储设备，但相机尚未向电脑提供存储介质 |
| `usb_mass_storage_only_control_unavailable` | USB 存储可用，但不存在控制接口 |
| `luna_not_detected` | 未发现 Luna USB 设备 |

## 控制协议测试准备

1. 在 Luna 退出文件传输/USB 模式。
2. 打开 Luna：设置 → Wi‑Fi 设置。
3. 在 Windows 中连接 Luna 的 Wi‑Fi 热点。
4. 保持 Luna 开机，不打开手机 Insta360 App，避免它占用连接。
5. 运行 `npm run probe:windows`。
6. 看到 `wifi_control_ready` 后，再进行 TCP 6666 的 UCD2 握手与状态查询。

只读 UCD2 握手探针已经包含在项目中：

```powershell
npm run probe:ucd2
```

它只会：

1. 连接 `192.168.42.1:6666`；
2. 发送 UCD2 STREAM 会话授权帧；
3. 发送允许列表中的 `GET_CURRENT_CAPTURE_STATUS`（命令 15）；
4. 验证响应 request id、载荷长度和校验和。

它不会开始/停止录像、删除文件、修改设置或移动云台。代码层对非只读命令实行允许列表拒绝。

当前云台协议已通过社区官方 App PCAP 和实机有界回放确定为命令 226。项目提供受限主动探针，不允许任意代码或任意 payload：

```powershell
npm run probe:gimbal -- --execute --direction up --value 10 --duration 200
```

详见 [真机集成与验收](REAL_DEVICE_INTEGRATION.md)。
