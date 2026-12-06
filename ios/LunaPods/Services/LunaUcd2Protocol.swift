import Foundation

struct Ucd2Frame: Sendable {
    let type: UInt8
    let sequence: UInt8
    let checksumValid: Bool
    let command: UInt16?
    let requestID: UInt16?
    let body: Data
    var mediaTime: UInt64? = nil
    var trackingData: Data? = nil
    var video: Data? = nil
}

struct LunaLimitState: Equatable, Sendable {
    let tiltActive: Bool
    let panActive: Bool

    var anyActive: Bool { tiltActive || panActive }
}

enum LunaUcd2Protocol {
    static let responseCommand: UInt16 = 200
    static let stopLiveStreamCommand: UInt16 = 2
    static let gimbalCommand: UInt16 = 226
    static let ptzStateNotification: UInt16 = 8_302
    static let captureStatusCommand: UInt16 = 15

    private static let magic = Data([0x55, 0x43, 0x44, 0x32])
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var current = UInt32(index) << 24
        for _ in 0..<8 {
            current = (current & 0x8000_0000) != 0
                ? (current << 1) ^ 0x04c1_1db7
                : current << 1
        }
        return current
    }

    private static let checksumTables: [[UInt32]] = {
        var tables = [crcTable]
        for _ in 1..<4 {
            tables.append(tables.last!.map { ($0 << 8) ^ crcTable[Int($0 >> 24)] })
        }
        return tables
    }()

    static func checksum(_ data: Data) -> UInt32 {
        let t = checksumTables
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var value = UInt32.max
            for byte in bytes {
                value = t[0][Int(UInt8(truncatingIfNeeded: value) ^ byte)]
                    ^ t[1][Int((value >> 8) & 255)] ^ t[2][Int((value >> 16) & 255)]
                    ^ t[3][Int(value >> 24)]
            }
            return value
        }
    }

    static let tcpPreface = Data([0x11, 0, 0, 0, 6, 0, 0, 0xaf, 0xfa, 0xaf, 0xfa,
                                  0xaf, 0xfa, 0xaf, 0xfa, 0xaf, 0xfa])

    static func heartbeat(sequence: UInt8) -> Data {
        var packet = header(type: 5, sequence: sequence)
        packet.appendLittleEndian(UInt32(0))
        packet.appendLittleEndian(checksum(packet))
        return packet
    }

    static func streamHello(sequence: UInt8) -> Data {
        var data = header(type: 0x05, sequence: sequence)
        data.append(contentsOf: [0, 0, 0, 0, 0xf6, 0xcc, 0x4f, 0x09])
        return data
    }

    static func readCaptureStatus(sequence: UInt8, requestID: UInt16) -> Data {
        fileCommand(
            sequence: sequence,
            command: captureStatusCommand,
            requestID: requestID,
            body: Data()
        )
    }

    static func stopLiveStream(sequence: UInt8, requestID: UInt16) -> Data {
        fileCommand(
            sequence: sequence,
            command: stopLiveStreamCommand,
            requestID: requestID,
            body: Data()
        )
    }

    static func gimbalVelocity(
        sequence: UInt8,
        requestID: UInt16,
        horizontal: Int,
        vertical: Int
    ) -> Data {
        fileCommand(
            sequence: sequence,
            command: gimbalCommand,
            requestID: requestID,
            body: gimbalVelocityBody(horizontal: horizontal, vertical: vertical)
        )
    }

    static func gimbalRecenter(sequence: UInt8, requestID: UInt16) -> Data {
        fileCommand(
            sequence: sequence,
            command: gimbalCommand,
            requestID: requestID,
            body: Data([0x08, 0x02])
        )
    }

    static func gimbalVelocityBody(horizontal: Int, vertical: Int) -> Data {
        // User testing verified the extended range is useful. Keep one finite
        // continuous -70...70 envelope for both axes; software angle limits
        // and the camera's 8302 notification remain the independent stops.
        let horizontal = min(70, max(-70, horizontal))
        let vertical = min(70, max(-70, vertical))
        var nested = Data()
        if vertical != 0 {
            nested.append(0x08)
            nested.append(encodeSigned(Int32(vertical)))
        }
        if horizontal != 0 {
            nested.append(0x10)
            nested.append(encodeSigned(Int32(horizontal)))
        }

        var body = Data([0x08, 0x01, 0x12])
        body.append(encodeVarint(UInt64(nested.count)))
        body.append(nested)
        return body
    }

    static func decodeLimitState(_ body: Data) -> LunaLimitState? {
        var offset = 0
        var tilt = false
        var pan = false

        while offset < body.count {
            guard let key = readVarint(body, offset: &offset) else { return nil }
            let field = Int(key >> 3)
            let wire = Int(key & 0x07)
            guard field > 0 else { return nil }

            switch wire {
            case 0:
                guard let value = readVarint(body, offset: &offset) else { return nil }
                if field == 2 { tilt = value != 0 }
                if field == 3 { pan = value != 0 }
            case 1:
                guard offset + 8 <= body.count else { return nil }
                offset += 8
            case 2:
                guard let length = readVarint(body, offset: &offset),
                      length <= UInt64(Int.max),
                      offset + Int(length) <= body.count else { return nil }
                offset += Int(length)
            case 5:
                guard offset + 4 <= body.count else { return nil }
                offset += 4
            default:
                return nil
            }
        }
        return LunaLimitState(tiltActive: tilt, panActive: pan)
    }

    private static func header(type: UInt8, sequence: UInt8) -> Data {
        var data = magic
        data.append(contentsOf: [0x01, 0x0c, type, sequence])
        return data
    }

    static func fileCommand(
        sequence: UInt8,
        command: UInt16,
        requestID: UInt16,
        body: Data
    ) -> Data {
        var content = Data()
        content.appendLittleEndian(command)
        content.append(0x02)
        content.appendLittleEndian(requestID)
        content.appendLittleEndian(UInt32(0x8000))
        content.append(body)

        var frame = header(type: 0x04, sequence: sequence)
        frame.appendLittleEndian(UInt32(content.count))
        frame.append(content)
        frame.appendLittleEndian(checksum(frame))
        return frame
    }

    private static func encodeSigned(_ value: Int32) -> Data {
        let signed = Int64(value)
        let zigzag = UInt64(bitPattern: (signed << 1) ^ (signed >> 63))
        return encodeVarint(zigzag)
    }

    static func encodeVarint(_ value: UInt64) -> Data {
        var remaining = value
        var data = Data()
        repeat {
            var byte = UInt8(remaining & 0x7f)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            data.append(byte)
        } while remaining != 0
        return data
    }

    private static func readVarint(_ data: Data, offset: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        let start = offset
        while offset < data.count, offset - start < 10 {
            let byte = data[offset]
            offset += 1
            value |= UInt64(byte & 0x7f) << shift
            if (byte & 0x80) == 0 { return value }
            shift += 7
        }
        return nil
    }
}

