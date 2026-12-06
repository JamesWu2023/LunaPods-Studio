import AVFoundation
import Speech
import SwiftUI

struct ClipMotionView: View {
    @ObservedObject var studio: TravelStudio
    @ObservedObject var camera: TrackingViewModel
    let canPlay: Bool
    let play: ([ClipKeyframe]) -> Void
    let reference: ReferenceMovie?
    @State private var clipURL: URL?
    @State private var clipName = ""
    @State private var description = ""
    @State private var activeFrames: [ClipKeyframe]?
    @State private var planHistory: [[ClipKeyframe]] = []
    @State private var revisionPrompts: [String] = []
    @State private var presetName = ""
    @State private var presets: [NamedMove] = []
    @State private var working = false
    @AppStorage("allowMoveDirections") private var allowTextAPI = true
    @State private var showingReference = true
    @State private var clipDuration = 0.0
    @State private var startTime = 0.0
    @State private var message = ""
    @StateObject private var voice = ClipDescriptionVoice()
    @State private var workTask: Task<Void, Never>?
    @State private var workID = UUID()
    @State private var resumeStudioVoice = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase


    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if activeFrames != nil {
                        resultCard
                        confirmCard
                    }
                    if reference != nil && showingReference && activeFrames == nil { clipSection } else { revisionCard }
                    if working { ProgressView("Preparing preview…").frame(maxWidth: .infinity) }
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                }.padding(16)
            }
            .navigationTitle("Design a move")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LP.text("关闭", "Close")) { dismiss() }
                }
            }
            .onChange(of: voice.transcript) { text in if voice.listening, !text.isEmpty { description = text } }
            .onChange(of: voice.finalTranscript) { text in
                guard !text.isEmpty else { return }
                if TravelCommand.parse(text) == .stopMotion { studio.onCommand?(.stopMotion); return }
                description = text
                reviseMove(instruction: text)
            }
            .onChange(of: scenePhase) { phase in
                if phase != .active { voice.stop() }
            }
            .onAppear {
                if let reference { prepareClip(reference.url, name: reference.name) }
                presets = MovePresets.all()
                resumeStudioVoice = studio.listening
                if resumeStudioVoice { studio.stopVoice() }
                if let pending = studio.pendingMoveDirection, !pending.isEmpty {
                    studio.pendingMoveDirection = nil
                    description = pending
                    Task { await Task.yield(); reviseMove() }
                }
            }
            .onDisappear {
                workID = UUID()
                workTask?.cancel()
                voice.stop()
                if resumeStudioVoice, !studio.listening, scenePhase == .active {
                    studio.toggleVoice()
                    resumeStudioVoice = false
                }
            }
        }
    }

    private var clipSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reference movement").font(.headline)
            if clipDuration > 12 {
                Text(clipName).lineLimit(1)
                Text("Use five seconds starting at \(startTime, specifier: "%.1f") s").font(.subheadline)
                Slider(value: $startTime, in: 0...(clipDuration - 5), step: 0.1)
                Button("Preview this section", action: analyze).buttonStyle(.borderedProminent).disabled(working)
            }
            Text("The iPhone estimates the pan and tilt from the moving background.").font(.caption).foregroundStyle(.secondary)
        }.cardStyle()
    }

    private var resultCard: some View {
        let frames = activeFrames ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Move preview").font(.headline)
                Spacer()
            }
            ClipTrajectoryPreview(keyframes: frames)
                .frame(height: 210).background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
            Text(directionSummary(frames)).font(.subheadline)
            DisclosureGroup("Timing and zoom") {
                ZoomMoveEditor(frames: Binding(get: { activeFrames ?? [] }, set: { activeFrames = $0 }))
                MoveTimingPreview(frames: frames)
            }
        }.cardStyle()
    }

    private var revisionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(activeFrames == nil ? "How should the camera move?" : "Refine this move").font(.headline)
            if activeFrames == nil {
                Menu("Choose a move") {
                    ForEach(["Pan reveal", "Tilt reveal", "Slow zoom in", "Slow zoom out"], id: \.self) { words in
                        Button(words) { reviseMove(instruction: words) }
                    }
                    ForEach(presets) { preset in
                        Button(preset.name) { activeFrames = preset.frames; description = ""; message = "" }
                    }
                }.disabled(working)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $description).frame(minHeight: 76, maxHeight: 120)
                    .scrollContentBackground(.hidden)
                if description.isEmpty {
                    Text(LP.text("例如：先慢慢向右摇，再轻轻上仰。", "For example: pan slowly right, then tilt up a little."))
                        .foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.vertical, 8).allowsHitTesting(false)
                }
            }.background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button {
                    studio.stopVoice()
                    voice.toggle(locale: LP.inputSpeechTag)
                } label: {
                    Label(voice.listening ? LP.text("停止听写", "Stop dictation") : LP.text("用 AirPods 说", "Speak with AirPods"),
                          systemImage: voice.listening ? "mic.slash" : "mic")
                }.buttonStyle(.bordered).disabled(working)
                Spacer()
                Button(action: { reviseMove() }) {
                    Label((activeFrames == nil ? "Preview move" : "Update preview"), systemImage: "sparkles")
                }.buttonStyle(.borderedProminent)
                    .disabled(description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
            }
            if !voice.message.isEmpty { Text(voice.message).font(.caption).foregroundStyle(.secondary) }
            if let last = revisionPrompts.last { Text(last).font(.footnote).foregroundStyle(.secondary) }
            if !planHistory.isEmpty {
                Button("Undo last revision") {
                    activeFrames = planHistory.popLast()
                    if !revisionPrompts.isEmpty { revisionPrompts.removeLast() }
                }.disabled(working)
            }
            if activeFrames != nil {
                DisclosureGroup("Save for another shoot") {
                    TextField("Move name", text: $presetName).textFieldStyle(.roundedBorder)
                    Button("Save move", action: savePreset).disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                }
                Button("Start a new move") {
                    activeFrames = nil; showingReference = false
                    planHistory.removeAll(); revisionPrompts.removeAll(); description = ""; message = ""; presetName = ""
                    clipURL = nil; clipDuration = 0
                }.disabled(working)
            }
            DisclosureGroup("Assistant settings") {
                Toggle("Use online interpretation for new descriptions", isOn: $allowTextAPI)
                if allowTextAPI { CreativeServicePicker(studio: studio) }
            }.font(.subheadline)
        }.cardStyle()
    }

    private var confirmCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !canPlay {
                Text(LP.text("连接 Luna 并打开实时取景后才能回放。", "Connect Luna and open live view before playback."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                guard canPlay, let activeFrames else { return }
                voice.stop()
                play(activeFrames)
            } label: {
                Label("Play on Luna", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }.buttonStyle(.borderedProminent).disabled(!canPlay || !hasValidActiveMove || working)
        }.cardStyle()
    }

    private func prepareClip(_ url: URL, name: String) {
        clipURL = url; clipName = name; clipDuration = 0; startTime = 0
        activeFrames = nil; planHistory.removeAll(); revisionPrompts.removeAll()
        workID = UUID()
        let id = workID
        working = true; message = ""
        workTask = Task {
            do {
                let time = try await AVURLAsset(url: url).load(.duration)
                guard !Task.isCancelled, id == workID else { return }
                guard time.seconds.isFinite, time.seconds >= 2 else { throw ClipMotionError.tooShort }
                clipDuration = time.seconds; working = false
                if clipDuration <= 12 { analyze() }
            } catch {
                if id == workID { working = false; message = importError(error) }
            }
        }
    }

    private func analyze() {
        guard let clipURL, !working else { return }
        workID = UUID()
        let operationID = workID
        voice.stop(); working = true; activeFrames = nil; message = ""
        workTask = Task {
            defer { if workID == operationID { working = false } }
            do {
                let analysis = try await ClipMotionCache.shared.analyze(url: clipURL, start: startTime, length: clipDuration > 12 ? 5 : nil)
                guard !Task.isCancelled, workID == operationID else { return }
                activeFrames = analysis.result.keyframes
                if analysis.reused {
                    message = LP.text("已载入这段视频上次的运镜分析。", "Reused the previous motion analysis for this clip.")
                }
            } catch { if !Task.isCancelled, workID == operationID { message = error.localizedDescription } }
        }
    }

    private var hasValidActiveMove: Bool {
        guard let activeFrames else { return false }
        return FilmMoveDirector.valid(activeFrames)
    }

    private func reviseMove(instruction: String? = nil) {
        let words = (instruction ?? description).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !working else { return }
        workID = UUID()
        let operationID = workID
        voice.stop(); working = true; message = ""
        let previous = activeFrames ?? []
        workTask = Task {
            defer { if workID == operationID { working = false } }
            do {
                let frames = try await FilmMoveDirector.revise(words, previous: previous,
                                                               history: Array(revisionPrompts.suffix(4)),
                                                               key: allowTextAPI ? studio.creativeKey : "",
                                                               provider: allowTextAPI && studio.creativeReady ? studio.creativeProvider : nil)
                guard !Task.isCancelled, workID == operationID else { return }
                guard FilmMoveDirector.valid(frames) else { throw ClipMotionError.invalidPlan }
                if !previous.isEmpty { planHistory.append(previous); if planHistory.count > 8 { planHistory.removeFirst() } }
                activeFrames = frames
                description = ""
                revisionPrompts.append(words)
                if revisionPrompts.count > 8 { revisionPrompts.removeFirst() }
            } catch {
                if !Task.isCancelled, workID == operationID { message = error.localizedDescription }
            }
        }
    }

    private func savePreset() {
        guard let activeFrames else { return }
        do {
            try MovePresets.save(name: presetName, frames: activeFrames)
            presets = MovePresets.all()
            message = LP.text("运镜已保存。", "Move saved.")
        } catch { message = error.localizedDescription }
    }

    private func directionText(yaw: Int, pitch: Int) -> String {
        var directions = [String]()
        if yaw > 0 { directions.append(LP.text("向右摇", "pan right")) }
        if yaw < 0 { directions.append(LP.text("向左摇", "pan left")) }
        if pitch > 0 { directions.append(LP.text("上仰", "tilt up")) }
        if pitch < 0 { directions.append(LP.text("下俯", "tilt down")) }
        return directions.joined(separator: LP.text("，", ", "))
    }

    private func directionSummary(_ frames: [ClipKeyframe]) -> String {
        guard let first = frames.first, let last = frames.last else { return LP.text("无轨迹", "No path") }
        var description = directionText(yaw: abs(last.yaw - first.yaw) < 0.8 ? 0 : (last.yaw > first.yaw ? 1 : -1),
                                         pitch: abs(last.pitch - first.pitch) < 0.8 ? 0 : (last.pitch > first.pitch ? 1 : -1))
        if abs((last.zoom ?? 1) - (first.zoom ?? 1)) >= 0.1 {
            let zoom = LP.text("变焦 \(String(format: "%.1f", first.zoom ?? 1))×→\(String(format: "%.1f", last.zoom ?? 1))×",
                               "Zoom \(String(format: "%.1f", first.zoom ?? 1))x→\(String(format: "%.1f", last.zoom ?? 1))x")
            description = description.isEmpty ? zoom : description + LP.text(" · ", " · ") + zoom
        }
        if description.isEmpty { description = LP.text("轻微或混合运镜", "Small or mixed move") }
        return LP.text("估计方向：\(description)", "Estimated direction: \(description)")
    }

    private func importError(_ error: Error) -> String {
        if let clip = error as? ClipMotionError { return clip.localizedDescription }
        return LP.text("无法导入这段视频，请选择本机图库中的普通视频。", "Could not import that clip. Choose a standard video from the local Photos library.")
    }
}

