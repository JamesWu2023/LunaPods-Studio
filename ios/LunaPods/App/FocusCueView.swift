import SwiftUI

struct FocusCueView: View {
    @ObservedObject var model: TrackingViewModel
    @ObservedObject var preview: LunaPreviewRenderer
    @ObservedObject var studio: TravelStudio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var stream: UUID?
    @State private var points: [String:CGPoint] = [:]
    @State private var target = "A"
    @State private var plan = [FocusCue(time: 0, target: "A"), FocusCue(time: 3, target: "B")]
    @AppStorage("savedFocusTimings.v1") private var presetData = Data()
    @State private var presetName = ""
    @State private var previous: [FocusCue]?
    @State private var selectedCue = 1
    @State private var words = ""
    @State private var status = ""
    @State private var online = false
    @State private var running = false
    @State private var task: Task<Void,Never>?
    @State private var token = UUID()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                            .overlay { GeometryReader { geo in
                                ZStack {
                                    Color.clear.contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { event in
                                        guard !running, geo.size.width > 0, geo.size.height > 0 else { return }
                                        points[target] = CGPoint(x: event.location.x / geo.size.width, y: event.location.y / geo.size.height)
                                        if target == "A" { target = "B" }
                                    })
                                    ForEach(["A","B"], id: \.self) { key in
                                        if let p = points[key] {
                                            Text(key).bold().foregroundStyle(.white).padding(4).background(.black.opacity(0.8), in: Circle())
                                                .position(x: p.x*geo.size.width, y: p.y*geo.size.height).allowsHitTesting(false)
                                        }
                                    }
                                }
                            } }
                    }
                    Picker(LP.text("点选主体", "Tap to set focus point"), selection: $target) {
                        Text("A").tag("A"); Text("B").tag("B")
                    }.pickerStyle(.segmented).disabled(running)
                    Button(LP.text("重新取景并选点", "Refresh frame and pick points")) { Task { await snapshot() } }.disabled(running)
                } footer: { Text(LP.text("在固定构图里先点 A，再点 B。相机或主体移动后请重新选点。", "Tap A and B in a fixed composition. Pick fresh points when the camera or subjects move.")) }
                Section {
                    timeline
                    TextField(LP.text("第三秒切到 B，第六秒回到 A", "Switch to B at 3 seconds, back to A at 6 seconds"), text: $words)
                    Toggle(LP.text("在线编排", "Use model for timing"), isOn: $online)
                    if online { CreativeServicePicker(studio: studio) }
                    Button(LP.text("更新对焦时间", "Update focus timing")) { revise(words) }
                        .disabled(running || words.isEmpty || (online && !studio.creativeReady))
                    Button { studio.toggleVoice() } label: { Label(studio.listening ? LP.text("停止聆听", "Stop listening") : LP.text("用语音修改", "Edit by voice"), systemImage: "mic") }
                } footer: { Text(LP.text("相机接受的是对焦区域。实际清晰度与拉焦速度由自动对焦决定。", "The camera accepts autofocus regions. Its autofocus determines the focus transition speed and final sharpness.")) }
                presets
                if running {
                    Button(LP.text("停止对焦序列", "Stop focus sequence"), role: .destructive) { stop() }
                } else {
                    Button(LP.text("运行 A/B 对焦", "Run A/B focus cues")) { play() }
                        .disabled(points.count != 2 || !preview.live || !FocusCue.valid(plan))
                }
                if !status.isEmpty { Text(status).font(.footnote) }
            }
            .navigationTitle(LP.text("A/B 对焦", "A/B focus cues")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("完成", "Done")) { dismiss() } } }
        }
        .task { studio.focusDirection = { text in words = text; revise(text) }; await snapshot() }
        .task(id: running) {
            guard running, let stream else { return }
            while !Task.isCancelled, running, preview.live, preview.id == stream {
                if let bytes = try? await preview.capture(maxDimension: 640, wholeFrame: true),
                   !Task.isCancelled, let frame = UIImage(data: bytes) { image = frame }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
        .onDisappear { stop(); studio.focusDirection = nil }
        .onChange(of: preview.live) { live in if !live { stop(); image = nil; points = [:] } }
        .onChange(of: scenePhase) { phase in if phase != .active { stop() } }
        .preferredColorScheme(.dark)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(plan.map { String(format: "%.1fs %@", $0.time, $0.target) }.joined(separator: "   →   "))
                .font(.subheadline.monospacedDigit())
            if plan.indices.contains(selectedCue), selectedCue > 0 {
                let lower = plan[selectedCue - 1].time + 0.6
                let upper = selectedCue + 1 < plan.count ? plan[selectedCue + 1].time - 0.6 : 20
                if plan.count > 2 {
                    Picker(LP.text("调整哪个切点", "Switch to edit"), selection: $selectedCue) {
                        ForEach(1..<plan.count, id: \.self) { i in Text("\(i) · \(plan[i].target)").tag(i) }
                    }.pickerStyle(.segmented)
                }
                if upper - lower > 0.09 {
                    Slider(value: Binding(get: { min(upper,max(lower,plan[selectedCue].time)) }, set: { value in
                        guard plan.indices.contains(selectedCue) else { return }
                        plan[selectedCue] = FocusCue(time: value, target: plan[selectedCue].target)
                    }), in: lower...upper, step: 0.1, onEditingChanged: { editing in if editing { stop(); previous = plan } })
                    .accessibilityLabel(LP.text("调整切焦时刻", "Focus switch time"))
                }
            }
            if let previous {
                Button(LP.text("撤销上次修改", "Undo last edit")) {
                    plan = previous; self.previous = nil; selectedCue = min(selectedCue, plan.count - 1)
                }
            }
        }.disabled(running)
    }

    private var presets: some View {
        Section(LP.text("保存对焦节奏", "Saved focus timing")) {
            TextField(LP.text("给这段节奏取名", "Name this timing"), text: $presetName)
            Button(LP.text("保存时间线", "Save timing")) {
                let name = String(presetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
                var presets = FocusPreset.load(presetData).filter { $0.name != name }
                presets.insert(FocusPreset(name: name, cues: plan), at: 0)
                if let data = try? JSONEncoder().encode(Array(presets.prefix(32))) { presetData = data }
            }.disabled(!FocusCue.valid(plan) || presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let items = FocusPreset.load(presetData)
            if !items.isEmpty {
                Menu(LP.text("使用已存节奏", "Load saved timing")) {
                    ForEach(items) { item in
                        Button(item.name) {
                            stop(); previous = plan; plan = item.cues; presetName = item.name; selectedCue = 1
                        }
                    }
                }
            }
        }.disabled(running)
    }

    @MainActor private func snapshot() async {
        guard !running else { return }
        let id = preview.id
        do {
            let bytes = try await preview.capture(maxDimension: 960, wholeFrame: true)
            guard !Task.isCancelled, preview.id == id, let captured = UIImage(data: bytes) else { return }
            image = captured; stream = id; points = [:]; target = "A"; status = ""
        } catch { status = error.localizedDescription }
    }
    private func stop() {
        token = UUID(); task?.cancel(); task = nil
        if running { status = LP.text("对焦序列已停止", "Focus sequence stopped") }
        running = false
    }
    private func revise(_ text: String) {
        guard !running else { return }
        if online && !studio.creativeReady {
            status = (studio.creativeProvider == .codex ? TravelError.serviceUnavailable : TravelError.key).localizedDescription
            return
        }
        stop(); let id = token
        task = Task { @MainActor in
            do {
                let next = try await FocusCue.plan(text, current: plan, provider: online ? studio.creativeProvider : nil, key: studio.creativeKey)
                guard !Task.isCancelled, token == id else { return }
                previous = plan; plan = next; selectedCue = min(selectedCue, next.count - 1); status = LP.text("时间线已更新", "Timing updated")
            } catch {
                guard token == id else { return }
                status = error is FilmMoveDirector.Issue ? LP.text("请指定切换时刻，例如“第三秒切到 B”。", "Specify a switch time, such as ‘switch to B at 3 seconds’.") : error.localizedDescription
            }
        }
    }
    private func play() {
        stop()
        guard let stream, preview.id == stream, points.count == 2, FocusCue.valid(plan) else { return }
        let cues = plan, marks = points, id = token
        running = true
        task = Task { @MainActor in
            defer { if token == id { running = false } }
            do {
                var start = ProcessInfo.processInfo.systemUptime
                var bank: UInt64?
                for cue in cues {
                    let wait = start + cue.time - ProcessInfo.processInfo.systemUptime
                    if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    try Task.checkCancellation()
                    guard scenePhase == .active, preview.live, preview.id == stream, model.lunaState == .connected,
                          !model.trackingArmed, !model.shot.running, let p = marks[cue.target] else { throw URLError(.cancelled) }
                    let modes = try await model.cardRequest(8, LunaFilterProtocol.getModeAndResolutionRequest())
                    try Task.checkCancellation()
                    guard let current = LunaFilterProtocol.functionMode(from: modes), bank == nil || current == bank,
                          let body = FocusCue.trigger(x: p.x, y: p.y, bank: current), preview.id == stream, preview.live,
                          cue.time == 0 || ProcessInfo.processInfo.systemUptime - start - cue.time < 0.7 else { throw URLError(.timedOut) }
                    bank = current
                    if cue.time == 0 { start = ProcessInfo.processInfo.systemUptime }
                    let reply = try await model.cardRequest(9, body)
                    try Task.checkCancellation()
                    guard LunaFilterProtocol.successfulTypes(from: reply).contains(94) else { throw URLError(.badServerResponse) }
                    status = LP.text("相机已接受 \(cue.target) 区域对焦请求", "Camera accepted the focus region for \(cue.target)")
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch { if token == id { status = LP.text("未能按时确认对焦请求，后续切换已停止。", "Focus request unconfirmed or delayed. Remaining cues stopped.") } }
        }
    }
}

