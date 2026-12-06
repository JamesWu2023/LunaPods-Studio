# Luna Ultra 真机集成与验收

## 当前实现

`LunaUcd2Adapter` 已直接实现 Luna Wi‑Fi 控制，不再需要外部协议进程：

- TCP `192.168.42.1:6666`；
- UCD2 hello 和 3 秒 keepalive；
- 建连后用只读命令 15 验证会话；
- 云台命令 226，正负四方向和双轴 protobuf；
- 25 Hz 发送上限、单请求在途、ACK 后最新目标立即续发；
- 停止、回中；
- 8302 pan/tilt 轴限位保护；
- 8302 端点急停与开环角度锚定（不会主动寻找端点）；
- RTT/姿态年龄前视预测、AirPods 原生姿态轴和可选 iPhone 身体水平转向参考；
- socket/请求异常、输入过期和进程退出时停止。

协议来源与交叉验证见 [开源社区调研](OPEN_SOURCE_RESEARCH.md)。

## 连接顺序

1. 在 Luna 退出“USB 文件传输”界面，保持相机亮屏。
2. 电脑连接 Luna Wi‑Fi；Windows 应获得 `192.168.42.x/24` 地址。
3. 不要同时让官方 Insta360 App 占用控制连接。
4. 依次运行：

   ```powershell
   npm run probe:windows
   npm run probe:ucd2
   ```

5. 只有看到下面两个结果才进行运动测试：

   ```text
   wifi_control_ready
   ucd2_read_only_handshake_ok
   ```

如果 Windows 仍有 `192.168.42.x` 地址但 80 和 6666 都超时，通常是相机休眠、停留在 USB 模式或 Wi‑Fi 服务尚未恢复。唤醒相机、退出 USB 页面，必要时断开 USB 后重新开启 Luna Wi‑Fi。

## 有界运动测试

先预览，不运动：

```powershell
npm run probe:gimbal
```

确保镜头周围无遮挡后，执行一次向上轻微运动：

```powershell
npm run probe:gimbal -- --execute --direction up --value 10 --duration 200
```

探针限制：

- direction 只能是 `up/down/left/right`；
- value 只能是 `1..20`；
- duration 只能是 `100..500 ms`；
- 到期、失败和关闭时均发送停止；
- 不接受任意 message code 或任意十六进制载荷。

通过标准：输出 `gimbal_sequence_acknowledged_and_stopped`，镜头只向指定方向轻微移动并立即停止。多方向可复用一个会话：

```powershell
npm run probe:gimbal -- --execute --directions down,right,left --value 10 --duration 200 --pause 800
```

## 启动实时 AirPods 跟随

```powershell
npm run start:luna:opentrack
```

然后在任意支持 `Network over UDP` 的 iPhone OpenTrack 客户端中：

1. 填入电脑在 Luna 热点中的地址，例如 `192.168.42.x`；
2. UDP 端口使用 `4242`；
3. 启动 TrueDepth/摄像头/耳机姿态输入并开始发送；
4. 目视正前方；
5. 在 Bridge 仪表盘点击“回中”。

电脑仪表盘：`http://127.0.0.1:43153`。先用小幅度转头验证方向；若相反，用 `--opentrack-invert-yaw` 或 `--opentrack-invert-pitch` 重启 Bridge。自有 LunaPods iOS App 仍可用 `npm run start:luna` 和 TCP `43152`。

## 验收清单

1. 轻微上/下/左/右测试的物理方向正确。
2. 松手或停止后无持续运动。
3. 断开 iPhone 后约 300 ms 内输出归零。
4. 仪表盘“紧急停止”立即生效。
5. 回中使用独立 `08 02` 命令，2 秒内不混入跟随速度。
6. 到 pan/tilt 限位时收到 8302，触发停止并阻止继续撞向同一方向。
7. 录像中与待机状态分别测试。
8. 固件升级后至少重复只读握手、停止和四方向短脉冲。

## 当前技术限制

Luna 的成功响应只确认请求被接收，8302 只报告轴限位，没有连续绝对角度。控制器因此仍需使用已发送速度和时间估算云台朝向，并在偶然触发端点或物理回中时重新锚定。0.8.0 曾尝试主动寻找四方向端点来估算速度，真机证明运动范围过大且会撞机械限位，0.8.1 已彻底移除该方案。找到实际 pan/tilt 遥测后，仍应替换为闭环控制。