private struct ClipTrajectoryPreview: View {
    let keyframes: [ClipKeyframe]

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 24
            let rect = CGRect(x: inset, y: inset, width: max(1, size.width - inset * 2), height: max(1, size.height - inset * 2))
            var axes = Path()
            axes.move(to: CGPoint(x: rect.minX, y: rect.midY)); axes.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            axes.move(to: CGPoint(x: rect.midX, y: rect.minY)); axes.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            context.stroke(axes, with: .color(.white.opacity(0.20)), lineWidth: 1)
            let maxYaw = max(6, keyframes.map { abs($0.yaw) }.max() ?? 6)
            let maxPitch = max(6, keyframes.map { abs($0.pitch) }.max() ?? 6)
            var path = Path()
            for (index, frame) in keyframes.enumerated() {
                let x = rect.midX + CGFloat(frame.yaw / maxYaw) * rect.width * 0.46
                let y = rect.midY - CGFloat(frame.pitch / maxPitch) * rect.height * 0.46
                let point = CGPoint(x: x, y: y)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            if let first = keyframes.first, let last = keyframes.last {
                let start = point(first, rect: rect, maxYaw: maxYaw, maxPitch: maxPitch)
                let end = point(last, rect: rect, maxYaw: maxYaw, maxPitch: maxPitch)
                context.fill(Path(ellipseIn: CGRect(x: start.x - 4, y: start.y - 4, width: 8, height: 8)), with: .color(.green))
                context.fill(Path(ellipseIn: CGRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10)), with: .color(.orange))
            }
            context.draw(Text(LP.text("左", "Left")).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: rect.minX + 12, y: rect.midY + 12))
            context.draw(Text(LP.text("右", "Right")).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: rect.maxX - 12, y: rect.midY + 12))
            context.draw(Text(LP.text("上", "Up")).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: rect.midX + 12, y: rect.minY + 8))
            context.draw(Text(LP.text("下", "Down")).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: rect.midX + 12, y: rect.maxY - 8))
        }.accessibilityLabel(LP.text("二维运镜轨迹图，横轴为左右摇摄，纵轴为上下俯仰。", "2D move path. Horizontal is pan; vertical is tilt."))
    }

    private func point(_ frame: ClipKeyframe, rect: CGRect, maxYaw: Double, maxPitch: Double) -> CGPoint {
        CGPoint(x: rect.midX + CGFloat(frame.yaw / maxYaw) * rect.width * 0.46,
                y: rect.midY - CGFloat(frame.pitch / maxPitch) * rect.height * 0.46)
    }
}

