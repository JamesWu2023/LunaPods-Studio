import XCTest
@testable import LunaPods

final class ShotMotionTests: XCTestCase {
    private func angle(_ p: Float, _ y: Float) -> Data {
        var body = Data([8, 0])
        for (tag, value) in [(UInt8(29), p), (UInt8(37), y)] {
            body.append(tag)
            for s in stride(from: 0, to: 32, by: 8) { body.append(UInt8(truncatingIfNeeded: value.bitPattern >> s)) }
        }
        return body
    }

    func testAnglesUseMeasuredAxesAndReferencePacket() {
        let pose = GimbalAngle(reply: angle(10,30))
        XCTAssertEqual(pose?.setBody, Data([8,5,42,10,21,0,0,32,65,29,0,0,240,65]))
        XCTAssertEqual(GimbalAngle(reply: Data()), GimbalAngle(pitch: 0, yaw: 0))
        XCTAssertNil(GimbalAngle(reply: Data([0x80])))
        XCTAssertNil(GimbalAngle(reply: angle(.nan, 10)))
        XCTAssertFalse(GimbalAngle(pitch: 0, yaw: -145).allowsPath(to: .init(pitch: 0, yaw: -40)))
        XCTAssertEqual(GimbalAngle(pitch: 0, yaw: 170).distance(to: .init(pitch: 0, yaw: -170)), 20)
    }

    func testFiveSecondClockStartsAfterReturnAndEndsOnMeasuredB() {
        var t = 0.0
        var pose = GimbalAngle(pitch: 0, yaw: 1)
        var sent = [GimbalAngle]()
        var playbackBegan: Double?
        let motion = ShotMotion(now: { t }) { body, reply in
            if body == Data([8,6]) { reply(self.angle(Float(pose.pitch), Float(pose.yaw))); return }
            var response = Data([8,0,29]); response.append(body[5..<9])
            response.append(37); response.append(body[10..<14])
            pose = GimbalAngle(reply: response)!
            sent.append(pose)
            reply(Data([8,1]))
        }
        motion.changed = { state in
            if state.message == LP.text("正在回放运镜", "Replaying move") { playbackBegan = t }
        }
        motion.mark(start: true)
        pose.yaw = 31; motion.mark(start: false)
        motion.play(seconds: 5)
        while motion.state.running && t < 12 {
            t += 0.02; motion.tick()
            if let start = playbackBegan, t - start < 4.8 { XCTAssertLessThan(pose.yaw, 31) }
        }
        XCTAssertNotNil(playbackBegan)
        XCTAssertGreaterThanOrEqual(t - (playbackBegan ?? t), 5)
        XCTAssertLessThan(t - (playbackBegan ?? 0), 5.3)
        XCTAssertGreaterThan(sent.count, 50)
        XCTAssertEqual(pose.yaw, 31, accuracy: 0.02)
        XCTAssertFalse(motion.state.running)
    }

    func testLocalMoveEditsOnlyRequestedAxisAndKeepsFiveSecondClock() throws {
        let first = try FilmMoveDirector.local("pan right then tilt up for five seconds", previous: [])
        XCTAssertEqual(first.last?.time, 5)
        XCTAssertEqual(first[1].pitch, 0)
        let next = try FilmMoveDirector.local("最后一秒停住，仰角小一点", previous: first)
        XCTAssertEqual(next.last?.time, 5)
        XCTAssertEqual(next[next.count-2].time, 4)
        XCTAssertEqual(next.last?.yaw, first.last?.yaw)
        XCTAssertLessThan(next.last!.pitch, first.last!.pitch)
        XCTAssertThrowsError(try FilmMoveDirector.local("orbit the table", previous: []))
    }

    func testReferenceMoveUsesCurrentPoseAndHonoursHoldAndReturn() {
        let plan = [ClipKeyframe(time: 0, yaw: 0, pitch: 0), ClipKeyframe(time: 1, yaw: 10, pitch: 3),
                    ClipKeyframe(time: 2, yaw: 10, pitch: 3), ClipKeyframe(time: 3, yaw: 0, pitch: 0)]
        var t = 0.0
        var pose = GimbalAngle(pitch: 1, yaw: 5)
        let motion = ShotMotion(now: { t }) { body, reply in
            if body == Data([8,6]) { reply(self.angle(Float(pose.pitch), Float(pose.yaw))); return }
            var response = Data([29]); response.append(body[5..<9]); response.append(37); response.append(body[10..<14])
            pose = GimbalAngle(reply: response)!; reply(Data([8,1]))
        }
        motion.playReference(plan)
        while motion.state.running && t < 5 {
            t += 0.05; motion.tick()
            if t > 1.1 && t < 1.9 { XCTAssertEqual(pose, GimbalAngle(pitch: 4, yaw: 15)) }
        }
        XCTAssertFalse(motion.state.running); XCTAssertNil(motion.state.start); XCTAssertNil(motion.state.end)
        XCTAssertEqual(pose, GimbalAngle(pitch: 1, yaw: 5))
        XCTAssertFalse(FilmMoveDirector.valid([plan[0], .init(time: 1, yaw: .nan, pitch: 0)]))
        pose.yaw = -130; motion.playReference(plan)
        XCTAssertFalse(motion.state.running)
    }

