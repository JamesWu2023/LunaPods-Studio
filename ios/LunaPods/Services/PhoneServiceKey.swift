import Foundation
import Security

struct PhoneServiceKey {
    static let official = PhoneServiceKey(
        service: "LunaPods.DeepSeek",
        defaultsURL: Bundle.main.url(forResource: "LunaPersonalDefaults", withExtension: "plist")
    )
    static let qwenSpeech = PhoneServiceKey(service: "LunaPods.QwenSpeech", defaultsURL: nil)
    static let localVision = PhoneServiceKey(
        service: "LunaPods.LocalVision", defaultsURL: nil, acceptsPairingCode: true
    )

    let service: String
    let defaultsURL: URL?
    private let acceptsPairingCode: Bool

    private init(service: String, defaultsURL: URL?, acceptsPairingCode: Bool = false) {
        self.service = service
        self.defaultsURL = defaultsURL
        self.acceptsPairingCode = acceptsPairingCode
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "official-api"]
    }

    func load() -> String {
        let (status, stored) = readItem()
        guard status == errSecItemNotFound else { return stored }
        guard let url = defaultsURL, let data = try? Data(contentsOf: url),
              let defaults = try? PropertyListDecoder().decode([String: String].self, from: data),
              let key = defaults["DeepSeekAPIKey"], Self.valid(key) else { return "" }
        let added = addItem(key)
        if added == errSecDuplicateItem { return readItem().1 }
        return added == errSecSuccess ? key : ""
    }

    private func readItem() -> (OSStatus, String) {
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return (status, "") }
        return (status, String(data: data, encoding: .utf8) ?? "")
    }

    private static func valid(_ key: String) -> Bool {
        key.hasPrefix("sk-") && (12...256).contains(key.utf8.count)
            && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    private func addItem(_ key: String) -> OSStatus {
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    func acceptsForStorage(_ key: String) -> Bool {
        key.isEmpty || Self.valid(key) || (acceptsPairingCode && WorkstationPairingCode.parse(key) != nil)
    }

    func store(_ key: String) -> Bool {
        guard acceptsForStorage(key) else { return false }
        // An empty item records an explicit removal across launches of a personal build.
        let changes = [kSecValueData as String: Data(key.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }
        let added = addItem(key)
        if added == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, changes as CFDictionary) == errSecSuccess
        }
        return added == errSecSuccess
    }
}
