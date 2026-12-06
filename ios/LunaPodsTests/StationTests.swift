import CryptoKit
import Foundation
import Security
import XCTest
@testable import LunaPods

private final class StudioPin: NSObject, URLSessionDelegate {
    let digest: String
    init(_ digest: String) { self.digest = digest }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02X", $0) }).joined(separator: ":") == digest
        else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

final class StationTests: XCTestCase {
    @MainActor func testPairedHTTPSFrontendAndOneTimeOriginal() async throws {
        let server = PocketStation()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let fixture = Data(repeating: 0x48, count: 410_000)
        try fixture.write(to: file)
        defer { server.stop(); try? FileManager.default.removeItem(at: file) }
        server.handle = { _ in server.ticket(for: file) }
        server.start()
        for _ in 0..<70 where server.listeningPort == nil {
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        let port = try XCTUnwrap(server.listeningPort, server.error)
        XCTAssertEqual(server.code.count, 8); XCTAssertEqual(server.fingerprint.count, 95)
        let client = URLSession(configuration: .ephemeral, delegate: StudioPin(server.fingerprint), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        let root = "https://127.0.0.1:\(port)"
        func get(_ path: String, code: String? = nil) async throws -> (Data, Int) {
            var r = URLRequest(url: try XCTUnwrap(URL(string: root + path)))
            r.timeoutInterval = 8
            r.setValue(code, forHTTPHeaderField: "X-Luna-Code")
            let (body, response) = try await client.data(for: r)
            return (body, try XCTUnwrap((response as? HTTPURLResponse)?.statusCode))
        }
        let page = try await get("/")
        XCTAssertEqual(page.1, 200); XCTAssertGreaterThan(page.0.count, 200)
        let denied = try await get("/api/download/fixture")
        XCTAssertEqual(denied.1, 401)
        let ticket = try await get("/api/download/fixture", code: server.code)
        let location = try XCTUnwrap(JSONDecoder().decode([String: String].self, from: ticket.0)["url"])
        let transfer = try await get("/api/transfer", code: server.code)
        XCTAssertEqual(try JSONDecoder().decode([String: Bool].self, from: transfer.0)["busy"], true)
        let statusURL = "/api/transfer?ticket=" + String(location.dropFirst("/file/".count))
        let queued = try await get(statusURL, code: server.code)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: queued.0)["state"], "pending")
        let duplicate = try await get("/api/download/fixture", code: server.code)
        XCTAssertEqual(duplicate.1, 429)
        let download = try await get(location)
        XCTAssertEqual(download.1, 200); XCTAssertEqual(download.0, fixture)
        var result = "sending"
        for _ in 0..<20 where result == "sending" {
            let status = try await get(statusURL, code: server.code)
            result = try JSONDecoder().decode([String: String].self, from: status.0)["state"] ?? ""
            if result == "sending" { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        XCTAssertEqual(result, "complete")
        let reused = try await get(location)
        XCTAssertEqual(reused.1, 404)
    }

    func testPhysicalShutterRequiresTwoConfirmedEdges() {
        var reader: ((Data?) -> Void)?
        let motion = ShotMotion(now: { 0 }) { _, reply in reader = reply }
        motion.armShutter()
        motion.captureEdge(.stopped)
        XCTAssertNil(reader)
        motion.captureEdge(.started); reader?(Data([29,0,0,32,65]))
        XCTAssertEqual(motion.state.start?.pitch, 10); XCTAssertEqual(motion.state.shutter, .endNext)
        motion.captureEdge(.stopped); reader?(Data([29,0,0,160,65]))
        XCTAssertEqual(motion.state.end?.pitch, 20); XCTAssertEqual(motion.state.shutter, .off)
        motion.armShutter(); motion.captureEdge(.uncertain)
        XCTAssertNil(motion.state.end); XCTAssertEqual(motion.state.shutter, .off)
    }

    func testTimedExitAndThirds() {
        var exit = FollowExit(seconds: 5)
        XCTAssertEqual(exit.gain(at: 100), 1)
        XCTAssertEqual(exit.gain(at: 103), 1)
        XCTAssertEqual(exit.gain(at: 104.75), 0.25)
        XCTAssertEqual(exit.gain(at: 105), 0)
        let center = CGRect(x: 0.44, y: 0.4, width: 0.12, height: 0.2)
        XCTAssertGreaterThan(SubjectFraming.command(for: center, style: .leftThird).horizontal, 0)
        XCTAssertLessThan(SubjectFraming.command(for: center, style: .rightThird).horizontal, 0)
        XCTAssertEqual(TravelCommand.parse("Follow the red bus for five seconds"), .timedFollow("the red bus", 5))
        XCTAssertEqual(TravelCommand.parse("跟随红色巴士五秒后自然出画"), .timedFollow("红色巴士", 5))
    }
}

