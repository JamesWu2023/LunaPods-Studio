import Combine
import Foundation

/// Luna Ultra's *recorded in-camera* filter. These names and values are separate
/// from TravelLook, which changes only a photo copy on the iPhone.
enum InCameraFilter: Int, CaseIterable, Identifiable, Equatable {
    case original = 0
    case leicaNatural = 15
    case leicaVivid = 16
    case leicaChrome = 36
    case posFilm = 34
    case negFilm = 35
    case ccFilm = 26
    case ncFilm = 24
    case fresh = 38
    case cinematic = 37

    var id: Int { rawValue }
    var hasStrength: Bool { ![Self.original, .leicaNatural, .leicaVivid, .leicaChrome].contains(self) }
    var label: String {
        switch self {
        case .original: LP.text("原片 · Original", "Original")
        case .leicaNatural: LP.text("Leica Natural（徕卡自然）", "Leica Natural")
        case .leicaVivid: LP.text("Leica Vivid（徕卡鲜艳）", "Leica Vivid")
        case .leicaChrome: LP.text("Leica Chrome（徕卡经典）", "Leica Chrome")
        case .posFilm: LP.text("Pos Film（正片）", "Pos Film")
        case .negFilm: LP.text("Neg Film（负片）", "Neg Film")
        case .ccFilm: LP.text("CC Film（CC 胶片）", "CC Film")
        case .ncFilm: LP.text("NC Film（NC 胶片）", "NC Film")
        case .fresh: LP.text("Fresh（清新）", "Fresh")
        case .cinematic: LP.text("Cinematic（电影感）", "Cinematic")
        }
    }
}

enum InCameraFilterStrength: Int, CaseIterable, Identifiable {
    case low = 1, medium = 2, high = 3
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .low: LP.text("弱 · Low", "Low")
        case .medium: LP.text("中 · Medium", "Medium")
        case .high: LP.text("强 · High", "High")
        }
    }
}

enum LunaFilterCaptureMode: Equatable {
    case normalVideo, pureVideo, photo, unsupported, unknown
}

struct LunaFilterCameraState: Equatable {
    var mode: LunaFilterCaptureMode
    var functionMode: UInt64?
    var videoSubMode: Int
    var photoSubMode: Int
    var resolution: Int?
    var colorMode: Int?
    var filter: InCameraFilter?
    var strength: InCameraFilterStrength?
    var supportsFilterOption: Bool
    var supportsStrengthOption: Bool

    var supportsFilter: Bool {
        guard supportsFilterOption, colorMode != 5 else { return false }
        switch mode {
        case .photo:
            return colorMode == nil || colorMode == 1 || colorMode == 2
        case .normalVideo, .pureVideo:
            guard colorMode == 1 || colorMode == 2,
                  let resolution, let size = LunaFilterProtocol.supportedResolution(resolution) else { return false }
            if mode == .pureVideo { return size.width <= 3840 && size.fps <= 30 }
            return size.width <= 3840 && size.fps <= 60
        case .unsupported, .unknown:
            return false
        }
    }

    var unavailableMessage: String {
        if !supportsFilterOption {
            return LP.text("相机没有报告机内滤镜选项。", "The camera did not report the in-camera filter option.")
        }
        if colorMode == 5 {
            return LP.text("Dolby Vision 模式不支持机内滤镜。", "In-camera filters are unavailable in Dolby Vision.")
        }
        if (mode == .normalVideo || mode == .pureVideo), resolution.flatMap(LunaFilterProtocol.supportedResolution) == nil {
            return LP.text("无法确认当前分辨率是否支持机内滤镜。", "Could not confirm whether the current resolution supports in-camera filters.")
        }
        return switch mode {
        case .unknown:
            LP.text("无法确认相机拍摄模式，已隐藏机内滤镜。", "Could not confirm the camera mode. In-camera filters are unavailable.")
        case .unsupported:
            LP.text("相机当前拍摄模式不支持机内滤镜。", "In-camera filters are not supported in the current camera mode.")
        case .normalVideo, .pureVideo:
            LP.text("当前分辨率超出机内滤镜支持范围。", "The current resolution is outside the in-camera filter limits.")
        case .photo:
            LP.text("当前照片模式不支持机内滤镜。", "The current photo mode does not support in-camera filters.")
        }
    }
}

