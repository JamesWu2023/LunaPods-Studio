import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

enum AcousticIntent: String, CaseIterable, Decodable {
    case nearby, left, center, right, color, outline, explain, stop

    var phrases: [String] {
        switch self {
        case .nearby: return ["nearby", "what is nearby", "what's nearby", "listen nearby", "closest object", "听附近", "附近", "听周围", "听最近一处", "听最近的", "附近有什么", "周围有什么"]
        case .left: return ["left", "listen left", "what is on the left", "what's on my left", "听左边", "左边", "左侧", "左边有什么", "听左侧", "听左边的"]
        case .center: return ["ahead", "in front", "listen ahead", "what is in front", "center", "听前面", "前面", "正前方", "前面有什么", "中间", "听中间"]
        case .right: return ["right", "listen right", "what is on the right", "what's on my right", "听右边", "右边", "右侧", "右边有什么", "听右侧", "听右边的"]
        case .color: return ["color", "what color", "listen for color", "听颜色", "颜色", "什么颜色", "它是什么颜色", "这是什么颜色"]
        case .outline: return ["outline", "shape", "listen for the outline", "what shape", "听轮廓", "轮廓", "听形状", "什么形状", "它是什么形状", "这是什么形状"]
        case .explain: return ["explain", "explain that", "describe it", "what does that mean", "解释一下", "解释", "再解释一下", "说明一下", "这是什么意思", "用语言描述"]
        case .stop: return ["stop", "pause", "stop scanning", "stop playback", "be quiet", "停止", "暂停", "别播了", "停止扫描", "停下", "停止播放"]
        }
    }

    static func parse(_ text: String) -> Self? {
        func normalized(_ value: String) -> String {
            value.lowercased().components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).joined()
        }
        var phrase = normalized(text)
        for prefix in ["please", "could you", "can you", "listen to", "请帮我", "帮我", "我想", "请"].map(normalized) where phrase.hasPrefix(prefix) {
            phrase.removeFirst(prefix.count)
            break
        }
        for suffix in ["please", "for me", "可以吗", "好吗", "吧"].map(normalized) where phrase.hasSuffix(suffix) {
            phrase.removeLast(suffix.count)
            break
        }
        return allCases.first { intent in intent.phrases.contains(where: { normalized($0) == phrase }) }
    }
}

enum AcousticIntentAPI {
    enum Failure: LocalizedError {
        case invalid, unknown
        var errorDescription: String? {
            switch self {
            case .invalid: return LP.text("无法读取在线指令，请用简短指令再试。", "Could not read that online command. Try a short phrase.")
            case .unknown: return LP.text("未匹配到指令。可以说“听左边”或“听颜色”。", "Command not recognized. Try “listen left” or “color”.")
            }
        }
    }

    static func instruction() -> String {
        LP.english ? "Classify the sentence as one acoustic map action. nearby selects the closest target; left, center, and right select a direction; color plays the color cue; outline plays the shape cue; explain describes the selected target; stop halts scanning. If the request asks for a route or safety judgement, cannot be matched, contains negation, or includes multiple intents, return unknown. Return a JSON object with one intent field." : "将句子分类为一种声学地图操作。nearby 听最近一处，left/center/right 听对应方向，color 听颜色，outline 听形状或轮廓，explain 解释刚听到的目标，stop 停止扫描。如果询问路线或安全判断、无法匹配、包含否定或多个意图，返回 unknown。仅返回含 intent 字段的 JSON 对象。"
    }

    static var schema: [String: Any] {
        ["type": "OBJECT", "required": ["intent"],
         "properties": ["intent": ["type": "STRING", "enum": AcousticIntent.allCases.map(\.rawValue) + ["unknown"]]]]
    }

    static func decode(_ data: Data) throws -> AcousticIntent {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String], object.count == 1,
              let token = object["intent"] else { throw Failure.invalid }
        guard let intent = AcousticIntent(rawValue: token) else { throw Failure.unknown }
        return intent
    }

    static func classify(_ text: String, provider: CreativeProvider, key: String) async throws -> AcousticIntent {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.count <= 160, provider == .codex || !key.isEmpty else { throw Failure.invalid }
        let data = try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction(),
            text: command, name: "acoustic_command", schema: schema)
        return try decode(data)
    }
}

