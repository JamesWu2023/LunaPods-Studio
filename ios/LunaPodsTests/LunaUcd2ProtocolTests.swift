import XCTest
@testable import LunaPods

final class LunaUcd2ProtocolTests: XCTestCase {
    func testBuildsReferenceFramesIdenticallyToDesktopImplementation() {
        XCTAssertEqual(
            LunaUcd2Protocol.streamHello(sequence: 0x24).hex,
            "55434432010c052400000000f6cc4f09"
        )
        XCTAssertEqual(
            LunaUcd2Protocol.readCaptureStatus(sequence: 0x25, requestID: 100).hex,
            "55434432010c0425090000000f0002640000800000db7d5603"
        )
        XCTAssertEqual(
            LunaUcd2Protocol.gimbalVelocityBody(horizontal: 20, vertical: -10).hex,
            "0801120408131028"
        )
        XCTAssertEqual(
            LunaUcd2Protocol.gimbalVelocity(
                sequence: 0x26,
                requestID: 101,
                horizontal: 20,
                vertical: -10
            ).hex,
            "55434432010c042611000000e200026500008000000801120408131028f5fb55f5"
        )
        XCTAssertEqual(
            LunaUcd2Protocol.gimbalVelocityBody(horizontal: 100, vertical: 0).hex,
            "08011203108c01",
            "extended commands must remain clamped to 70"
        )
    }

    func testPreviewProtectionAndPhysicalRecenterFrames() {
        var decoder = Ucd2Decoder()
        let stopPreview = decoder.push(
            LunaUcd2Protocol.stopLiveStream(sequence: 0x31, requestID: 201)
        )
        XCTAssertEqual(stopPreview.count, 1)
        XCTAssertEqual(stopPreview[0].command, 2)
        XCTAssertEqual(stopPreview[0].requestID, 201)
        XCTAssertTrue(stopPreview[0].body.isEmpty)
        XCTAssertTrue(stopPreview[0].checksumValid)

        let recenter = decoder.push(
            LunaUcd2Protocol.gimbalRecenter(sequence: 0x32, requestID: 202)
        )
        XCTAssertEqual(recenter.count, 1)
        XCTAssertEqual(recenter[0].command, 226)
        XCTAssertEqual(recenter[0].requestID, 202)
        XCTAssertEqual(recenter[0].body.hex, "0802")
        XCTAssertTrue(recenter[0].checksumValid)
    }

    func testDecodesFragmentedResponseAndChecksum() {
        let response = Data(hex: "55434432010c040109000000c800026400008000005d8984c2")
        var decoder = Ucd2Decoder()
        XCTAssertTrue(decoder.push(Data(response.prefix(7))).isEmpty)
        let frames = decoder.push(Data(response.dropFirst(7)))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].command, 200)
        XCTAssertEqual(frames[0].requestID, 100)
        XCTAssertTrue(frames[0].checksumValid)
    }

    func testDecodesLimitStateAndRejectsTruncation() {
        let body = Data(hex: "080010011800200028003000380040004800")
        XCTAssertEqual(
            LunaUcd2Protocol.decodeLimitState(body),
            LunaLimitState(tiltActive: true, panActive: false)
        )
        XCTAssertNil(LunaUcd2Protocol.decodeLimitState(Data([0x0a, 0x04, 0x01])))
    }
}

private extension Data {
    init(hex: String) {
        self.init()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
