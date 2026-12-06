import XCTest
@testable import LunaPods

final class LunaZoomProtocolTests: XCTestCase {
    func testMeasuredOption53GetAndSetWire() throws {
        XCTAssertEqual(LunaZoomProtocol.getRequest(functionMode: 7), Data([0x08, 53, 0x10, 7]))
        XCTAssertEqual(LunaZoomProtocol.setRequest(3, functionMode: 7),
                       Data([0x08, 53, 0x12, 10, 0xA9, 0x03, 0, 0, 0, 0, 0, 0, 8, 64, 0x18, 7]))
        XCTAssertNil(LunaZoomProtocol.setRequest(0.99, functionMode: 6))
        XCTAssertNil(LunaZoomProtocol.setRequest(15.01, functionMode: 27))
        XCTAssertNil(LunaZoomProtocol.setRequest(.nan, functionMode: 7))
    }

    func testZoomGetReadbackSupportsPackedAndUnpackedOptionTypes() {
        XCTAssertEqual(LunaZoomProtocol.zoom(from: response(optionTypesPacked: false, zoom: 3)), 3)
        XCTAssertEqual(LunaZoomProtocol.zoom(from: response(optionTypesPacked: true, zoom: 2.5)), 2.5)
        XCTAssertNil(LunaZoomProtocol.zoom(from: response(optionTypesPacked: true, zoom: 16)))
        XCTAssertNil(LunaZoomProtocol.zoom(from: Data([0x80])))
    }

    private func response(optionTypesPacked: Bool, zoom: Double) -> Data {
        var nested = Data([0xA9, 0x03])
        var bits = zoom.bitPattern
        for _ in 0..<8 { nested.append(UInt8(truncatingIfNeeded: bits)); bits >>= 8 }
        var result = Data()
        if optionTypesPacked { result.append(contentsOf: [0x0A, 0x01, 53]) }
        else { result.append(contentsOf: [0x08, 53]) }
        result.append(0x12); result.append(UInt8(nested.count)); result.append(nested)
        return result
    }
}
