import XCTest
@testable import LunaPods

final class CameraCardMediaTests: XCTestCase {
    func testSDFileInfoRequestAndRepeatedEntries() throws {
        XCTAssertEqual(CameraCardWire.listRequestBody(), Data([0x08, 0x03]))
        let photo = "/storage_internal/DCIM/Camera01/IMG_20261123_112233_001.jpg"
        let video = "/storage_internal/DCIM/Camera01/VID_20261123_112233_002.mp4"
        var photoMetadata = varintField(7, 20_261_123_112_233)
        photoMetadata += varintField(9, 1_234)
        var videoMetadata = varintField(7, 20_261_123_112_234)
        videoMetadata += varintField(9, 9_876)
        videoMetadata += varintField(10, 12)
        let photoInfo = stringField(1, photo) + bytesField(2, photoMetadata)
        let videoInfo = stringField(1, video) + bytesField(2, videoMetadata)
        var response = bytesField(1, photoInfo)
        response += bytesField(1, videoInfo)
        response += bytesField(1, stringField(1, "/storage_internal/DCIM/Camera01/LRV_20261123_112233_002.lrv"))

        let parsed = try CameraCardWire.parseList(response)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed.first?.uri, video)
        XCTAssertEqual(parsed.first?.size, 9_876)
        XCTAssertEqual(parsed.first?.duration, 12)
        XCTAssertEqual(parsed.last?.uri, photo)
        XCTAssertEqual(parsed.last?.size, 1_234)
    }

    func testThumbnailRequestPathAndHeaderValidation() throws {
        let path = "/storage_internal/DCIM/Camera01/IMG_20261123_112233_001.jpg"
        XCTAssertEqual(try CameraCardWire.extraRequestBody(path: path), bytesField(1, Data(path.utf8)) + Data([0x10, 0x02]))
        let width: UInt32 = 4, height: UInt32 = 2
        var payload = Data(repeating: 0, count: 40)
        put(1, at: 0, in: &payload)
        put(40 + width * height * 3 / 2, at: 4, in: &payload)
        put(width, at: 16, in: &payload)
        put(height, at: 20, in: &payload)
        payload.append(Data(repeating: 128, count: Int(width * height * 3 / 2)))
        let value = try CameraCardWire.validateThumbnail(payload)
        XCTAssertEqual(value.width, 4)
        XCTAssertEqual(value.height, 2)
        XCTAssertEqual(value.pixels.count, 12)
        XCTAssertThrowsError(try CameraCardWire.validateThumbnail(Data(repeating: 0, count: 40)))

        var large = Data(repeating: 0, count: 40)
        let largeWidth: UInt32 = 1024, largeHeight: UInt32 = 768
        put(1, at: 0, in: &large)
        put(40 + largeWidth * largeHeight * 3 / 2, at: 4, in: &large)
        put(largeWidth, at: 16, in: &large)
        put(largeHeight, at: 20, in: &large)
        large.append(Data(repeating: 128, count: Int(largeWidth * largeHeight * 3 / 2)))
        let thumbnail = try CameraCardWire.thumbnailPixels(large)
        XCTAssertEqual(thumbnail.width, 280)
        XCTAssertEqual(thumbnail.height, 210)
        XCTAssertEqual(thumbnail.rgba.count, 280 * 210 * 4)
    }

    func testRejectsUnsafePathsAndHostInjection() throws {
        XCTAssertThrowsError(try CameraCardWire.validatedPath("/storage_internal/DCIM/Camera01/../private.jpg"))
        XCTAssertThrowsError(try CameraCardWire.validatedPath("/storage_internal/DCIM/Camera01/%2fetc.jpg"))
        XCTAssertThrowsError(try CameraCardWire.originalURL(uri: "/storage_internal/DCIM/Camera01/a.jpg", host: "camera.local/evil"))
        let url = try CameraCardWire.originalURL(uri: "/storage_internal/DCIM/Camera01/a.jpg", host: "192.168.42.1")
        XCTAssertEqual(url.absoluteString, "http://192.168.42.1/storage_internal/DCIM/Camera01/a.jpg")
    }

    func testRejectsMalformedOrUnverifiedMediaList() throws {
        XCTAssertThrowsError(try CameraCardWire.parseList(Data([0x0a, 0x05, 0x01])))
        XCTAssertThrowsError(try CameraCardWire.parseList(Data([0x08, 0x00])))
        let malformedPath = stringField(1, "/storage_internal/DCIM/Camera01/../../evil.jpg")
        XCTAssertThrowsError(try CameraCardWire.parseList(bytesField(1, malformedPath)))
    }

    private func varintField(_ field: UInt64, _ value: UInt64) -> Data {
        var result = varint(field << 3); result += varint(value); return result
    }
    private func stringField(_ field: UInt64, _ value: String) -> Data { bytesField(field, Data(value.utf8)) }
    private func bytesField(_ field: UInt64, _ value: Data) -> Data {
        var result = varint((field << 3) | 2); result += varint(UInt64(value.count)); result += value; return result
    }
    private func varint(_ source: UInt64) -> Data {
        var value = source, result = Data()
        repeat {
            var byte = UInt8(value & 0x7f); value >>= 7
            if value != 0 { byte |= 0x80 }
            result.append(byte)
        } while value != 0
        return result
    }
    private func put(_ value: UInt32, at offset: Int, in data: inout Data) {
        for shift in 0..<4 { data[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }
}
