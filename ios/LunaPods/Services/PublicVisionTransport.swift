import CryptoKit
import Foundation
import Network
import Security

// Use Network.framework TLS for numeric public IPs. Trust comes from the
// pairing code and is scoped to this connection, with no system trust changes.
final class PublicVisionTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LunaPods.PublicVision")
    private let connection: NWConnection
    private let diagnostic: TLSDiagnostic

    private final class TLSDiagnostic: @unchecked Sendable {
        // The verification callback and connection handlers share the serial queue.
        var failure: String?
    }

    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }
    private var completion: CheckedContinuation<(Data, Int), Error>?
    private var finished = false
    private var response = Data()
    private let maximumBody: Int
    private let timeout: TimeInterval

    init(address: IPv4Address, host: String, port: NWEndpoint.Port, certificateSHA256: String, maximumBody: Int = 3000,
         timeout: TimeInterval = 10) {
        self.maximumBody = maximumBody
        self.timeout = timeout
        let diagnostic = TLSDiagnostic()
        self.diagnostic = diagnostic
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trustReference, verify in
            let trust = sec_trust_copy_ref(trustReference).takeRetainedValue()
            func reject(_ detail: String) {
                diagnostic.failure = detail
                verify(false)
            }
            let policy = SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
            let network = SecTrustSetNetworkFetchAllowed(trust, false)
            guard policy == errSecSuccess, network == errSecSuccess else {
                reject("TLS trust setup failed (policy \(policy), network \(network)).")
                return
            }
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first else { reject("TLS peer sent no usable leaf certificate."); return }
            let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
                .map { String(format: "%02x", $0) }.joined()
            guard hash == certificateSHA256 else { reject("TLS certificate pin mismatch."); return }
            let anchor = SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
            let anchorOnly = SecTrustSetAnchorCertificatesOnly(trust, true)
            guard anchor == errSecSuccess, anchorOnly == errSecSuccess else {
                reject("TLS pin trust setup failed (anchor \(anchor), anchor only \(anchorOnly)).")
                return
            }
            var error: CFError?
            guard SecTrustEvaluateWithError(trust, &error) else {
                let reason = error.map { CFErrorCopyDescription($0) as String } ?? "unknown trust error"
                reject("TLS certificate verification for \(host) failed: \(reason)")
                return
            }
            verify(true)
        }, queue)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        connection = NWConnection(host: .ipv4(address), port: port, using: parameters)
    }

    func request(_ bytes: Data) async throws -> (Data, Int) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard !self.finished else { continuation.resume(throwing: CancellationError()); return }
                    self.completion = continuation
                    self.start(bytes)
                }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    private func start(_ bytes: Data) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.finished else { return }
            switch state {
            case .ready:
                self.connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
                    if let error { self?.finish(.failure(error)) }
                    else { self?.read() }
                })
            case .waiting(let error):
                self.finish(.failure(Failure(detail: self.diagnostic.failure ?? "Network waiting: \(error)")))
            case .failed(let error):
                self.finish(.failure(Failure(detail: self.diagnostic.failure ?? "Connection failed: \(error)")))
            case .cancelled: self.finish(.failure(URLError(.cancelled)))
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            self.finish(.failure(Failure(detail: self.diagnostic.failure ?? "Connection timed out after \(self.timeout) s.")))
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] bytes, _, complete, error in
            guard let self, !self.finished else { return }
            if let bytes { self.response.append(bytes) }
            do {
                if let reply = try Self.decode(self.response, maximumBody: self.maximumBody) { self.finish(.success(reply)) }
                else if let error { self.finish(.failure(error)) }
                else if complete { self.finish(.failure(URLError(.badServerResponse))) }
                else { self.read() }
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    static func decode(_ response: Data, maximumBody: Int = 3000) throws -> (Data, Int)? {
        let invalid = URLError(.badServerResponse)
        guard response.count <= maximumBody + 5192 else { throw invalid }
        guard let boundary = response.range(of: Data([13, 10, 13, 10])) else { return nil }
        let header = String(decoding: response[..<boundary.lowerBound], as: UTF8.self)
        let lines = header.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ")
        guard statusLine.count >= 2, statusLine[0] == "HTTP/1.1",
              let status = Int(statusLine[1]), (200...599).contains(status) else { throw invalid }
        let lengths = lines.dropFirst().compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        guard !lines.dropFirst().contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }),
              lengths.count == 1, let length = Int(lengths[0]), (0...maximumBody).contains(length) else { throw invalid }
        let body = response[boundary.upperBound...]
        if body.count < length { return nil }
        guard body.count == length else { throw invalid }
        return (Data(body), status)
    }

    private func finish(_ result: Result<(Data, Int), Error>) {
        guard !finished else { return }
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let waiting = completion
        completion = nil
        waiting?.resume(with: result)
    }
}