/// Minimal protobuf wire support for the two observed Luna photography settings.
enum LunaFilterProtocol {
    static let getOptionsCommand: UInt16 = 8
    static let setPhotographyOptionsCommand: UInt16 = 9
    static let getPhotographyOptionsCommand: UInt16 = 10
    static let rawFormatOption: UInt64 = 25
    enum RawCaptureFormat { case jpegOnly, includesRaw }

    // Insta360 RAW_CAPTURE_TYPE in the standard still-photo bank (6).
    static func rawFormatRead() -> Data {
        var body = Data()
        appendVarintField(1, rawFormatOption, to: &body)
        appendVarintField(2, 6, to: &body)
        return body
    }

    static func enableRawFormat() -> Data {
        setRequest(optionType: rawFormatOption, valueField: rawFormatOption, value: 1, functionMode: 6)
    }

    static func rawCaptureFormat(_ data: Data) -> RawCaptureFormat? {
        guard successfulTypes(from: data).contains(rawFormatOption),
              let inner = ProtoWire.parse(data)?.messages[2]?.first.flatMap(ProtoWire.parse) else { return nil }
        // A confirmed protobuf default is OFF. An unrecognised enum is never evidence of RAW.
        switch inner.varint(Int(rawFormatOption)) ?? 0 {
        case 0: return .jpegOnly
        case 1, 4, 6: return .includesRaw
        default: return nil
        }
    }
    static let gammaModeOption: UInt64 = 18
    static let recordResolutionOption: UInt64 = 31
    static let colorModeOption: UInt64 = 35
    static let filterStrengthOption: UInt64 = 104

    private static let modeAndResolutionOptionTypes: [UInt64] = [1, 40, 41]
    private static let filterOptionTypes: [UInt64] = [18, 31, 35, 104]

    static func getModeAndResolutionRequest() -> Data {
        modeAndResolutionOptionTypes.reduce(into: Data()) { appendVarintField(1, $1, to: &$0) }
    }

    static func exposureRead(_ bank: UInt64) -> Data {
        var data = Data()
        appendBytesField(1, Data([7, bank == 6 ? 20 : 21]), to: &data)
        appendVarintField(2, bank, to: &data)
        return data
    }

    struct Exposure: Equatable {
        let bias: Int?
        let program: UInt64?
        let iso: Int?
        let shutter: Double?
    }

    static func exposure(_ data: Data, bank: UInt64) -> Exposure? {
        let types = successfulTypes(from: data)
        let field = bank == 6 ? 20 : 21
        guard let bytes = ProtoWire.parse(data)?.messages[2]?.first, let fields = ProtoWire.parse(bytes) else { return nil }
        let raw = fields.varint(7) ?? 0
        guard raw <= 80 else { return nil }
        let ev = raw.isMultiple(of: 2) ? Int(raw / 2) : -Int(raw / 2) - 1
        let exp = types.contains(UInt64(field)) ? fields.messages[field]?.first.flatMap(ProtoWire.parse) : nil
        let iso = exp.flatMap { Int(exactly: $0.varint(2) ?? 0) }
        let shutter = exp?.fixed64[3].map(Double.init(bitPattern:))
        guard shutter?.isFinite != false else { return nil }
        return Exposure(bias: types.contains(7) ? ev : nil, program: exp.map { $0.varint(1) ?? 0 }, iso: iso, shutter: shutter)
    }

