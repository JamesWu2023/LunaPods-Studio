import AVFoundation
import Speech

@MainActor
final class BilingualRecognition {
    private let capture = VoicePhraseAudio()
    var speechBeganAt: TimeInterval? { capture.speechBeganAt }
    private let acceptsTranscript: (String) -> Bool
    private let primary: SFSpeechRecognizer
    private let secondary: SFSpeechRecognizer?
    private let firstLanguage: ConversationLanguage
    private let primaryRequest: SFSpeechAudioBufferRecognitionRequest
    private let vocabulary: [String]
    private let localLook: (String) -> Bool
    private let needsConfirmation: (String) -> Bool
    private let onFinish: (HeardPhrase?, TimeInterval?, String?) -> Void
    private let onEndpoint: () -> Void
    private let onPartial: (String) -> Void
    private var task: SFSpeechRecognitionTask?
    private var timer: Task<Void,Never>?
    private var options: [ConversationLanguage:HeardPhrase] = [:]
    private var replay: [AVAudioPCMBuffer] = []
    private var timestamp: TimeInterval?
    private var pass = 0
    private var previousPartial = ""
    private var inputEnded = false
    private var firstClosed = false

    init?(first: ConversationLanguage, fixed: Bool, vocabulary: [String], needsConfirmation: @escaping (String) -> Bool,
          localLook: @escaping (String) -> Bool, acceptsTranscript: @escaping (String) -> Bool,
          onEndpoint: @escaping () -> Void, partial: @escaping (String) -> Void,
          finish: @escaping (HeardPhrase?, TimeInterval?, String?) -> Void) {
        func available(_ language: ConversationLanguage) -> SFSpeechRecognizer? {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.rawValue)),
                  recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
            return recognizer
        }
        let a = available(first), b = fixed ? nil : available(first.other)
        guard let primary = a ?? b else { return nil }
        self.primary = primary
        firstLanguage = a == nil ? first.other : first
        secondary = a == nil ? nil : b
        self.vocabulary = vocabulary
        self.localLook = localLook
        self.acceptsTranscript = acceptsTranscript
        self.needsConfirmation = needsConfirmation; self.onEndpoint = onEndpoint; onPartial = partial; onFinish = finish
        primaryRequest = Self.request(firstLanguage, words: vocabulary)
    }
    private static func request(_ language: ConversationLanguage, words: [String]) -> SFSpeechAudioBufferRecognitionRequest {
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true; r.shouldReportPartialResults = true; r.taskHint = .dictation
        r.contextualStrings = words.filter { $0 == "Luna" || ConversationLanguage.inferred($0, fallback: language) == language }
        return r
    }
    func install(_ node: AVAudioInputNode, format: AVAudioFormat) {
        let request = primaryRequest, capture = self.capture
        listen(primary, request, language: firstLanguage, stage: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak self] buffer, _ in
            request.append(buffer)
            if capture.append(buffer) { Task { @MainActor in self?.endInput() } }
        }
    }
    func endInput() {
        guard pass == 0, !inputEnded else { return }
        inputEnded = true
        onEndpoint()
        (replay,timestamp) = capture.snapshot()
        primaryRequest.endAudio()
        if firstClosed { startSecond(); return }
        timeout(1_150_000_000, stage: 0)
    }
    private func listen(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                        language: ConversationLanguage, stage: Int) {
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let t = result?.bestTranscription
            let text = t?.formattedString ?? ""
            let valid = t?.segments.map(\.confidence).filter { $0 > 0 } ?? []
            let score = valid.isEmpty ? Float(0) : valid.reduce(0,+)/Float(valid.count)
            let final = result?.isFinal == true, failed = error != nil
            Task { @MainActor in
                guard let self, self.pass == stage else { return }
                if !text.isEmpty && self.acceptsTranscript(text) {
                    if stage == 0 && !self.inputEnded && self.previousPartial != text {
                        self.previousPartial = text
                        self.onPartial(text)
                    }
                    if self.options[language]?.isFinal != true || final {
                        // Mandarin dictation can return the standalone name in Latin script.
                        let nameOnly = LunaWakeGate.request(afterAddressIn: text) == ""
                        let transcriptLanguage = nameOnly ? ConversationLanguage.inferred(text, fallback: language) : language
                        self.options[language] = HeardPhrase(text: text, language: transcriptLanguage, confidence: score,
                            needsConfirmation: self.needsConfirmation(text), isFinal: final,
                            reversibleLook: final && self.localLook(text))
                    }
                } else if final {
                    // An ASR revision may remove a provisional wake word.
                    self.options.removeValue(forKey: language)
                }
                guard final || failed else { return }
                if stage == 0 {
                    self.firstClosed = true
                    if self.inputEnded { self.startSecond() }
                    else if final && !text.isEmpty { self.endInput() }
                } else { self.complete() }
            }
        }
    }
    private func timeout(_ delay: UInt64, stage: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds:delay)
            guard !Task.isCancelled, let self, self.pass == stage else { return }
            if stage == 0 { self.startSecond() } else { self.complete() }
        }
    }
    private func startSecond() {
        guard pass == 0 else { return }
        let first = options[firstLanguage]
        let onlyName = first.map { LunaWakeGate.request(afterAddressIn: $0.text) == "" } ?? false
        guard onlyName || first?.canSkipOtherLocale != true, !replay.isEmpty, let secondary else { complete(); return }
        pass = 1; timer?.cancel(); task?.cancel()
        let r = Self.request(firstLanguage.other, words:vocabulary)
        listen(secondary, r, language:firstLanguage.other, stage:1)
        for buffer in replay { r.append(buffer) }
        r.endAudio()
        timeout(1_550_000_000, stage:1)
    }
    private func complete() {
        var options = Array(options.values)
        if options.contains(where: { $0.isFinal && LunaWakeGate.request(afterAddressIn: $0.text).map { !$0.isEmpty } == true }) {
            options.removeAll { LunaWakeGate.request(afterAddressIn: $0.text) == "" }
        }
        let choice = HeardPhrase.select(options), end = timestamp
        let draft = choice == nil ? HeardPhrase.draft(options) : nil
        cancel()
        onFinish(choice, end, draft)
    }
    func cancel() {
        pass = 2; timer?.cancel(); task?.cancel(); task = nil
        if !inputEnded { inputEnded = true; primaryRequest.endAudio() }
        replay.removeAll()
    }
}
