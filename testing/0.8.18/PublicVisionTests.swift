import Foundation
import Network

@main
struct PublicVisionTests {
    static func main() async throws {
        let args = CommandLine.arguments
        let address = IPv4Address("127.0.0.1")!
        let port = NWEndpoint.Port(rawValue: UInt16(args[1])!)!
        func health(_ pin: String, _ token: String) async throws -> Int {
            let transport = PublicVisionTransport(address: address, host: "127.0.0.1", port: port, certificateSHA256: pin)
            let request = "GET /healthz HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\nConnection: close\r\n\r\n"
            return try await transport.request(Data(request.utf8)).1
        }
        let paired = try await health(args[2], args[3])
        let unpaired = try await health(args[2], args[4])
        precondition(paired == 200 && unpaired == 401)
        do {
            _ = try await health(String(repeating: "0", count: 64), args[3])
            preconditionFailure("Incorrect TLS certificate pin was accepted.")
        } catch {}
    }
}
