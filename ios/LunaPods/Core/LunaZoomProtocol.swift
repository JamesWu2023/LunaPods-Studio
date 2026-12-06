import Foundation

enum LunaZoomProtocol {
    static let getOptionsCommand: UInt16 = 8
    static let setPhotographyOptionsCommand: UInt16 = 9
    static let getPhotographyOptionsCommand: UInt16 = 10
    static let zoomOption: UInt64 = 53

    static func modeRequest() -> Data { LunaFilterProtocol.getModeAndResolutionRequest() }

    static func getRequest(functionMode: UInt64) -> Data {
        var body = Data()
        appendVarintField(1, zoomOption, to: &body)
        appendVarintField(2, functionMode, to: &body)
        return body
    }

    static func setRequest(_ zoom: Double, functionMode: UInt64) -> Data? {
        guard zoom.isFinite, (1...15).contains(zoom) else { return nil }
        var value = Data()
        appendVarint((zoomOption << 3) | 1, to: &value)
        var bits = zoom.bitPattern
        for _ in 0..<8 { value.append(UInt8(truncatingIfNeeded: bits)); bits >>= 8 }
        var body = Data()
        appendVarintField(1, zoomOption, to: &body)
        appendBytesField(2, value, to: &body)
        appendVarintField(3, functionMode, to: &body)
        return body
    }

    static func optionTypes(from response: Data) -> Set<UInt64> {
        guard let fields = ZoomWire.parse(response) else { return [] }
        return Set(fields.repeatedVarints(1))
    }

    static func zoom(from response: Data) -> Double? {
        guard optionTypes(from: response).contains(zoomOption),
              let outer = ZoomWire.parse(response),
              let value = outer.bytes[2]?.first,
              let fields = ZoomWire.parse(value),
              let bits = fields.fixed64[53]?.last else { return nil }
        let zoom = Double(bitPattern: bits)
        guard zoom.isFinite, (1...15).contains(zoom) else { return nil }
        return zoom
    }

    private static func appendVarintField(_ field: UInt64, _ value: UInt64, to data: inout Data) {
        appendVarint(field << 3, to: &data); appendVarint(value, to: &data)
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

private struct ZoomWire {
    var varints: [Int: [UInt64]] = [:]
    var bytes: [Int: [Data]] = [:]
    var fixed64: [Int: [UInt64]] = [:]

    func repeatedVarints(_ field: Int) -> [UInt64] {
        (varints[field] ?? []) + (bytes[field] ?? []).flatMap { Self.packed($0) ?? [] }
    }

    static func parse(_ data: Data) -> ZoomWire? {
        var result = ZoomWire()
        var offset = 0
        while offset < data.count {
            guard let key = readVarint(data, offset: &offset), key >> 3 > 0, key >> 3 <= 536_870_911 else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = readVarint(data, offset: &offset) else { return nil }
                result.varints[field, default: []].append(value)
            case 1:
                guard offset + 8 <= data.count else { return nil }
                var value: UInt64 = 0
                for byteIndex in 0..<8 { value |= UInt64(data[offset + byteIndex]) << (byteIndex * 8) }
                result.fixed64[field, default: []].append(value)
                offset += 8
            case 2:
                guard let count = readVarint(data, offset: &offset), count <= UInt64(data.count - offset) else { return nil }
                let end = offset + Int(count)
                result.bytes[field, default: []].append(Data(data[offset..<end]))
                offset = end
            case 5:
                guard offset + 4 <= data.count else { return nil }
                offset += 4
            default: return nil
            }
        }
        return result
    }

    private static func packed(_ data: Data) -> [UInt64]? {
        var values = [UInt64](), offset = 0
        while offset < data.count {
            guard let value = readVarint(data, offset: &offset) else { return nil }
            values.append(value)
        }
        return values
    }

    private static func readVarint(_ data: Data, offset: inout Int) -> UInt64? {
        var value: UInt64 = 0, shift: UInt64 = 0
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
}
