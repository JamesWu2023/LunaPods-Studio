# 开源社区调研与采用结论

调研日期：2026-08-27，更新于 2026-08-28。目标是复用已经过实机验证的协议事实，避免重复扫描未知命令或对相机发送随机载荷。

## 与本项目直接相关

### ClipTrack

- 仓库：<https://github.com/kaikaiyang117/cliptrack>
- 协议文档：<https://github.com/kaikaiyang117/cliptrack/blob/main/docs/luna-control-protocol.md>
- 实验日志：<https://github.com/kaikaiyang117/cliptrack/blob/main/docs/luna-wifi-experiment-log.md>

该项目目标是用手机姿态或 FreeClip 2 控制 Luna Ultra，和 LunaPods Bridge 的最后一跳高度一致。其公开记录包含官方 Insta360 App PCAP、请求/响应匹配、校验和验证及 Luna 实机有界回放。

采用的协议事实：

```text
camera             192.168.42.1:6666/TCP
framing            UCD2
keepalive          type 5 hello，约每 3 秒
gimbal command     226
success response   command 200
vertical           nested protobuf sint32 field 1：上正、下负
horizontal         nested protobuf sint32 field 2：右正、左负
stop body          08 01 12 00
recenter body      08 02
PTZ notification   8302；field 2=tilt 限位，field 3=pan 限位
verified envelope  command values [-20,+20]，20–30 Hz
```

代表性 body：

| 动作 | 十六进制 body |
|---|---|
| 上 +20 | `08 01 12 02 08 28` |
| 下 −20 | `08 01 12 02 08 27` |
| 右 +20 | `08 01 12 02 10 28` |
| 左 −20 | `08 01 12 02 10 27` |
| 停止 | `08 01 12 00` |

仓库根目录未发现可确认的 `LICENSE` 文件。因此 LunaPods Bridge 只采用公开记录的协议事实和测试向量，编码器、TCP 会话、适配器及测试均独立编写，没有复制其源码。

### Luna Ultra Desktop

- 仓库：<https://github.com/Ripwords/insta360-luna-ultra-desktop>
- 协议缺口：<https://github.com/Ripwords/insta360-luna-ultra-desktop/blob/master/docs/PROTOCOL-GAP.md>

这是当前最完整的 Luna 桌面应用尝试，确认了 TCP 6666、UCD2 帧、CRC 变体、HTTP 80 媒体索引和请求关联。调研时该项目的 gimbal/pan/tilt 仍标记为 on hold，但其 UCD2 传输研究与本机只读握手结果一致。

### Insta360 Luna Ultra Reverse Engineering

- 仓库：<https://github.com/derrickyau9/insta360-luna-ultra-reverse-engineering>

记录了 Luna 的 `192.168.42.1` 网络、开发端口、ADB/SSH 和设备配置。启用 root/ADB 会改变相机持久状态并扩大攻击面，本项目没有执行这些步骤；当前控制协议不需要 root。

### Downloader / 媒体管理项目

- <https://github.com/Excaliburcccc/insta360-luna-downloader>
- <https://github.com/wss434631143/luna-ai-cut>

这些项目独立印证了 Wi‑Fi 控制会话和 HTTP 媒体访问，但主要解决文件列表与下载，不提供 AirPods 或云台姿态闭环。

### OpenTrack UDP 与 SmoothTrack

- OpenTrack：<https://github.com/opentrack/opentrack>
- 轴枚举：<https://github.com/opentrack/opentrack/blob/720e57a34b3a61898f9183d075b2fc6d98b3f7b1/api/plugin-api.hpp>
- UDP 接收实现：<https://github.com/opentrack/opentrack/blob/720e57a34b3a61898f9183d075b2fc6d98b3f7b1/tracker-udp/ftnoir_tracker_udp.cpp>
- SmoothTrack：<https://apps.apple.com/us/app/smoothtrack-head-tracker/id1528839485>

OpenTrack 源码确认 UDP tracker 直接读取 `double[6]`，轴枚举顺序为 `TX, TY, TZ, Yaw, Pitch, Roll`。SmoothTrack 的版本记录确认其 AirPods Pro 模式可输出 3DoF 头部方向数据到 OpenTrack。LunaPods Bridge 0.4.0 因此独立实现相同的 48 字节 UDP 输入，不要求 Windows 再启动一层 OpenTrack；它严格拒绝长度错误、NaN 和 Infinity，并在 Bridge 内完成回中与失联停机。

免费 App Store 客户端也可复用该入口：

- Head Tracker（John Yu）：<https://apps.apple.com/us/app/head-tracker/id1527710071>，商店说明为 TrueDepth 6DoF、Wi-Fi 直连 OpenTrack；
- HeadTrack（Thomas Vos）：<https://apps.apple.com/us/app/headtrack/id6755665009>，商店说明支持 iPhone 陀螺仪/摄像头以及直接连接 OpenTrack。

两者解决免费实时头追，但公开说明没有宣称读取 AirPods IMU。若必须使用耳机内置传感器，应使用本项目 `ios/` 源码经免费个人签名侧载，或使用明确提供 AirPods 模式的客户端。

## 排除的误匹配

`mapleroyal/luna-ultra-gui` 的 “Luna Ultra” 指 Codex 模型/协作模式，不是 Insta360 相机，和本项目无关。

## 本项目仍需解决的部分

- AirPods 姿态仍必须由 iPhone 上获准使用 Core Motion 的 App 读取，无法由 Windows 直接读取或伪装成 Luna 蓝牙配件；无 Mac 时可使用 SmoothTrack 作为现成采集端。
- Luna 的 8302 通知只有轴限位，没有实际 pan/tilt 角度，所以当前是真实速度控制加开环角度估计。
- 若未来社区或官方给出绝对角度遥测，应把控制器升级为闭环；这会显著降低多次往返后的累计漂移。