    // Official-app single-setting payload shape. Still mode pairs fields 7/77
    // for EV and 20/21 for ISO. The option list scopes which settings change.
    static func exposureWrite(_ setting: CameraAdjustment, before: Exposure, bank: UInt64) -> (Data, [UInt8], Exposure)? {
        guard bank == 6 || bank == 7 else { return nil }
        var types: [UInt8], expected: Exposure
        var fields = [Int: Data]()
        var still = Data(), video = Data()
        switch setting {
        case .bias(let value, let relative):
            guard let current = before.bias, (-40...40).contains(value), before.program != 3 else { return nil }
            let next = max(-40, min(40, relative ? current + value : value))
            types = bank == 6 ? [7,77] : [7]
            if next != 0 { appendVarintField(7, UInt64(next >= 0 ? next * 2 : -next * 2 - 1), to: &fields[7, default: Data()]) }
            if bank == 6 { appendVarintField(77, 1, to: &fields[77, default: Data()]) }
            expected = Exposure(bias: next, program: before.program, iso: before.iso, shutter: before.shutter)
        case .iso(let value):
            guard let prior = before.program, [0,1,2,3,5].contains(prior),
                  value == 0 || (50...12800).contains(value) else { return nil }
            let lockedShutter = prior == 2 || prior == 3
            let program = lockedShutter ? (value == 0 ? 2 : 3) : (value == 0 ? 0 : 1)
            if program != 0 { appendVarintField(1, UInt64(program), to: &video) }
            if value != 0 { appendVarintField(2, UInt64(value), to: &video) }
            if lockedShutter {
                guard let t = before.shutter, t > 0, t <= 60 else { return nil }
                video.append(25)
                var bits = t.bitPattern
                for _ in 0..<8 { video.append(UInt8(truncatingIfNeeded: bits)); bits >>= 8 }
            }
            types = bank == 6 ? [20,21] : [21]
            if bank == 6 { still = video }
            if program == 2 {
                types.append(24)
                appendVarintField(24, 4_294_964_096, to: &fields[24, default: Data()])
            }
            types.append(100)
            appendVarintField(100, 2, to: &fields[100, default: Data()])
            expected = Exposure(bias: before.bias, program: UInt64(program), iso: value, shutter: lockedShutter ? before.shutter : nil)
        }
        appendBytesField(20, still, to: &fields[20, default: Data()])
        appendBytesField(21, video, to: &fields[21, default: Data()])
        appendVarintField(31, 1, to: &fields[31, default: Data()])
        appendVarintField(88, 1, to: &fields[88, default: Data()])
        var body = Data()
        appendBytesField(1, Data(types), to: &body)
        appendBytesField(2, fields.keys.sorted().reduce(into: Data()) { $0.append(fields[$1]!) }, to: &body)
        appendVarintField(3, bank, to: &body)
        return (body, types, expected)
    }

    static func getAFMode(_ bank: UInt64) -> Data {
        var data = Data()
        appendVarintField(1, 93, to: &data)
        appendVarintField(2, bank, to: &data)
        return data
    }

    static func setAFMode(_ mode: UInt64, bank: UInt64) -> Data {
        setRequest(optionType: 93, valueField: 93, value: mode, functionMode: bank)
    }

    static func afMode(_ data: Data) -> UInt64? {
        guard successfulTypes(from: data).contains(93), let inner = ProtoWire.parse(data)?.messages[2]?.first else { return nil }
        return ProtoWire.parse(inner)?.varint(93)
    }

    static func getFilterOptionsRequest(functionMode: UInt64) -> Data {
        var body = Data()
        filterOptionTypes.forEach { appendVarintField(1, $0, to: &body) }
        appendVarintField(2, functionMode, to: &body)
        return body
    }

    static func setFilterRequest(_ filter: InCameraFilter, functionMode: UInt64) -> Data {
        setRequest(optionType: gammaModeOption, valueField: gammaModeOption, value: UInt64(filter.rawValue), functionMode: functionMode)
    }

    static func setStrengthRequest(_ strength: InCameraFilterStrength, functionMode: UInt64) -> Data {
        setRequest(optionType: filterStrengthOption, valueField: filterStrengthOption, value: UInt64(strength.rawValue), functionMode: functionMode)
    }

    private static func setRequest(optionType: UInt64, valueField: UInt64, value: UInt64, functionMode: UInt64) -> Data {
        var valueMessage = Data()
        appendVarintField(valueField, value, to: &valueMessage)
        var body = Data()
        appendVarintField(1, optionType, to: &body)
        appendBytesField(2, valueMessage, to: &body)
        appendVarintField(3, functionMode, to: &body)
        return body
    }