@MainActor
final class AcousticMapVoice: ObservableObject {
    enum Phase { case idle, requesting, listening, finishing, online }
    @Published private(set) var phase = Phase.idle
    @Published var text = ""
    @Published private(set) var status = LP.text("可以说“听附近”“听左边”或“听颜色”。", "Say “nearby”, “listen left”, or “color”.")
    @Published private(set) var inputName = ""
    @Published private var nextCloudRequest: (provider: CreativeProvider, key: String)?
    var autoSendArmed: Bool { nextCloudRequest != nil }
    var onIntent: ((AcousticIntent) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onReady: ((String) -> Void)?
    var recognizesLocalLook: ((String) -> Bool)?
    var onPartialTranscript: ((String) -> Void)?
    var keepSessionBetweenPhrases = false
    var headsetConversation: Bool {
        session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP } &&
        session.currentRoute.outputs.contains { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }
    }
    var onListeningFailure: ((String) -> Void)?
    private(set) var lastSpeechEnd: TimeInterval?
    var vocabulary: [String]?
    var needsVoiceConfirmation: ((String) -> Bool)?
    var onUncertainPhrase: ((String?) -> Void)?
    var workstationSpeechTarget: (() -> LocalVisionClient.Target?)?
    var acceptsTranscript: ((String) -> Bool)?
    var permitsWorkstationUpload: ((TimeInterval?) -> Bool)?
    var currentSpeechBeganAt: TimeInterval? { workstationAudio?.speechBeganAt ?? bilingual?.speechBeganAt }
    private(set) var lastPhraseBeganAt: TimeInterval?
    private(set) var lastHeardLanguage = ConversationLanguage(rawValue: UserDefaults.standard.string(forKey: "lastTravelSpeechLocale") ?? "") ?? ((Locale.preferredLanguages.first ?? "en").hasPrefix("zh") ? .mandarin : .english)
    private var bilingual: BilingualRecognition?
    private var workstationAudio: VoicePhraseAudio?
    private var speechTarget: LocalVisionClient.Target?
    private var fixedLanguage: ConversationLanguage? {
        UserDefaults.standard.string(forKey: LP.conversationModeKey).flatMap(ConversationLanguage.init(rawValue:))
    }

    private let session = AVAudioSession.sharedInstance()
    private var recognizer: SFSpeechRecognizer? { SFSpeechRecognizer(locale: Locale(identifier: LP.inputSpeechTag)) }
    private let classify: (String, CreativeProvider, String) async throws -> AcousticIntent
    private var engine: AVAudioEngine?
    private var tapInstalled = false
    private var ownsSession = false
    private var inputUID: String?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var generation = UUID()
    private var observers: [NSObjectProtocol] = []

    init(classify: @escaping (String, CreativeProvider, String) async throws -> AcousticIntent = {
        try await AcousticIntentAPI.classify($0, provider: $1, key: $2)
    }) {
        self.classify = classify
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.handleAudioChange(note) }
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func start() {
        guard phase == .idle else { return }
        lastPhraseBeganAt = nil
        generation = UUID()
        let id = generation
        phase = .requesting
        status = LP.text("正在准备本机语音识别。", "Preparing on-device speech recognition.")
        text = ""
        operation = Task { [weak self] in
            guard let self else { return }
            let target = self.workstationSpeechTarget?()
            if target == nil {
                let authorized: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
                guard self.generation == id else { return }
                guard authorized == .authorized else {
                    self.fail(LP.text("需要语音识别权限。可在设置中开启，或输入指令。", "Speech recognition permission is required. Enable it in Settings or type a command.")); return
                }
            }
            let allowed: Bool = await withCheckedContinuation { continuation in
                self.session.requestRecordPermission { continuation.resume(returning: $0) }
            }
            guard self.generation == id else { return }
            guard allowed else { self.fail(LP.text("需要麦克风权限。可在设置中开启，或输入指令。", "Microphone permission is required. Enable it in Settings or type a command.")); return }
            // System permission sheets briefly make the app inactive.
            for _ in 0..<15 where UIApplication.shared.applicationState == .inactive {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard self.generation == id else { return }
            }
            guard UIApplication.shared.applicationState == .active else { self.fail(LP.text("回到应用后可再次录入。", "Return to the app to try again.")); return }
            let candidate = target == nil ? self.recognizer : nil
            guard target != nil || self.onTranscript != nil || (candidate?.isAvailable == true && candidate?.supportsOnDeviceRecognition == true) else {
                self.fail("On-device speech recognition is unavailable for this language."); return
            }
            do { try self.record(candidate, target: target, id: id) }
            catch VoiceFailure.languages { self.fail("No English or Mandarin on-device recognizer is available. Check Speech Recognition in iPhone Settings.") }
            catch { self.fail(LP.text("麦克风未就绪，可重试或输入指令。", "Microphone is unavailable. Retry or type a command.")) }
        }
    }