struct Ucd2Decoder {
    private var buffer = Data()

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    mutating func push(_ chunk: Data) -> [Ucd2Frame] {
        buffer.append(chunk)
        var frames: [Ucd2Frame] = []
        let magic = [UInt8(0x55), 0x43, 0x44, 0x32]
        var cursor = 0
        while buffer.count - cursor >= 12 {
            if buffer[cursor] != magic[0] || buffer[cursor+1] != magic[1] ||
                buffer[cursor+2] != magic[2] || buffer[cursor+3] != magic[3] {
                guard let found = buffer.range(of: Data(magic), in: cursor+1..<buffer.count) else {
                    cursor = buffer.count-3
                    break
                }
                cursor = found.lowerBound
            }
            guard buffer.count-cursor >= 12, let declared = buffer.uint32LittleEndian(at: cursor+8) else { break }
            if declared > 16*1024*1024 { cursor += 4; continue }
            let start = cursor+12, end = start+Int(declared)
            guard buffer.count >= end+4 else { break }
            let type = buffer[cursor+6]
            let valid = type == 5 || buffer.uint32LittleEndian(at: end) == LunaUcd2Protocol.checksum(buffer[cursor..<end])
            var command: UInt16?, requestID: UInt16?, mediaTime: UInt64?
            var body = Data(), tracking: Data?, video: Data?
            if type == 4, declared >= 9 {
                command = buffer.uint16LittleEndian(at: start)
                requestID = buffer.uint16LittleEndian(at: start+3)
                body = Data(buffer[start+9..<end])
            } else if type == 1, valid, declared > 9 {
                var timestamp: UInt64 = 0
                for index in 0..<8 {
                    timestamp |= UInt64(buffer[start + 1 + index]) << (8 * index)
                }
                mediaTime = timestamp
                if buffer[start] == 0x85 { tracking = Data(buffer[start+9..<end]) }
                if buffer[start] == 0x20 { video = Data(buffer[start+9..<end]) }
            }
            frames.append(Ucd2Frame(type: type, sequence: buffer[cursor+7], checksumValid: valid,
                                    command: command, requestID: requestID, body: body,
                                    mediaTime: mediaTime, trackingData: tracking, video: video))
            cursor = end+4
        }
        if cursor == buffer.count { buffer.removeAll(keepingCapacity: true) }
        else if cursor > 0 { buffer = Data(buffer.dropFirst(cursor)) }
        return frames
    }
}

private extension Data {
    mutating func appendLittleEndian(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendLittleEndian(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }

    func uint16LittleEndian(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func uint32LittleEndian(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
