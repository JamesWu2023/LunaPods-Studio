import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LunaPods

final class DeepTrackTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map {
            let start = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        })
    }

    func testCapturedSelectionUsesEpochMillisecondsAndTopLeft() throws {
        let x = CGFloat(Float(bitPattern: 0x3f053c82)), w = CGFloat(Float(bitPattern: 0x3e04a790))
        let h = CGFloat(Float(bitPattern: 0x3e6809a7))
        let box = CGRect(x: x, y: 1 - h, width: w, height: h)
        XCTAssertEqual(LunaDeepTrack.rectangle(box, at: 1_789_558_454_687),
                       bytes("089ff3fbcf8a3415823c053f2590a7043e2da709683e"))
        XCTAssertNil(LunaDeepTrack.rectangle(.zero))
    }

    func testCapturedTelemetrySurvivesFragmentationAndRejectsCorruption() throws {
        let payload = bytes("852a4c83020000000008908886879d011002180022140d2222b23e15316af83e1dabaa1a3e25b6608b3e")
        var packet = bytes("55434432010c0101")
        func le(_ value: UInt32) -> Data {
            Data((0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }
        packet += le(UInt32(payload.count)) + payload
        packet += le(LunaUcd2Protocol.checksum(packet))
        var decoder = Ucd2Decoder()
        XCTAssertTrue(decoder.push(Data(packet.prefix(19))).isEmpty)
        let frame = try XCTUnwrap(decoder.push(Data(packet.dropFirst(19))).first)
        XCTAssertEqual(frame.mediaTime, 0x02834c2a)
        let sample = try XCTUnwrap(LunaDeepTrack.observation(try XCTUnwrap(frame.trackingData)))
        guard case .locked(let box) = sample.event else { return XCTFail("Expected camera lock") }
        XCTAssertEqual(box.minX, 0.348, accuracy: 0.001)
        XCTAssertEqual(1 - box.maxY, 0.485, accuracy: 0.001)
        XCTAssertEqual(box.height, 0.272, accuracy: 0.001)
        packet[packet.count - 1] ^= 1
        XCTAssertNil(decoder.push(packet).first?.trackingData)
        XCTAssertEqual(LunaDeepTrack.observation(bytes("080110031800"))?.event, .lost)
        XCTAssertEqual(LunaDeepTrack.observation(bytes("08011005"))?.event, .idle)
        XCTAssertNil(LunaDeepTrack.observation(bytes("08011002")))
    }

    func testStickProvidesFineAimAccelerationAndStopsAtOrigin() {
        let speeds = [0.08, 0.25, 0.50, 0.75, 1, 2].map { ManualStick.command(x: $0, y: 0).horizontal }
        XCTAssertEqual(speeds.first, 0)
        XCTAssertGreaterThan(speeds[1], 0)
        XCTAssertGreaterThan(speeds[3] - speeds[2], speeds[2] - speeds[1])
        XCTAssertGreaterThan(speeds[4] - speeds[3], speeds[3] - speeds[2])
        XCTAssertEqual(Array(speeds.suffix(2)), [70, 70])
        XCTAssertEqual(ManualStick.command(x: 0, y: 0), .stopped)
    }
}