    private func record(_ recognizer: SFSpeechRecognizer?, target: LocalVisionClient.Target?, id: UUID) throws {
        let oldBluetooth = session.currentRoute.outputs.first {
            [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE].contains($0.portType)
        }
        let options: AVAudioSession.CategoryOptions = [.allowBluetooth, .defaultToSpeaker, .mixWithOthers]
        if !ownsSession || session.category != .playAndRecord || session.mode != .default ||
            !session.categoryOptions.contains(options) {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try session.setActive(true)
            ownsSession = true
        }
        if let previous = oldBluetooth,
           let hfp = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP && $0.portName == previous.portName }),
           session.currentRoute.inputs.first?.uid != hfp.uid, session.preferredInput?.uid != hfp.uid {
            try session.setPreferredInput(hfp)
        }
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let input = session.currentRoute.inputs.first else { throw VoiceFailure.noInput }
        inputName = input.portName
        inputUID = input.uid
        if let target {
            lastSpeechEnd = nil
            let audio = VoicePhraseAudio()
            speechTarget = target; workstationAudio = audio
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak self] buffer, _ in
                if audio.append(buffer) {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.finish()
                    }
                }
            }
            tapInstalled = true
        } else if onTranscript != nil {
            lastSpeechEnd = nil
            let fixed = fixedLanguage
            guard let turn = BilingualRecognition(first: fixed ?? lastHeardLanguage, fixed: fixed != nil, vocabulary: vocabulary ?? [],
                needsConfirmation: needsVoiceConfirmation ?? { _ in true }, localLook: recognizesLocalLook ?? { _ in false },
                acceptsTranscript: acceptsTranscript ?? { _ in true },
                onEndpoint:{ [weak self] in
                    guard let self, self.generation == id else { return }
                    self.phase = .finishing; self.releaseInput(); self.deadline?.cancel()
                }, partial:{ [weak self] in self?.onPartialTranscript?($0) },
                finish:{ [weak self] phrase, end, draft in
                    guard let self, self.generation == id else { return }
                    self.lastSpeechEnd = end
                    if let phrase {
                        if LunaWakeGate.request(afterAddressIn: phrase.text) != "" {
                            self.lastHeardLanguage = phrase.language
                            UserDefaults.standard.set(phrase.language.rawValue, forKey: "lastTravelSpeechLocale")
                        }
                        self.text = String(phrase.text.prefix(240))
                        self.submitFinalTranscript()
                    } else {
                        self.text = String((draft ?? "").prefix(240))
                        self.cancel()
                        self.onUncertainPhrase?(draft)
                    }
                }) else { throw VoiceFailure.languages }
            bilingual = turn; turn.install(node, format:format); tapInstalled = true
        } else if let recognizer {
        let speech = SFSpeechAudioBufferRecognitionRequest()
        speech.requiresOnDeviceRecognition = true
        speech.shouldReportPartialResults = true
        speech.taskHint = .search
        speech.contextualStrings = vocabulary ?? AcousticIntent.allCases.compactMap { $0.phrases.first }
        request = speech
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in speech.append(buffer) }
        tapInstalled = true
        let recordingStart = ProcessInfo.processInfo.systemUptime
        lastSpeechEnd = nil
        recognition = recognizer.recognitionTask(with: speech) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let segment = result?.bestTranscription.segments.last
            let endOffset = segment.flatMap { $0.duration > 0 ? $0.timestamp + $0.duration : nil }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if let transcript, !transcript.isEmpty, self.text != transcript {
                    self.text = String(transcript.prefix(160))
                }
                if final {
                    if let endOffset { self.lastSpeechEnd = min(ProcessInfo.processInfo.systemUptime, recordingStart + endOffset) }
                    self.submitFinalTranscript()
                }
                else if error != nil { self.fail(LP.text("本机转写已中断，可编辑文字后再执行。", "On-device transcription stopped. Edit the text and run it again.")) }
            }
        }
        } else { throw VoiceFailure.languages }
        engine.prepare()
        try engine.start()
        phase = .listening
        onReady?(inputName)
        status = LP.text("正在听，最长六秒。", "Listening for up to six seconds.")
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.onTranscript == nil ? 6_000_000_000 : 45_000_000_000)
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.finish()
        }
    }

    func finish() {
        guard phase == .listening else { return }
        if let audio = workstationAudio, let speechTarget {
            finishWorkstationSpeech(audio, target: speechTarget)
            return
        }
        if let bilingual { bilingual.endInput(); return }
        phase = .finishing
        status = LP.text("录音已结束，正在完成本机转写。", "Recording finished. Completing on-device transcription.")
        releaseInput()
        request?.endAudio()
        deadline?.cancel()
        let id = generation
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.fail(LP.text("转写未完成，可编辑文字后再执行。", "Transcription did not finish. Edit the text and run it again."))
        }
    }

    private func finishWorkstationSpeech(_ audio: VoicePhraseAudio, target: LocalVisionClient.Target) {
        phase = .finishing
        releaseInput(); deadline?.cancel()
        let id = generation
        operation = Task { [weak self, audio] in
            let (pcm, end) = await Task.detached(priority: .userInitiated) {
                let (buffers, end) = audio.snapshot()
                guard let first = buffers.first, let encoder = PCM16k(first.format) else { return (Data(), end) }
                var bytes = Data()
                for buffer in buffers { if let chunk = encoder.encode(buffer) { bytes.append(chunk) } }
                return (Data(bytes.prefix(576000)), end)
            }.value
            guard let self, self.generation == id else { return }
            self.lastSpeechEnd = end
            if pcm.count < 3200 || self.permitsWorkstationUpload?(audio.speechBeganAt) == false {
                self.cancel(); self.onUncertainPhrase?(nil)
                return
            }
            do {
                let text = try await target.transcribe(pcm)
                guard self.generation == id else { return }
                if text.isEmpty { self.cancel(); self.onUncertainPhrase?(nil); return }
                self.lastHeardLanguage = .inferred(text, fallback: self.lastHeardLanguage)
                self.text = text
                self.submitFinalTranscript()
            } catch {
                guard self.generation == id else { return }
                if self.permitsWorkstationUpload != nil {
                    self.cancel(); self.onUncertainPhrase?(nil)
                    return
                }
                self.fail("Workstation transcription unavailable. Check Local Qwen settings.")
            }
        }
    }

    func armNextTranscript(provider: CreativeProvider, key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .codex { nextCloudRequest = (provider, "") }
        else if let trimmed, !trimmed.isEmpty { nextCloudRequest = (provider, trimmed) }
        else { nextCloudRequest = nil }
    }

    // Called only for a final recognition result with the current recording's generation.
    func submitFinalTranscript() {
        let cloudRequest = nextCloudRequest
        lastPhraseBeganAt = currentSpeechBeganAt
        cancel()
        if let onTranscript { onTranscript(text); return }
        if !performLocal(), let cloudRequest { performOnline(provider: cloudRequest.provider, key: cloudRequest.key) }
    }

    @discardableResult
    func performLocal() -> Bool {
        guard phase == .idle else { return false }
        guard let intent = AcousticIntent.parse(text) else {
            status = LP.text("未匹配本地指令。请改用简短指令，或选择在线理解。", "Local command not recognized. Try a shorter command or use online recognition.")
            return false
        }
        onIntent?(intent)
        return true
    }

    func performOnline(provider: CreativeProvider, key: String) {
        guard phase == .idle, !text.isEmpty, provider == .codex || !key.isEmpty else { return }
        if let intent = AcousticIntent.parse(text) { onIntent?(intent); return }
        cancel()
        let id = generation
        let command = text
        phase = .online
        status = LP.text("正在让所选服务理解这条文字指令。", "Asking the selected service to interpret this text command.")
        let classify = self.classify
        operation = Task { [weak self] in
            do {
                let intent = try await classify(command, provider, key)
                guard let self, self.generation == id else { return }
                self.phase = .idle
                self.onIntent?(intent)
            } catch {
                guard let self, self.generation == id else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    func cancel() {
        generation = UUID()
        nextCloudRequest = nil
        deadline?.cancel()
        deadline = nil
        operation?.cancel()
        operation = nil
        releaseInput()
        bilingual?.cancel(); bilingual = nil
        workstationAudio = nil; speechTarget = nil
        request?.endAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        phase = .idle
        status = LP.text("可以说“听附近”“听左边”或“听颜色”。", "Say “nearby”, “listen left”, or “color”.")
    }

    func suspend() {
        keepSessionBetweenPhrases = false
        cancel()
        text = ""
        inputName = ""
        status = LP.text("录入已关闭。", "Voice input is off.")
    }

    private func releaseInput() {
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        engine = nil
        inputUID = nil
        if ownsSession && !keepSessionBetweenPhrases {
            try? session.setPreferredInput(nil)
            if !BackgroundAudioKeeper.holdsAudioSession { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            ownsSession = false
        }
    }

    private func fail(_ message: String) {
        cancel()
        status = message
        onListeningFailure?(message)
    }

    private func handleAudioChange(_ note: Notification) {
        if note.name == AVAudioSession.routeChangeNotification {
            guard phase == .listening, session.currentRoute.inputs.first?.uid != inputUID else { return }
        } else {
            guard phase == .listening || phase == .finishing || ownsSession else { return }
            if note.name == AVAudioSession.interruptionNotification,
               (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue {
                return
            }
        }
        fail(LP.text("音频输入已更换或中断，请重新录入。", "Audio input changed or was interrupted. Please try again."))
    }

    private enum VoiceFailure: Error { case noInput, languages }
}