    static func functionMode(from optionsResponse: Data) -> UInt64? {
        guard let outer = ProtoWire.parse(optionsResponse),
              let optionsData = outer.messages[2]?.first,
              let options = ProtoWire.parse(optionsData) else { return nil }
        let videoRaw = options.varint(41) ?? 0
        let photoRaw = options.varint(40) ?? 0
        guard let video = intValue(videoRaw), let photo = intValue(photoRaw) else { return nil }
        if photo == 100 && video != 100 {
            switch video {
            case 0: return 7
            case 2: return 2
            case 4: return 12
            case 9: return 21
            case 11: return 27
            default: return nil
            }
        }
        if video == 100 && photo != 100 {
            switch photo {
            case 0: return 6
            case 8: return 67
            default: return nil
            }
        }
        return nil
    }

    static func sameCaptureMode(_ first: Data, _ second: Data) -> Bool {
        guard let firstValues = captureModeValues(from: first),
              let secondValues = captureModeValues(from: second) else { return false }
        return firstValues.video == secondValues.video && firstValues.photo == secondValues.photo
    }

    private static func captureModeValues(from response: Data) -> (video: Int, photo: Int)? {
        guard let outer = ProtoWire.parse(response),
              let nested = outer.messages[2]?.first.flatMap(ProtoWire.parse),
              let video = intValue(nested.varint(41) ?? 0),
              let photo = intValue(nested.varint(40) ?? 0) else { return nil }
        return (video, photo)
    }

    static func state(from optionsResponse: Data, filterResponse: Data?) -> LunaFilterCameraState? {
        guard let outerOptions = ProtoWire.parse(optionsResponse),
              let options = outerOptions.messages[2]?.first.flatMap(ProtoWire.parse) else { return nil }
        let filterOptions: ProtoWire
        let supportedOptions: Set<UInt64>
        if let filterResponse {
            guard let outerFilter = ProtoWire.parse(filterResponse),
                  let parsed = outerFilter.messages[2]?.first.flatMap(ProtoWire.parse) else { return nil }
            filterOptions = parsed
            supportedOptions = Set(outerFilter.repeatedVarints(1))
        } else {
            filterOptions = ProtoWire()
            supportedOptions = []
        }
        guard let video = intValue(options.varint(41) ?? 0),
              let photo = intValue(options.varint(40) ?? 0) else { return nil }
        let mode: LunaFilterCaptureMode
        if photo == 100 && video != 100 {
            mode = video == 0 ? .normalVideo : (video == 11 ? .pureVideo : .unsupported)
        } else if video == 100 && photo != 100 {
            mode = photo == 0 ? .photo : .unsupported
        } else {
            mode = .unknown
        }
        let gamma = filterOptions.varint(18)
        return LunaFilterCameraState(
            mode: mode, functionMode: functionMode(from: optionsResponse), videoSubMode: video, photoSubMode: photo,
            resolution: filterOptions.varint(31).flatMap(intValue),
            colorMode: filterOptions.varint(35).flatMap(intValue),
            filter: gamma.flatMap(intValue).flatMap { InCameraFilter(rawValue: $0) } ?? (gamma == nil ? .original : nil),
            strength: filterOptions.varint(104).flatMap(intValue).flatMap { InCameraFilterStrength(rawValue: $0) },
            supportsFilterOption: supportedOptions.contains(gammaModeOption),
            supportsStrengthOption: supportedOptions.contains(filterStrengthOption)
        )
    }

    static func successfulTypes(from response: Data) -> Set<UInt64> {
        Set(ProtoWire.parse(response)?.repeatedVarints(1) ?? [])
    }

    static func filterValue(from response: Data) -> Int? {
        guard let outer = ProtoWire.parse(response),
              let value = outer.messages[2]?.first.flatMap(ProtoWire.parse) else { return nil }
        guard let raw = value.varint(18) else { return 0 }
        return intValue(raw)
    }

    static func strengthValue(from response: Data) -> Int? {
        guard let outer = ProtoWire.parse(response),
              let value = outer.messages[2]?.first.flatMap(ProtoWire.parse) else { return nil }
        return value.varint(104).flatMap(intValue)
    }

