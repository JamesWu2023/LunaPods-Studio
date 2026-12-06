import AVFoundation
import Combine
import Foundation

@MainActor
final class LiveVisualAssistant: ObservableObject {
    enum Phase { case idle, thinking }
    enum Source { case workstation, cloud }
    enum Result {
        case plan(LiveVisualProtocol.Plan)
        case cameraPlan(LiveVisualProtocol.CameraPlan)
        case advice(String)
        case clarify(String)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    private var operation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var token = UUID()

    func submit(source: Source, language: ConversationLanguage,
                _ run: @escaping () async throws -> Result, completion: @escaping (Result) -> Void) {
        cancel()
        let id = token
        phase = .thinking
        @MainActor func deliver(_ result: Result) {
            guard token == id else { return }
            cancel()
            completion(result)
        }
        timer = Task {
            let seconds: UInt64 = source == .workstation ? 16 : 12
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            deliver(.failed(language.line("The assistant is taking too long. Try again.",
                                          "助手响应超时，请再试一次。")))
        }
        operation = Task {
            do { deliver(try await run()) }
            catch TravelError.noFrame {
                deliver(.failed(language.line("Keep the live view open and try again.", "请保持实时取景开启后再试。")))
            } catch {
                switch source {
                case .workstation:
                    deliver(.failed(language.line("The workstation couldn't finish this request. Check its connection.",
                                                  "工作站未能完成这次请求，请检查连接。")))
                case .cloud:
                    deliver(.failed(language.line("The cloud assistant couldn't finish this request. Check your connection or Qwen settings.",
                                                  "云端助手未能完成这次请求，请检查网络或 Qwen 设置。")))
                }
            }
        }
    }

    func cloud(_ endpoint: URLRequest, words: String, previous: String?, language: ConversationLanguage,
               jpeg: Data, subjectLocked: Bool, look: MyLookValues) async throws -> Result {
        var request = endpoint
        request.httpBody = try LiveVisualProtocol.cloudBody(words: words, previous: previous, language: language,
                                                           jpeg: jpeg, subjectLocked: subjectLocked, look: look)
        let (data, response) = try await session.data(for: request)
        guard let reply = response as? HTTPURLResponse, reply.statusCode == 200 else { throw URLError(.badServerResponse) }
        let allowsEdits = !LiveVisualProtocol.adviceOnly(previous ?? words) && !LiveVisualProtocol.adviceOnly(words)
        switch try LiveVisualProtocol.cloudOutcome(data, language: language, allowsEdits: allowsEdits) {
        case .plan(let plan): return .plan(plan)
        case .advice(let reply): return .advice(reply)
        case .clarify(let reply): return .clarify(reply)
        }
    }

    func cancel() {
        token = UUID()
        timer?.cancel()
        timer = nil
        operation?.cancel()
        operation = nil
        phase = .idle
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

// The audio tap calls this serially. AVAudioConverter is confined to that tap.
final class PCM16k: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat

    init?(_ source: AVAudioFormat) {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: output) else { return nil }
        self.output = output
        self.converter = converter
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data? {
        let needed = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: needed) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            inputStatus.pointee = supplied ? .noDataNow : .haveData
            if supplied { return nil }
            supplied = true
            return buffer
        }
        guard status != .error, converted.frameLength > 0, let pcm = converted.int16ChannelData?[0] else { return nil }
        return Data(bytes: pcm, count: Int(converted.frameLength) * 2)
    }
}
