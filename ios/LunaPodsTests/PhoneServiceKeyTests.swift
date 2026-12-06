import Foundation
import Security
import XCTest
@testable import LunaPods

final class PhoneServiceKeyTests: XCTestCase {
    private let first = "sk-fixture-personal"
    private let second = "sk-fixture-replacement"

    private func fixture() throws -> PhoneServiceKey {
        let service = "LunaPods.Test." + UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service]
        addTeardownBlock {
            SecItemDelete(query as CFDictionary)
            try? FileManager.default.removeItem(at: file)
        }
        return PhoneServiceKey(service: service, defaultsURL: file)
    }

    private func writePreset(_ key: String, to store: PhoneServiceKey) throws {
        let file = try XCTUnwrap(store.defaultsURL)
        try PropertyListEncoder().encode(["DeepSeekAPIKey": key]).write(to: file)
    }

    func testPersonalInstallReplacementAndRemovalAcrossLaunches() throws {
        let store = try fixture()
        try writePreset(first, to: store)
        XCTAssertEqual(store.load(), first)
        let withoutPreset = PhoneServiceKey(service: store.service, defaultsURL: nil)
        XCTAssertEqual(withoutPreset.load(), first)
        XCTAssertTrue(store.store(second))
        XCTAssertEqual(store.load(), second)
        XCTAssertTrue(store.store(""))
        XCTAssertEqual(store.load(), "")
        XCTAssertTrue(store.store(second))
        XCTAssertEqual(store.load(), second)
    }

    func testMissingOrInvalidPresetLeavesManualSetupAvailable() throws {
        let store = try fixture()
        XCTAssertEqual(store.load(), "")
        try writePreset("invalid", to: store)
        XCTAssertEqual(store.load(), "")
        XCTAssertFalse(store.store("invalid"))
        XCTAssertTrue(store.store(second))
        try writePreset(first, to: store)
        XCTAssertEqual(store.load(), second)
    }
}
