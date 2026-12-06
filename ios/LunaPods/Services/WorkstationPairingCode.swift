import Foundation
import Network

struct WorkstationPairingCode: Decodable {
    let url: URL
    let sha256: String
    let token: String

    static func parse(_ value: String) -> Self? {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("LP1."), code.utf8.count < 1024 else { return nil }
        var encoded = code.dropFirst(4).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let pair = try? JSONDecoder().decode(Self.self, from: data),
              pair.url.scheme == "https", let host = pair.url.host, IPv4Address(host) != nil,
              pair.url.user == nil, pair.url.password == nil, pair.url.query == nil, pair.url.fragment == nil,
              pair.url.path.isEmpty || pair.url.path == "/",
              let port = UInt16(exactly: pair.url.port ?? 443), port != 0,
              pair.sha256.utf8.count == 64, pair.sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              pair.token.utf8.count == 67, pair.token.range(of: #"^lp-[a-f0-9]{64}$"#, options: .regularExpression) != nil else { return nil }
        return pair
    }
}