    private static func intValue(_ value: UInt64) -> Int? {
        guard value <= UInt64(Int.max) else { return nil }
        return Int(value)
    }

    static func supportedResolution(_ raw: Int) -> (width: Int, height: Int, fps: Int)? {
        // Only measured entries that satisfy the published 4K/60 rule are
        // allow-listed. Unknown or newly introduced enum numbers stay disabled.
        let known: [Int: (Int, Int, Int)] = [
            23: (3840, 2160, 60), 24: (3840, 2160, 30), 48: (3840, 2160, 25), 49: (3840, 2160, 24), 258: (3840, 2160, 48),
            29: (1920, 1080, 30), 40: (1920, 1080, 60), 52: (1920, 1080, 25), 53: (1920, 1080, 24), 81: (1920, 1080, 50), 260: (1920, 1080, 48),
            38: (2720, 1530, 60), 39: (2720, 1530, 30), 50: (2720, 1530, 25), 51: (2720, 1530, 24),
            41: (2720, 2040, 30), 56: (2720, 2040, 25), 57: (2720, 2040, 24),
            42: (1920, 1440, 30), 58: (1920, 1440, 25), 59: (1920, 1440, 24), 62: (1920, 1440, 60),
            43: (1280, 720, 30), 44: (1280, 960, 30), 45: (1152, 768, 30),
            246: (2688, 1520, 30), 247: (2688, 1520, 25), 248: (2688, 1520, 24), 244: (2688, 1520, 60), 245: (2688, 1520, 50), 331: (2688, 1520, 48),
            435: (3840, 1632, 60), 437: (3840, 1632, 48), 438: (3840, 1632, 30), 439: (3840, 1632, 25), 440: (3840, 1632, 24),
            446: (3072, 3072, 60)
        ]
        return known[raw]
    }

    private static func appendVarintField(_ field: UInt64, _ value: UInt64, to data: inout Data) {
        appendVarint(field << 3, to: &data)
        appendVarint(value, to: &data)
    }

    private static func appendBytesField(_ field: UInt64, _ value: Data, to data: inout Data) {
        appendVarint((field << 3) | 2, to: &data)
        appendVarint(UInt64(value.count), to: &data)
        data.append(value)
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value))
    }
}

private struct ProtoWire {
    var varints: [Int: [UInt64]] = [:]
    var messages: [Int: [Data]] = [:]
    var fixed64: [Int: UInt64] = [:]
    func varint(_ field: Int) -> UInt64? { varints[field]?.last }
    func repeatedVarints(_ field: Int) -> [UInt64] {
        (varints[field] ?? []) + (messages[field] ?? []).flatMap { Self.parsePackedVarints($0) ?? [] }
    }

