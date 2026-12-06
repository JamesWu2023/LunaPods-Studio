import SwiftUI

struct ContentView: View {
    @ObservedObject var model: TrackingViewModel
    @State private var showAdvanced = false
    @State private var showVisionDemo = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    oneStepControls
                    statusGrid
                    trackingStage
                    tuningPanel
                    automationPanel
                    advancedPanel
                    Text(LP.text("安全：手机直连仍有 300 ms IMU 断流停止、命令限幅和 Luna 8302 限位急停。首次测试请让云台远离障碍物。", "Safety: direct phone control stops after 300 ms without IMU data, limits commands, and stops at Luna's 8302 limit notification. Keep the gimbal clear of obstacles during the first test."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(20)
            }
        }
        .sheet(isPresented: $showVisionDemo) { VisionDemoView() }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            Text("Head tracking").font(.largeTitle.bold())
            Spacer()

            StatusDot(isLive: model.isLive)
        }
    }

    private var oneStepControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(LP.text("一步运行", "Quick start"), systemImage: "bolt.fill")
                    .font(.headline)
                Spacer()
                Text(model.controlTarget == .lunaDirect ? LP.text("无需电脑", "No computer needed") : LP.text("备用模式", "Bridge mode"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(primaryStatusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button(primaryActionLabel) {
                if model.trackingArmed || model.calibrationPending {
                    model.stopTracking()
                } else {
                    model.calibrateAndStart()
                }
            }
            .buttonStyle(PrimaryButtonStyle())

            if model.recenterReadyForConfirmation {
                Button(LP.text("确认镜头已回正，开始跟随", "Confirm camera is centered and start tracking")) { model.confirmRecenter() }
                    .buttonStyle(SecondaryButtonStyle())
            }

            Button(LP.text("打开视觉找物 Demo", "Open visual object finder demo")) { showVisionDemo = true }
                .buttonStyle(SecondaryButtonStyle())

            HStack(spacing: 12) {
                Button(LP.text("重新校准", "Recalibrate")) { model.recenter() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!model.isTargetConnected)
            Button(model.isTargetConnected ? LP.text("断开", "Disconnect") : LP.text("重新连接", "Reconnect")) {
                    model.toggleTargetConnection()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .cardStyle()
    }

    private var primaryStatusText: String {
        if model.recenterReadyForConfirmation {
            return LP.text("看一眼 Luna 的镜头，确认已经回正并停稳。头朝正前方，再确认。", "Check that Luna's camera is centered and still. Face forward, then confirm.")
        }
        if model.waitingForConfirmedPose { return "Center confirmed. Waiting for fresh motion before starting." }
        if model.calibrationPending { return LP.text("正在发送回中命令或等待新的姿态样本。", "Sending the recenter command or waiting for fresh motion data.") }
        if !model.trackingArmed {
            return model.trackingStopReason ?? LP.text("已待命。点“校准并开始”启动跟随。", "Ready. Tap Calibrate & Start to begin tracking.")
        }
        if model.motionState != .tracking { return LP.text("已待命，正在等待 AirPods 头部姿态。", "Ready. Waiting for AirPods head motion.") }
        if !model.isTargetConnected { return LP.text("AirPods 已就绪，正在自动连接 Luna。", "AirPods are ready. Connecting to Luna.") }
        return LP.text("正在实时跟随。后台运行取决于音频会话和设备连接。", "Following your head in real time. Background operation depends on the audio session and device connection.")
    }

    private var primaryActionLabel: String {
        if model.calibrationPending { return LP.text("取消校准", "Cancel calibration") }
        return model.trackingArmed ? LP.text("暂停跟随", "Pause tracking") : LP.text("校准并开始", "Calibrate & Start")
    }

    private var statusGrid: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                statusCard(
                    title: "AirPods motion",
                    value: model.trackingStopReason != nil && model.motionState == .idle ? "Reading stopped" : model.motionState.label,
                    live: model.motionState == .tracking
                )
                statusCard(
                    title: model.controlTarget == .lunaDirect ? "Luna" : "Bridge",
                    value: targetStateLabel,
                    live: model.isTargetConnected
                )
            }
            HStack(spacing: 12) {
                statusCard(
                    title: LP.text("锁屏后台", "Background tracking"),
                    value: backgroundStatusLabel,
                    live: model.backgroundAudioActive
                )
                statusCard(
                    title: LP.text("安全限位", "Safety limits"),
                    value: limitStatusLabel,
                    live: !model.lunaMetrics.panLimitActive && !model.lunaMetrics.tiltLimitActive
                )
            }
            HStack(spacing: 12) {
                statusCard(
                    title: LP.text("姿态算法", "Motion control"),
                    value: LP.text("AirPods 原生轴 + 延迟预测", "AirPods axes + latency prediction"),
                    live: model.motionState == .tracking
                )
                statusCard(
                    title: LP.text("身体参考", "Body reference"),
                    value: model.bodyReferenceMode == .headOnly
                        ? LP.text("关闭：适合机身基本不转", "Off · best when the phone stays mostly still")
                        : model.bodyMotionState.label,
                    live: model.bodyReferenceReady
                )
            }
        }
    }

    private var targetStateLabel: String {
        switch model.controlTarget {
        case .lunaDirect: model.lunaState.label
        case .computerBridge: model.bridgeState.label
        }
    }

    private var backgroundStatusLabel: String {
        if let error = model.backgroundError { return LP.text("失败：\(error)", "Failed: \(error)") }
        if !model.backgroundTrackingEnabled { return LP.text("已关闭", "Off") }
        return model.backgroundAudioActive ? LP.text("实验保活运行中", "Background audio active") : LP.text("等待启动", "Waiting to start")
    }

    private var limitStatusLabel: String {
        if model.lunaMetrics.panLimitActive || model.lunaMetrics.tiltLimitActive {
            return LP.text("已触发并急停", "Limit reached · stopped")
        }
        return LP.text("软限位 + 8302", "Soft limit + 8302")
    }

    private var trackingStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(LP.text("头部目标", "Head pose"), systemImage: "viewfinder")
                    .font(.headline)
                Spacer()
                Text("\(model.sampleRateHz, specifier: "%.0f") Hz")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let inset = 18.0
                let width = max(1, geometry.size.width - inset * 2)
                let height = max(1, geometry.size.height - inset * 2)
                let x = inset + (model.pose.yawDeg + 120) / 240 * width
                let y = inset + (50 - model.pose.pitchDeg) / 105 * height

                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color.black.opacity(0.28))
                    Path { path in
                        path.move(to: CGPoint(x: geometry.size.width / 2, y: 0))
                        path.addLine(to: CGPoint(x: geometry.size.width / 2, y: geometry.size.height))
                        path.move(to: CGPoint(x: 0, y: geometry.size.height / 2))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height / 2))
                    }
                    .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 7]))
                    Circle()
                        .fill(Color.controlAccent)
                        .frame(width: 17, height: 17)
                        .shadow(color: Color.controlAccent.opacity(0.8), radius: 13)
                        .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                        .position(x: x, y: y)
                }
            }
            .frame(height: 220)

            HStack {
                angleReadout("YAW", model.pose.yawDeg)
                Spacer()
                angleReadout("PITCH", model.pose.pitchDeg)
                Spacer()
                VStack(alignment: .leading, spacing: 3) {
                    Text("RATE").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                    Text("\(model.pose.yawRateDegPerSecond, specifier: "%+.0f")°/s")
                        .font(.title3.monospacedDigit().weight(.semibold))
                }
            }
        }
        .cardStyle()
    }

    private var tuningPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(LP.text("跟随手感", "Tracking feel"), systemImage: "slider.horizontal.3")
                .font(.headline)
            Picker(LP.text("第一视角参考", "First-person reference"), selection: $model.bodyReferenceMode) {
                ForEach(BodyReferenceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(
                model.bodyReferenceMode == .phoneRelative
                    ? LP.text("胸前模式只从 AirPods 水平朝向中减去 iPhone 的身体转身，不混合两台设备的俯仰轴。手机姿态过期或固定角度明显改变会安全停止。校准和使用时请让手机贴身固定，顶部朝上。", "Chest-mounted mode subtracts iPhone body rotation from AirPods' horizontal heading without mixing pitch axes. Tracking stops if phone motion data expires or its mounting angle changes significantly. Secure the phone against your chest with its top facing up during calibration and use.")
                    : LP.text("单独跟随适合原地拍摄或机身朝向基本稳定；走动并转身时无法区分头部与身体转动。", "Head-only tracking works best when you stand still or keep the phone facing one direction. While walking and turning, head and body rotation cannot be distinguished.")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            VStack(spacing: 8) {
                HStack {
                    Text(LP.text("灵敏度", "Sensitivity"))
                    Spacer()
                    Text("\(model.sensitivity, specifier: "%.2f")×").monospacedDigit()
                }
                Slider(value: $model.sensitivity, in: 0.5...1.8, step: 0.05).tint(Color.controlAccent)
            }
            VStack(spacing: 8) {
                HStack {
                    Text(LP.text("动态平滑", "Dynamic smoothing"))
                    Spacer()
                    Text("\(model.smoothing, specifier: "%.3f")").monospacedDigit()
                }
                Slider(value: $model.smoothing, in: 0...0.08, step: 0.005).tint(Color.controlAccent)
            }
            VStack(spacing: 8) {
                HStack {
                    Text(LP.text("俯仰增益", "Pitch gain"))
                    Spacer()
                    Text("\(model.pitchSensitivity, specifier: "%.2f")×").monospacedDigit()
                }
                Slider(value: $model.pitchSensitivity, in: 0.8...2.8, step: 0.05).tint(Color.controlAccent)
            }
            Text(LP.text("静止时使用自适应死区；转头速度和角度误差连续映射到 0–70。控制器根据实时网络延迟预测目标，并优先发送最新姿态。", "Adaptive deadband reduces drift while your head is still. Head speed and angle map continuously to 0–70. The controller predicts using measured network latency and prioritizes the latest pose."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(LP.text("回到正前方稳定约 0.85 秒后，只有累计误差风险达到阈值才会物理回中；小幅观察不会反复打断取景。", "After you face forward steadily for about 0.85 seconds, the gimbal recenters only when accumulated drift risk exceeds its threshold. Small glances do not repeatedly interrupt framing."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(LP.text("反转水平轴", "Invert horizontal axis"), isOn: $model.invertYaw).tint(Color.controlAccent)
            Toggle(LP.text("反转俯仰轴", "Invert pitch axis"), isOn: $model.invertPitch).tint(Color.controlAccent)
        }
        .cardStyle()
    }

    private var automationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(LP.text("自动化", "Automation"), systemImage: "sparkles")
                .font(.headline)
            Toggle(LP.text("打开 App 自动连接并待命", "Connect and wait when app opens"), isOn: $model.autoStartEnabled).tint(Color.controlAccent)
            Toggle(LP.text("锁屏后台继续跟随（实验）", "Continue tracking in background (experimental)"), isOn: $model.backgroundTrackingEnabled).tint(Color.controlAccent)
            Toggle(LP.text("回到正前方后自动消漂", "Automatically correct drift when facing forward"), isOn: $model.automaticRecenteringEnabled).tint(Color.controlAccent)
            Text(LP.text("后台模式使用静音音频会话维持 Core Motion 与 Luna TCP；免费侧载可用，但受 iOS 调度影响，仍需真机锁屏长测。", "Background mode uses a silent audio session to keep Core Motion and Luna TCP active. It works with free sideloading, though iOS scheduling requires extended real-device lock-screen testing."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(LP.text("Luna 实体按键：协议中存在 KEY_PRESSED 通知线索；本版先记录原始事件，实测识别后再安全绑定开始/暂停与回中。", "Luna physical buttons: the protocol includes a KEY_PRESSED notification. This version logs raw events; button actions will be bound to start, pause, and recenter after real-device verification."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private var advancedPanel: some View {
        DisclosureGroup(LP.text("连接与协议诊断", "Connection and protocol diagnostics"), isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 14) {
                Picker(LP.text("控制目标", "Control target"), selection: $model.controlTarget) {
                    ForEach(ControlTarget.allCases) { target in
                        Text(target.label).tag(target)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    TextField(
                        model.controlTarget == .lunaDirect ? "Luna IP" : LP.text("电脑 IP", "Computer IP"),
                        text: model.controlTarget == .lunaDirect ? $model.lunaHost : $model.bridgeHost
                    )
                    .textInputAutocapitalization(.never)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.plain)
                    .padding(12)
                    .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                    TextField(
                        LP.text("端口", "Port"),
                        text: model.controlTarget == .lunaDirect ? $model.lunaPort : $model.bridgePort
                    )
                    .keyboardType(.numberPad)
                    .textFieldStyle(.plain)
                    .padding(12)
                    .frame(width: 92)
                    .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                }
                Text("Gimbal ACK timeouts \(model.lunaMetrics.gimbalAckTimeouts) · Automatic recoveries \(model.lunaMetrics.gimbalRecoveries) · Wi-Fi path checks \(model.lunaMetrics.pathChecks)")
                Text(LP.text("已确认命令：\(model.lunaMetrics.acknowledgedCommands) · 自动消漂：\(model.lunaMetrics.automaticRecenters) · 限位急停：\(model.lunaMetrics.limitStops)", "Confirmed commands: \(model.lunaMetrics.acknowledgedCommands) · Auto recenters: \(model.lunaMetrics.automaticRecenters) · Limit stops: \(model.lunaMetrics.limitStops)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(LP.text(
                    "动态死区 H \(decimal(model.lunaMetrics.adaptivePanDeadbandDeg, places: 1))° / V \(decimal(model.lunaMetrics.adaptiveTiltDeadbandDeg, places: 1))° · 意图 \(decimal(model.lunaMetrics.panIntentConfidence, places: 2))",
                    "Adaptive deadband H \(decimal(model.lunaMetrics.adaptivePanDeadbandDeg, places: 1))° / V \(decimal(model.lunaMetrics.adaptiveTiltDeadbandDeg, places: 1))° · intent \(decimal(model.lunaMetrics.panIntentConfidence, places: 2))"
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                Text(LP.text(
                    "RTT \(decimal(model.lunaMetrics.roundTripMilliseconds, places: 0)) ms · 指令 \(decimal(model.lunaMetrics.effectiveCommandRateHz, places: 1)) Hz · 前视 \(decimal(model.lunaMetrics.predictedLeadMilliseconds, places: 0)) ms · 风险 ±\(decimal(model.lunaMetrics.estimatedOpenLoopUncertaintyDeg, places: 1))°",
                    "RTT \(decimal(model.lunaMetrics.roundTripMilliseconds, places: 0)) ms · command rate \(decimal(model.lunaMetrics.effectiveCommandRateHz, places: 1)) Hz · lead \(decimal(model.lunaMetrics.predictedLeadMilliseconds, places: 0)) ms · uncertainty ±\(decimal(model.lunaMetrics.estimatedOpenLoopUncertaintyDeg, places: 1))°"
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                Text(LP.text("最后通知：\(model.lastLunaNotification)", "Last notification: \(model.lastLunaNotification)"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.top, 14)
        }
        .font(.headline)
        .cardStyle()
    }

    private func decimal(_ value: Double, places: Int) -> String {
        String(format: "%.*f", places, value)
    }

    private func angleReadout(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
            Text("\(value, specifier: "%+.1f")°")
                .font(.title3.monospacedDigit().weight(.semibold))
        }
    }

    private func statusCard(title: String, value: String, live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Circle().fill(live ? Color.controlAccent : Color.secondary).frame(width: 7, height: 7)
                Text(title).font(.caption.weight(.bold))
            }
            Text(value).font(.footnote).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
    }
}

private struct StatusDot: View {
    let isLive: Bool
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(isLive ? Color.controlAccent : Color.secondary).frame(width: 8, height: 8)

            Text(isLive ? "Live" : "Idle")
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(Color.white.opacity(0.06), in: Capsule())
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                Color.controlAccent.opacity(configuration.isPressed ? 0.75 : 1),
                in: RoundedRectangle(cornerRadius: 15)
            )
    }
}

private struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                Color.white.opacity(configuration.isPressed ? 0.12 : 0.07),
                in: RoundedRectangle(cornerRadius: 13)
            )
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.white.opacity(0.1)))
    }
}

extension View {
    func cardStyle() -> some View {
        padding(18)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.09)))
    }
}

private extension Color {
    static let controlAccent = Color(red: 0.63, green: 0.79, blue: 1)
}
