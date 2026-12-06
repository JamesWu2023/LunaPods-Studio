import CryptoKit
import Foundation
import Security

/// A server identity unique to this installation; the key remains in the iOS keychain.
struct StationIdentity {
    let identity: SecIdentity
    let fingerprint: String
    private static let label = "LunaPods local studio TLS"
    private static let tag = Data("com.lunapods.studio.tls.p256".utf8)

    static func load(hosts: [String]) throws -> Self {
        let scope = hosts.sorted().joined(separator: ",")
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "studioCertScope") == scope,
           defaults.double(forKey: "studioCertRenewal") > Date().timeIntervalSince1970,
           let cached = lookup() { return cached }

        let query: [CFString: Any] = [kSecClass: kSecClassKey, kSecAttrApplicationTag: tag,
                                      kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecReturnRef: true]
        var ref: CFTypeRef?
        let key: SecKey
        if SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess, let ref {
            key = (ref as! SecKey)
        } else {
            let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
                kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
                                      kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [CFString: Any]]
            guard let generated = SecKeyCreateRandomKey(attrs as CFDictionary, nil) else { throw URLError(.secureConnectionFailed) }
            key = generated
        }
        let der = try certificate(key: key, hosts: hosts)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { throw URLError(.cannotDecodeRawData) }
        let selector: [CFString: Any] = [kSecClass: kSecClassCertificate, kSecAttrLabel: label]
        SecItemDelete(selector as CFDictionary)
        var item = selector; item[kSecValueRef] = cert
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess, let saved = lookup() else { throw URLError(.secureConnectionFailed) }
        defaults.set(scope, forKey: "studioCertScope")
        defaults.set(Date().addingTimeInterval(155 * 86400).timeIntervalSince1970, forKey: "studioCertRenewal")
        return saved
    }

    private static func lookup() -> Self? {
        let q: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecAttrLabel: label, kSecReturnRef: true]
        var ref: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &ref) == errSecSuccess, let ref else { return nil }
        let identity = ref as! SecIdentity
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { return nil }
        return .init(identity: identity, fingerprint: SHA256.hash(data: SecCertificateCopyData(cert) as Data)
            .map { String(format: "%02X", $0) }.joined(separator: ":"))
    }

    // X.509 v3, P-256 / ECDSA-SHA256, with IP subjectAltNames and serverAuth.
    private static func certificate(key: SecKey, hosts: [String]) throws -> Data {
        guard let pub = SecKeyCopyPublicKey(key), let publicData = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw URLError(.secureConnectionFailed)
        }
        func der(_ tag: UInt8, _ bytes: Data) -> Data {
            var n = bytes.count
            var len = [UInt8]()
            if n < 128 { len = [UInt8(n)] } else {
                while n > 0 { len.insert(UInt8(n & 255), at: 0); n >>= 8 }
                len.insert(0x80 | UInt8(len.count), at: 0)
            }
            return Data([tag] + len) + bytes
        }
        func seq(_ parts: Data...) -> Data { der(0x30, parts.reduce(Data(), +)) }
        func oid(_ bytes: [UInt8]) -> Data { der(6, Data(bytes)) }
        let name = seq(der(0x31, seq(oid([0x55,4,3]), der(12, Data(label.utf8)))))
        let alg = seq(oid([0x2a,0x86,0x48,0xce,0x3d,4,3,2]))
        let publicAlg = seq(oid([0x2a,0x86,0x48,0xce,0x3d,2,1]), oid([0x2a,0x86,0x48,0xce,0x3d,3,1,7]))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        func date(_ days: Int) -> Data { der(23, Data(formatter.string(from: Date().addingTimeInterval(Double(days) * 86400)).utf8)) }
        let ips = hosts.compactMap { host -> Data? in
            let bytes = host.split(separator: ".").compactMap { UInt8($0) }
            return bytes.count == 4 ? der(0x87, Data(bytes)) : nil
        }
        let san = seq(oid([0x55,29,17]), der(4, der(0x30, ips.reduce(der(0x82, Data("localhost".utf8)), +))))
        let serverAuth = seq(oid([0x55,29,37]), der(4, seq(oid([0x2b,6,1,5,5,7,3,1]))))
        var uuid = UUID().uuid
        var serial = withUnsafeBytes(of: &uuid) { Data($0) }
        serial[0] = (serial[0] & 0x7f) | 1
        let tbs = seq(der(0xa0, der(2, Data([2]))), der(2, serial), alg, name, seq(date(-1), date(180)), name,
                      seq(publicAlg, der(3, Data([0]) + publicData)), der(0xa3, seq(san, serverAuth)))
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, tbs as CFData, nil) as Data? else {
            throw URLError(.secureConnectionFailed)
        }
        return seq(tbs, alg, der(3, Data([0]) + signature))
    }
}

