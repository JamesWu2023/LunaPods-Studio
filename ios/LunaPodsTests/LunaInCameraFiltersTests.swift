import XCTest
@testable import LunaPods

final class LunaInCameraFiltersTests: XCTestCase {
    func testMeasuredGetAndSetPhotographyOptionRequests() {
        XCTAssertEqual(LunaFilterProtocol.getFilterOptionsRequest(functionMode: 7), Data([0x08, 18, 0x08, 31, 0x08, 35, 0x08, 104, 0x10, 7]))
        XCTAssertEqual(LunaFilterProtocol.getFilterOptionsRequest(functionMode: 6).suffix(2), Data([0x10, 6]))
        XCTAssertEqual(LunaFilterProtocol.getFilterOptionsRequest(functionMode: 27).suffix(2), Data([0x10, 27]))
        XCTAssertEqual(LunaFilterProtocol.setFilterRequest(.leicaChrome, functionMode: 6), Data([0x08, 18, 0x12, 3, 0x90, 0x01, 36, 0x18, 6]))
        XCTAssertEqual(LunaFilterProtocol.setStrengthRequest(.high, functionMode: 27), Data([0x08, 104, 0x12, 3, 0xC0, 0x06, 3, 0x18, 27]))
    }

    func testFunctionModeUsesTheCurrentCaptureBank() {
        XCTAssertEqual(LunaFilterProtocol.functionMode(from: options(video: nil, photo: 100)), 7)
        XCTAssertEqual(LunaFilterProtocol.functionMode(from: options(video: 11, photo: 100)), 27)
        XCTAssertEqual(LunaFilterProtocol.functionMode(from: options(video: 9, photo: 100)), 21)
        XCTAssertEqual(LunaFilterProtocol.functionMode(from: options(video: 100, photo: nil)), 6)
        XCTAssertEqual(LunaFilterProtocol.functionMode(from: options(video: 100, photo: 8)), 67)
        XCTAssertNil(LunaFilterProtocol.functionMode(from: options(video: 100, photo: 99)))
        XCTAssertFalse(LunaFilterProtocol.sameCaptureMode(options(video: nil, photo: 100), options(video: 11, photo: 100)))
    }

    func testRepeatedOptionTypesAcceptPackedAndUnpackedEncoding() {
        XCTAssertEqual(LunaFilterProtocol.successfulTypes(from: Data([0x08, 18, 0x08, 104])), [18, 104])
        XCTAssertEqual(LunaFilterProtocol.successfulTypes(from: Data([0x0A, 0x02, 18, 104])), [18, 104])
    }