@MainActor
private final class ClipDescriptionVoice: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var transcript = ""
    @Published private(set) var finalTranscript = ""
    @Published var message = ""
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var sessionID: UUID?
    private var ownsAudioSession = false

    func toggle(locale: String) {
        if sessionID != nil { stop(); return }
        let id = UUID()
        sessionID = id
        listening = true
        transcript = ""; finalTranscript = ""; message = ""
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.sessionID == id else { return }
                guard status == .authorized else {
                    self.message = ClipMotionError.noSpeechPermission.localizedDescription
                    self.stop()
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard self.sessionID == id else { return }
                        guard granted else {
                            self.message = ClipMotionError.noSpeechPermission.localizedDescription
                            self.stop()
                            return
                        }
                        self.start(locale: locale, id: id)
                    }
                }
            }
        }
    }

    func stop() {
        let shouldDeactivate = ownsAudioSession
        sessionID = nil
        listening = false
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio(); request = nil
        task?.cancel(); task = nil; recognizer = nil
        ownsAudioSession = false
        if shouldDeactivate {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func start(locale: String, id: UUID) {
        guard sessionID == id else { return }
        guard let speech = SFSpeechRecognizer(locale: Locale(identifier: locale)), speech.isAvailable else {
            message = ClipMotionError.speechUnavailable.localizedDescription; stop(); return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetooth, .duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            ownsAudioSession = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            self.request = request
            recognizer = speech
            task = speech.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self, self.sessionID == id else { return }
                    if let result {
                        self.transcript = String(result.bestTranscription.formattedString.prefix(240))
                        if result.isFinal {
                            self.finalTranscript = self.transcript
                            self.stop()
                        }
                    }
                    if error != nil { self.message = LP.text("语音识别已结束。", "Voice dictation ended."); self.stop() }
                }
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in request?.append(buffer) }
            tapInstalled = true
            engine.prepare()
            try engine.start()
            listening = true
        } catch {
            message = ClipMotionError.speechUnavailable.localizedDescription
            stop()
        }
    }
}
