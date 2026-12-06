import Foundation

@main
struct WorkstationPairingCodeTests {
    static func main() throws {
        let token = "lp-" + String(repeating: "9", count: 64)
        let pin = String(repeating: "a", count: 64)
        func code(url: String, digest: String? = nil, key: String? = nil) throws -> String {
            let json = try JSONEncoder().encode(["url": url, "sha256": digest ?? pin, "token": key ?? token])
            return "LP1." + json.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        let valid = try code(url: "https://192.0.2.1")
        let parsed = WorkstationPairingCode.parse(valid)
        precondition(parsed?.token == token && parsed?.sha256 == pin)
        precondition(PhoneServiceKey.localVision.acceptsForStorage(valid))
        let tailnet = try code(url: "https://100.64.0.12:8443")
        let parsedTailnet = WorkstationPairingCode.parse(tailnet)
        precondition(parsedTailnet?.url.port == 8443 && parsedTailnet?.url.host == "100.64.0.12")
        precondition(parsedTailnet?.sha256 == pin && parsedTailnet?.token == token)
        precondition(PhoneServiceKey.localVision.acceptsForStorage(tailnet))
        precondition(!PhoneServiceKey.official.acceptsForStorage(valid))
        precondition(!PhoneServiceKey.qwenSpeech.acceptsForStorage(valid))

        let badScheme = try code(url: "http://192.0.2.1")
        let badDigest = try code(url: "https://192.0.2.1", digest: "0")
        let badToken = try code(url: "https://192.0.2.1", key: "lp-invalid")
        for malformed in [badScheme, badDigest, badToken, "LP1.notbase64.", token] {
            precondition(!PhoneServiceKey.localVision.acceptsForStorage(malformed))
        }
        precondition(PhoneServiceKey.localVision.acceptsForStorage("sk-" + String(repeating: "8", count: 64)))
        precondition(PhoneServiceKey.localVision.acceptsForStorage(""))
        precondition(PhoneServiceKey.official.acceptsForStorage("sk-" + String(repeating: "8", count: 64)))
        print("Public pairing codes pass the Keychain storage gate. Other credential types retain their own format.")
    }
}