    func testPackedGetOptionTypesEnableFilterSupport() throws {
        let state = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: nil, photo: 100),
            filterResponse: profilePacked(filter: 15, resolution: 24, color: 1, strength: 2)
        ))
        XCTAssertTrue(state.supportsFilterOption)
        XCTAssertTrue(state.supportsStrengthOption)
    }

    func testNormalVideoFilterAvailabilityRequiresKnownModeResolutionAndColor() throws {
        let state = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: nil, photo: 100),
            filterResponse: profile(filter: nil, resolution: 24, color: 1, strength: 2)
        ))
        XCTAssertEqual(state.mode, .normalVideo)
        XCTAssertEqual(state.filter, .original)
        XCTAssertTrue(state.supportsFilter)
        XCTAssertEqual(state.strength, .medium)
    }

    func testUnsupportedModeDolbyVisionAndUnknownResolutionDoNotEnableFilterControl() throws {
        let slowMotion = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: 9, photo: 100), filterResponse: profile(filter: 15, resolution: 24, color: 1, strength: 1)
        ))
        XCTAssertFalse(slowMotion.supportsFilter)

        let dolby = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: nil, photo: 100), filterResponse: profile(filter: 15, resolution: 24, color: 5, strength: 1)
        ))
        XCTAssertFalse(dolby.supportsFilter)

        let dolbyPhoto = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: 100, photo: nil), filterResponse: profile(filter: 15, resolution: nil, color: 5, strength: 1)
        ))
        XCTAssertFalse(dolbyPhoto.supportsFilter)

        let unknownResolution = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: nil, photo: 100), filterResponse: profile(filter: 15, resolution: 220, color: 1, strength: 1)
        ))
        XCTAssertFalse(unknownResolution.supportsFilter)

        let oversizedResolution = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: nil, photo: 100),
            filterResponse: profileRaw(filter: 15, resolution: UInt64.max, color: 1, strength: 1)
        ))
        XCTAssertNil(oversizedResolution.resolution)
        XCTAssertFalse(oversizedResolution.supportsFilter)
        let oversizedMode = optionsRaw(video: UInt64.max, photo: 100)
        XCTAssertNil(LunaFilterProtocol.functionMode(from: oversizedMode))
        XCTAssertNil(LunaFilterProtocol.state(from: oversizedMode, filterResponse: nil))
    }

    func testPureVideoIsLimitedTo4K30AndPhotoFilterUsesOriginalCameraProfile() throws {
        let pure30 = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: 11, photo: 100), filterResponse: profile(filter: 34, resolution: 24, color: 1, strength: 3)
        ))
        XCTAssertEqual(pure30.mode, .pureVideo)
        XCTAssertTrue(pure30.supportsFilter)

        let pure60 = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: 11, photo: 100), filterResponse: profile(filter: 34, resolution: 23, color: 1, strength: 3)
        ))
        XCTAssertFalse(pure60.supportsFilter)

        let photo = try XCTUnwrap(LunaFilterProtocol.state(
            from: options(video: 100, photo: nil), filterResponse: profile(filter: 16, resolution: nil, color: 1, strength: 1)
        ))
        XCTAssertEqual(photo.mode, .photo)
        XCTAssertTrue(photo.supportsFilter)
    }

    func testLeicaFiltersNeverExposeIntensityAndSetResponseRequiresOptionEcho() {
        XCTAssertFalse(InCameraFilter.leicaNatural.hasStrength)
        XCTAssertFalse(InCameraFilter.leicaVivid.hasStrength)
        XCTAssertFalse(InCameraFilter.leicaChrome.hasStrength)
        XCTAssertTrue(InCameraFilter.posFilm.hasStrength)
        XCTAssertEqual(LunaFilterProtocol.successfulTypes(from: Data([0x08, 18])), [18])
        XCTAssertFalse(LunaFilterProtocol.successfulTypes(from: Data([0x08, 104])).contains(18))
    }

    private func options(video: Int?, photo: Int?) -> Data {
        optionsRaw(video: video.map { UInt64($0) }, photo: photo.map { UInt64($0) })
    }

    private func optionsRaw(video: UInt64?, photo: UInt64?) -> Data {
        var value = Data()
        if let video { append(41, video, to: &value) }
        if let photo { append(40, photo, to: &value) }
        var response = Data()
        for type: UInt64 in [1, 40, 41] { append(1, type, to: &response) }
        appendBytes(2, value, to: &response)
        return response
    }

    private func profile(filter: Int?, resolution: Int?, color: Int?, strength: Int?) -> Data {
        profileRaw(filter: filter.map { UInt64($0) }, resolution: resolution.map { UInt64($0) },
                   color: color.map { UInt64($0) }, strength: strength.map { UInt64($0) })
    }

    private func profileRaw(filter: UInt64?, resolution: UInt64?, color: UInt64?, strength: UInt64?) -> Data {
        var value = Data()
        if let filter { append(18, filter, to: &value) }
        if let resolution { append(31, resolution, to: &value) }
        if let color { append(35, color, to: &value) }
        if let strength { append(104, strength, to: &value) }
        var response = Data()
        for type: UInt64 in [18, 31, 35, 104] { append(1, type, to: &response) }
        appendBytes(2, value, to: &response)
        return response
    }

    private func profilePacked(filter: Int?, resolution: Int?, color: Int?, strength: Int?) -> Data {
        let value = profileRawValue(filter: filter.map { UInt64($0) }, resolution: resolution.map { UInt64($0) },
                                    color: color.map { UInt64($0) }, strength: strength.map { UInt64($0) })
        var response = Data([0x0A, 0x04, 18, 31, 35, 104])
        appendBytes(2, value, to: &response)
        return response
    }

    private func profileRawValue(filter: UInt64?, resolution: UInt64?, color: UInt64?, strength: UInt64?) -> Data {
        var value = Data()
        if let filter { append(18, filter, to: &value) }
        if let resolution { append(31, resolution, to: &value) }
        if let color { append(35, color, to: &value) }
        if let strength { append(104, strength, to: &value) }
        return value
    }

    private func append(_ field: UInt64, _ value: UInt64, to data: inout Data) {
        appendVarint(field << 3, to: &data); appendVarint(value, to: &data)
    }
    private func appendBytes(_ field: UInt64, _ value: Data, to data: inout Data) {
        appendVarint((field << 3) | 2, to: &data); appendVarint(UInt64(value.count), to: &data); data.append(value)
    }
    private func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while value >= 0x80 { data.append(UInt8(value & 0x7f) | 0x80); value >>= 7 }
        data.append(UInt8(value))
    }
}