    func testReferenceMoveRampsPureZoomAndReadsBackFinalCameraValue() throws {
        var time = 0.0
        var zoom = 1.0
        var yaw: Float = 0, pitch: Float = 0
        var zoomSets = 0
        var inFlight = 0, maxInFlight = 0
        func transact(_ command: UInt16, _ body: Data, _ reply: @escaping (Data?) -> Void) {
            inFlight += 1; maxInFlight = max(maxInFlight, inFlight)
            let response: Data?
            switch command {
            case LunaUcd2Protocol.gimbalCommand:
                if body == Data([8, 6]) { response = angle(pitch, yaw) }
                else {
                    pitch = Float(bitPattern: readUInt32(body, 5))
                    yaw = Float(bitPattern: readUInt32(body, 10))
                    response = Data([8, 1])
                }
            case LunaZoomProtocol.getOptionsCommand:
                response = modeResponse()
            case LunaZoomProtocol.getPhotographyOptionsCommand:
                response = zoomResponse(zoom)
            case LunaZoomProtocol.setPhotographyOptionsCommand:
                zoom = Double(bitPattern: readUInt64(body, 6)); zoomSets += 1
                response = Data([8, 53])
            default:
                response = nil
            }
            inFlight -= 1
            reply(response)
        }
        let motion = ShotMotion(now: { time },
                                send: { body, reply in transact(LunaUcd2Protocol.gimbalCommand, body, reply) },
                                sendCamera: { command, body, reply in transact(command, body, reply) })
        let plan = [
            ClipKeyframe(time: 0, yaw: 0, pitch: 0, zoom: 1, zoomEasing: .easeIn),
            ClipKeyframe(time: 5, yaw: 0, pitch: 0, zoom: 3)
        ]
        XCTAssertTrue(FilmMoveDirector.valid(plan))
        motion.playReference(plan)
        while motion.state.running && time < 8 {
            time += 0.02
            motion.tick()
        }
        XCTAssertFalse(motion.state.running)
        XCTAssertEqual(zoom, 3, accuracy: 0.01)
        XCTAssertGreaterThan(zoomSets, 10)
        XCTAssertEqual(maxInFlight, 1, "Zoom and gimbal traffic must remain serialized.")

        let synchronized = [
            ClipKeyframe(time: 0, yaw: 0, pitch: 0, zoom: 1),
            ClipKeyframe(time: 2, yaw: 2, pitch: 1, zoom: 3)
        ]
        motion.playReference(synchronized)
        while motion.state.running && time < 14 {
            time += 0.02
            motion.tick()
        }
        XCTAssertFalse(motion.state.running)
        XCTAssertEqual(zoom, 3, accuracy: 0.01)
        XCTAssertEqual(yaw, 2, accuracy: 0.05)
        XCTAssertEqual(pitch, 1, accuracy: 0.05)
    }

    private func modeResponse() -> Data {
        var nested = Data()
        append(40, 100, to: &nested)
        var response = Data()
        for type: UInt64 in [1, 40, 41] { append(1, type, to: &response) }
        appendBytes(2, nested, to: &response)
        return response
    }

    private func zoomResponse(_ zoom: Double) -> Data {
        var nested = Data([0xA9, 0x03])
        var bits = zoom.bitPattern
        for _ in 0..<8 { nested.append(UInt8(truncatingIfNeeded: bits)); bits >>= 8 }
        var response = Data([0x08, 53])
        appendBytes(2, nested, to: &response)
        return response
    }

    private func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        var result: UInt32 = 0
        for index in 0..<4 { result |= UInt32(data[offset + index]) << (index * 8) }
        return result
    }

    private func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for index in 0..<8 { result |= UInt64(data[offset + index]) << (index * 8) }
        return result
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

    func testLateRepliesCannotRestoreMarksOrRestartAfterCancel() {
        var receive: ((Data?) -> Void)?
        let motion = ShotMotion(now: { 0 }) { _, reply in receive = reply }
        motion.mark(start: true)
        motion.cancel(clearMarks: true)
        receive?(angle(0, 5))
        XCTAssertNil(motion.state.start)
        motion.mark(start: true); receive?(angle(0, 1))
        motion.mark(start: false); receive?(angle(0, 8))
        motion.play(seconds: 5); motion.tick()
        let stale = receive
        var brakes = 0
        motion.brake = { brakes += 1 }
        motion.cancel()
        stale?(angle(0, 8)); motion.tick()
        XCTAssertFalse(motion.state.running)
        XCTAssertEqual(brakes, 1)
        XCTAssertEqual(motion.state.end?.yaw, 8)
    }
}

