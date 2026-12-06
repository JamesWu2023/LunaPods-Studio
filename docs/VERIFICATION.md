# 验证记录

验证环境：Windows 11、Node.js 20.19.3，以及 GitHub Actions `macos-15` / Xcode，2026-08-27 至 2026-08-29。

## 自动测试

- `npm test`：28 / 28 通过。
- 覆盖 JSON Lines 网络协议、OpenTrack 48 字节 UDP 布局/非法值/回中/缩放/轴反转、姿态控制器、滤波器、UCD2 分片/校验和、真实本机 TCP 请求关联、云台 protobuf 黄金向量、命令 226 封装、8302 限位解码和 Luna 适配器停止/回中行为。
- GitHub Actions iOS XCTest：21 / 21 通过；覆盖 UCD2、控制器、AirPods 原生 yaw/pitch/角速度轴、正向上仰、竖直固定 iPhone 的身体水平转向抵消、跨设备俯仰隔离和固定角度变化检测。
- `iphoneos` Release 无签名构建、IPA 打包、Info.plist/版本/后台音频声明及 IPA 结构校验全部通过；0.8.1 运行记录为 [Actions #33242990486](https://github.com/JamesWu2023/LunaPods-Studio)。
- 四方向黄金向量与社区官方 App PCAP记录一致：

  ```text
  up    08 01 12 02 08 28
  down  08 01 12 02 08 27
  right 08 01 12 02 10 28
  left  08 01 12 02 10 27
  stop  08 01 12 00
  ```

## Windows / USB 真机结果

- 设备：`Luna Ultra`，`VID_2E1A/PID_1009`。
- USB 类：Mass Storage `08/06/50`，Windows 服务 `USBSTOR`，非 composite。
- LUN：`Internal`、`SD Card`，检测时均为 `No Media`。
- USB 未暴露串口、USB 网络、ADB 或自定义控制接口；文件传输模式与云台控制无关。

## Wi‑Fi / UCD2 真机结果

首次连接成功时：

```text
电脑地址              192.168.42.x/24
相机地址              192.168.42.1
TCP 80                open，约 8 ms
TCP 6666              open，约 2 ms
UCD2 handshake        success
只读查询命令          15 GET_CURRENT_CAPTURE_STATUS
响应命令              200
响应 body             8 bytes
校验和                valid
往返                  约 280 ms（含握手等待）
```

这证明当前相机固件上的 6666 是真实 UCD2 控制通道。

## 主动云台协议验收

首次尝试时相机处于不可达状态，没有命令送达。恢复相机亮屏和 Wi‑Fi 服务后，2026-08-28 重新验收：

```text
只读握手              ucd2_read_only_handshake_ok
握手耗时              266 ms
状态响应              code 200，8-byte body，checksum valid
运动                  up / command 10 of 20 / 200 ms
主动探针结果          gimbal_command_acknowledged_and_stopped
总耗时                475 ms
收到确认的命令帧      6
PTZ limit stops       0
```

用户确认镜头物理向上且立即停止。随后在单一 TCP 会话中完成其余三方向：

```text
sequence               down -> right -> left
command strength       20 / 20
duration               500 ms each
pause                  1200 ms
result                 gimbal_sequence_acknowledged_and_stopped
elapsed                4230 ms
acknowledged frames    26
PTZ limit stops        0
```

用户确认下、右、左方向均正确，三段停止正常。至此命令 226 的上/下/右/左和停止流程已在本机 Luna 上完成物理验收。

## 真实桥接器启动验收

`npm run start:luna` 成功建立真实 UCD2 会话并同时启动：

```text
Luna adapter       luna-ucd2://192.168.42.1:6666
pose TCP           0.0.0.0:43152
dashboard          http://127.0.0.1:43153
iPhone target      192.168.42.x:43152
adapter connected  true
idle pan / tilt    0 / 0
```

没有 iPhone 客户端时云台保持静止。退出桥接器后再次只读握手成功，响应 code 200、校验和有效，确认控制连接已释放且相机服务正常。

## Apple 侧验证与剩余真机项

- iOS 工程已由 macOS/Xcode 完整编译、测试并生成 0.8.1 无签名 IPA。
- 早期版本已在 iPhone 13 Pro Max + AirPods Pro + Luna Ultra 上确认 `CMHeadphoneMotionManager` 可用、四方向正确、直连跟随和物理回中有效。
- 0.8.0 的端点自学习在真机测试中出现运动范围过广并撞机械限位，同时暴露耳机四元数重建导致的俯仰反向/上仰不足及过早采集零点问题；该 Release 已撤回。0.8.1 删除全部端点学习代码、清除旧模型、恢复已验证的原生耳机轴，并改为物理回中稳定后采集零点。
- 0.8.1 的胸前 iPhone 水平参考、风险阈值自动回中、增强俯仰和锁屏长时间稳定性仍需同一套真机做最终体验验收；没有连续云台角度遥测时，这些优化仍是受锚点约束的开环估计，不应表述为完整闭环。
- Windows 无 Mac 路线已实现通用 OpenTrack 兼容 UDP 4242 输入：严格校验 48 字节、6 个小端 `double`，字段顺序为 X/Y/Z/Yaw/Pitch/Roll，并支持自动回中、缩放与轴反转。仍需用用户选择的 iOS Head Tracker 真机确认最终轴方向。

本机模拟器端到端验收已完成：Bridge 识别 UDP 客户端，20 ms 采样持续更新姿态；网页回中后目标回到约 0°；停止 UDP 发包后 `poseAgeMs > 300`，控制器进入 `stale`，pan/tilt 均为 0。