    static func parse(_ data: Data) -> ProtoWire? {
        var result = ProtoWire()
        var offset = 0
        while offset < data.count {
            guard let key = readVarint(data, offset: &offset), key >> 3 > 0,
                  key >> 3 <= 536_870_911 else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = readVarint(data, offset: &offset) else { return nil }
                result.varints[field, default: []].append(value)
            case 1:
                guard offset + 8 <= data.count else { return nil }
                var bits: UInt64 = 0
                for i in 0..<8 { bits |= UInt64(data[offset+i]) << (8*i) }
                result.fixed64[field] = bits
                offset += 8
            case 2:
                guard let length = readVarint(data, offset: &offset), length <= UInt64(data.count - offset) else { return nil }
                let end = offset + Int(length)
                result.messages[field, default: []].append(Data(data[offset..<end]))
                offset = end
            case 5:
                guard offset + 4 <= data.count else { return nil }; offset += 4
            default: return nil
            }
        }
        return result
    }

    private static func readVarint(_ data: Data, offset: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        let start = offset
        while offset < data.count, offset - start < 10 {
            let byte = data[offset]; offset += 1
            if shift == 63 && byte > 1 { return nil }
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    private static func parsePackedVarints(_ data: Data) -> [UInt64]? {
        var values: [UInt64] = []
        var offset = 0
        while offset < data.count {
            guard let value = readVarint(data, offset: &offset) else { return nil }
            values.append(value)
        }
        return values
    }
}

@MainActor
final class LunaInCameraFilters: ObservableObject {
    typealias Request = @MainActor (UInt16, Data) async throws -> Data

    @Published private(set) var cameraState: LunaFilterCameraState?
    @Published private(set) var isBusy = false
    @Published private(set) var message = LP.text("连接相机并开启实时取景以读取机内滤镜。", "Connect the camera and start live view to read in-camera filters.")
    private var lastRefresh = Date.distantPast

    var currentFilter: InCameraFilter? { cameraState?.filter }
    var supportsFilter: Bool { cameraState?.supportsFilter == true }
    var showsStrength: Bool { supportsFilter && currentFilter?.hasStrength == true && cameraState?.supportsStrengthOption == true }

    func refreshIfNeeded(connected: Bool, live: Bool, idle: Bool, using request: @escaping Request) async {
        guard connected, live, !isBusy, Date().timeIntervalSince(lastRefresh) >= 4 else {
            if !connected || !live {
                cameraState = nil
                message = LP.text("连接相机并开启实时取景以读取机内滤镜。", "Connect the camera and start live view to read in-camera filters.")
            }
            return
        }
        isBusy = true
        defer { isBusy = false; lastRefresh = Date() }
        do {
            let state = try await readState(using: request)
            cameraState = state
            message = state.supportsFilter ? LP.text("已读取相机滤镜状态。", "Camera filter state read.") : state.unavailableMessage
            if !idle { message = LP.text("录像中，机内滤镜已锁定。", "In-camera filters are locked while recording.") }
        } catch {
            cameraState = nil
            message = LP.text("无法读取相机滤镜状态。", "Could not read the camera filter state.")
        }
    }

    @discardableResult
    func apply(_ filter: InCameraFilter, connected: Bool, live: Bool, idle: Bool, using request: @escaping Request) async -> Bool {
        guard connected, live, idle, !isBusy else {
            message = LP.text("请停止录像并保持相机实时取景，再更改机内滤镜。", "Stop recording and keep live view active before changing an in-camera filter.")
            return false
        }
        isBusy = true
        defer { isBusy = false; lastRefresh = Date() }
        do {
            let before = try await readState(using: request)
            guard before.supportsFilter else {
                cameraState = before; message = before.unavailableMessage; return false
            }
            cameraState = before
            guard let functionMode = before.functionMode else {
                message = before.unavailableMessage
                return false
            }
            let response = try await request(LunaFilterProtocol.setPhotographyOptionsCommand,
                LunaFilterProtocol.setFilterRequest(filter, functionMode: functionMode))
            guard LunaFilterProtocol.successfulTypes(from: response).contains(LunaFilterProtocol.gammaModeOption) else {
                message = LP.text("相机未确认此滤镜设置。", "The camera did not acknowledge this filter setting.")
                return false
            }
            let confirmed = try await readBack(expected: before, using: request) { $0.supportsFilter && $0.filter == filter }
            guard let confirmed, confirmed.functionMode == before.functionMode,
                  confirmed.mode == before.mode, confirmed.supportsFilter, confirmed.filter == filter else {
                cameraState = confirmed
                message = LP.text("相机回读的滤镜与所选不一致，未显示为已应用。", "The camera read back a different filter. This change is not marked as applied.")
                return false
            }
            cameraState = confirmed
            message = LP.text("相机滤镜已确认：\(filter.label)", "Camera filter confirmed: \(filter.label)")
            return true
        } catch {
            message = LP.text("滤镜设置失败或未能回读确认。", "Filter setting failed or could not be verified by read-back.")
            return false
        }
    }

    @discardableResult
    func apply(_ strength: InCameraFilterStrength, connected: Bool, live: Bool, idle: Bool, using request: @escaping Request) async -> Bool {
        guard connected, live, idle, !isBusy else {
            message = LP.text("请停止录像并保持相机实时取景，再调整滤镜强度。", "Stop recording and keep live view active before changing filter strength.")
            return false
        }
        isBusy = true
        defer { isBusy = false; lastRefresh = Date() }
        do {
            let before = try await readState(using: request)
            guard before.supportsFilter, before.filter?.hasStrength == true, before.supportsStrengthOption else {
                cameraState = before
                message = before.filter?.hasStrength == false
                    ? LP.text("Leica 滤镜没有强度档位。", "Leica filters do not have intensity levels.")
                    : LP.text("相机当前滤镜不支持强度调节。", "The current camera filter does not support intensity adjustment.")
                return false
            }
            guard let functionMode = before.functionMode else {
                message = before.unavailableMessage
                return false
            }
            let response = try await request(LunaFilterProtocol.setPhotographyOptionsCommand,
                LunaFilterProtocol.setStrengthRequest(strength, functionMode: functionMode))
            guard LunaFilterProtocol.successfulTypes(from: response).contains(LunaFilterProtocol.filterStrengthOption) else {
                message = LP.text("相机未确认此强度设置。", "The camera did not acknowledge this intensity setting.")
                return false
            }
            let confirmed = try await readBack(expected: before, using: request) {
                $0.supportsFilter && $0.filter?.hasStrength == true && $0.strength == strength
            }
            guard let confirmed, confirmed.functionMode == before.functionMode,
                  confirmed.mode == before.mode, confirmed.supportsFilter,
                  confirmed.filter?.hasStrength == true, confirmed.strength == strength else {
                cameraState = confirmed
                message = LP.text("相机回读的强度与所选不一致，未显示为已应用。", "The camera read back a different intensity. This change is not marked as applied.")
                return false
            }
            cameraState = confirmed
            message = LP.text("相机滤镜强度已确认：\(strength.label)", "Camera filter intensity confirmed: \(strength.label)")
            return true
        } catch {
            message = LP.text("强度设置失败或未能回读确认。", "Intensity setting failed or could not be verified by read-back.")
            return false
        }
    }

    func changeExposure(_ setting: CameraAdjustment, stillCurrent: @escaping @MainActor () -> Bool, using request: @escaping Request) async -> (confirmed: Bool, message: String) {
        let traceStart = ValidationTrace.now
        let tracer = ValidationTrace.shared
        var validated = false
        switch setting {
        case .bias(let tenths, let relative):
            tracer.record(.exposure_request, stage: relative ? "relative_ev" : "absolute_ev", values: ["ev": Double(tenths)/10])
        case .iso(let value): tracer.record(.exposure_request, stage: "iso", values: ["iso": Double(value)])
        }
        defer {
            if !validated { tracer.record(.exposure_readback, stage: "unconfirmed", values: ["durationMs": (ValidationTrace.now-traceStart)*1000]) }
        }
        // A periodic filter refresh may already occupy the camera. Let it finish.
        for _ in 0..<15 where isBusy && stillCurrent() { try? await Task.sleep(nanoseconds: 75_000_000) }
        guard stillCurrent(), !isBusy else { return (false, LP.feedback("相机当前不可用，请保持实时取景后再试。", "The camera is busy or live view has closed.")) }
        isBusy = true
        defer { isBusy = false; lastRefresh = Date() }
        do {
            let proto = LunaFilterProtocol.self
            let modes = try await request(proto.getOptionsCommand, proto.getModeAndResolutionRequest())
            guard stillCurrent(), let bank = proto.functionMode(from: modes), [6,7].contains(bank) else {
                return (false, LP.feedback("请切换到普通拍照或普通录像模式。", "Switch the camera to standard photo or standard video mode."))
            }
            func read() async throws -> LunaFilterProtocol.Exposure? {
                let data = try await request(proto.getPhotographyOptionsCommand, proto.exposureRead(bank))
                return proto.exposure(data, bank: bank)
            }
            func currentBank() async throws -> Bool {
                guard stillCurrent() else { return false }
                let check = try await request(proto.getOptionsCommand, proto.getModeAndResolutionRequest())
                return stillCurrent() && proto.sameCaptureMode(modes, check)
            }
            guard let before = try await read(), let (body, types, target) = proto.exposureWrite(setting, before: before, bank: bank) else {
                return (false, LP.feedback("相机当前曝光模式不支持这项调整，或未提供可回读的参数。", "The current exposure mode does not provide that control. In manual exposure, adjust ISO directly."))
            }
            guard try await currentBank() else { throw CancellationError() }
            let writeStart = ValidationTrace.now
            tracer.record(.exposure_write, at: writeStart)
            let ack = try await request(proto.setPhotographyOptionsCommand, body)
            let accepted = proto.successfulTypes(from: ack).contains(UInt64(types[0]))
            tracer.record(.exposure_write_ack, stage: accepted ? "accepted" : "rejected",
                          values: ["durationMs": (ValidationTrace.now-writeStart)*1000])
            guard accepted else {
                return (false, LP.feedback("相机没有确认曝光设置。", "The camera did not acknowledge the exposure setting."))
            }
            for attempt in 0..<8 {
                if attempt > 0 { try await Task.sleep(nanoseconds: 250_000_000) }
                guard stillCurrent() else { throw CancellationError() }
                guard let actual = try await read() else { continue }
                switch setting {
                case .bias:
                    guard let value = actual.bias, value == target.bias else { continue }
                    guard try await currentBank() else { throw CancellationError() }
                    validated = true
                    tracer.record(.exposure_readback, stage: "confirmed_ev", values: ["ev": Double(value)/10,
                                   "durationMs": (ValidationTrace.now-traceStart)*1000])
                    let ev = String(format: "%+.1f", Double(value) / 10)
                    return (true, LP.feedback("相机曝光补偿已确认为 " + ev + " 档。", "Camera exposure compensation confirmed at " + ev + " EV."))
                case .iso(let value):
                    guard actual.program == target.program, actual.iso == value,
                          target.shutter == nil || actual.shutter == target.shutter else { continue }
                    guard try await currentBank() else { throw CancellationError() }
                    validated = true
                    tracer.record(.exposure_readback, stage: "confirmed_iso", values: ["iso": Double(value),
                                   "durationMs": (ValidationTrace.now-traceStart)*1000])
                    let iso = value == 0 ? "Auto" : String(value)
                    return (true, LP.feedback("相机感光度已确认为 " + (value == 0 ? "自动" : iso) + "。", "Camera ISO confirmed at " + iso + "."))
                }
            }
            return (false, LP.feedback("相机收到了请求，回读值还没有变成目标值。", "The camera received the request but did not confirm the requested value."))
        } catch is CancellationError {
            return (false, LP.feedback("相机连接或拍摄模式发生变化，无法确认调整结果。", "The camera connection or shooting mode changed before the setting could be verified."))
        } catch {
            return (false, LP.feedback("曝光调整未确认。", "Exposure change could not be verified.") + " " + error.localizedDescription)
        }
    }


    private func readState(using request: Request) async throws -> LunaFilterCameraState {
        let modes = try await request(LunaFilterProtocol.getOptionsCommand, LunaFilterProtocol.getModeAndResolutionRequest())
        let bank = LunaFilterProtocol.functionMode(from: modes)
        let profile: Data?
        if let bank {
            profile = try await request(LunaFilterProtocol.getPhotographyOptionsCommand,
                LunaFilterProtocol.getFilterOptionsRequest(functionMode: bank))
        } else {
            profile = nil
        }
        let verifiedModes = try await request(LunaFilterProtocol.getOptionsCommand, LunaFilterProtocol.getModeAndResolutionRequest())
        guard LunaFilterProtocol.sameCaptureMode(modes, verifiedModes),
              LunaFilterProtocol.functionMode(from: modes) == LunaFilterProtocol.functionMode(from: verifiedModes),
              let state = LunaFilterProtocol.state(from: verifiedModes, filterResponse: profile) else {
            throw URLError(.cannotParseResponse)
        }
        return state
    }

    private func readBack(expected: LunaFilterCameraState, using request: Request,
                          matches: (LunaFilterCameraState) -> Bool) async throws -> LunaFilterCameraState? {
        var latest: LunaFilterCameraState?
        for attempt in 0..<6 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 300_000_000) }
            let state = try await readState(using: request)
            guard state.functionMode == expected.functionMode,
                  state.mode == expected.mode,
                  state.videoSubMode == expected.videoSubMode,
                  state.photoSubMode == expected.photoSubMode else { return state }
            latest = state
            if matches(state) { return state }
        }
        return latest
    }
}
