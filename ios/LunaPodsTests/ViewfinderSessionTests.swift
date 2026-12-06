import XCTest
import CoreMedia
@testable import LunaPods

final class ViewfinderSessionTests: XCTestCase {
    private func reply(_ body: [UInt8] = []) -> Result<Ucd2Frame, Error> {
        .success(Ucd2Frame(type: 4, sequence: 1, checksumValid: true, command: 200, requestID: 1, body: Data(body)))
    }

    func testRouterAVCKeyframeRecoversWithCachedHeaders() throws {
        func nal(_ base64: String) throws -> Data {
            Data([0, 0, 0, 1]) + (try XCTUnwrap(Data(base64Encoded: base64)))
        }
        let headers = try nal("Z2QACqzZSWwEQAAAAwBAAAAMg8SJZYA=") + nal("aOvjyyLA")
        let picture = try nal("ZYiEACv//vZzfCVyWNLofPk=")
        var samples = PreviewSamples()
        let first = try XCTUnwrap(samples.build(headers + picture))
        let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(first))
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_H264)
        XCTAssertEqual(CMVideoFormatDescriptionGetDimensions(format).width, 32)
        samples.requireKeyframe()
        XCTAssertNotNil(samples.build(picture))
        samples = PreviewSamples()
        XCTAssertNil(samples.build(picture))
    }

    func testStalledDisplayUsesBoundedPreviewOnlyRecovery() throws {
        var time = 1.0
        var commands: [UInt16] = []
        var pendingStop: LunaCameraSession.Reply?
        let camera = LunaCameraSession(now: { time }) { code, _, _, done in
            commands.append(code)
            if code == 2 { pendingStop = done }
            else { done(self.reply()) }
        }
        camera.connected()
        for deadline in [4.0, 10, 22] {
            time = deadline
            camera.receiveVideo(Data([1]), at: time)
            let before = commands.filter { $0 == 1 }.count
            camera.tick(at: time)
            XCTAssertEqual(commands.filter { $0 == 1 }.count, before)
            let stop = try XCTUnwrap(pendingStop)
            pendingStop = nil
            stop(reply())
            XCTAssertEqual(commands.filter { $0 == 1 }.count, before + 1)
        }
        time = 100
        camera.tick(at: time)
        XCTAssertNil(pendingStop)
        XCTAssertEqual(commands.filter { $0 == 118 }.count, 1)
        XCTAssertTrue(Set(commands).isSubset(of: [118, 1, 2, 15]))
    }

    func testLatePreviewStopCannotReopenHiddenOrDisconnectedCamera() throws {
        var requests: [(UInt16, LunaCameraSession.Reply)] = []
        let camera = LunaCameraSession { cmd, _, _, done in requests.append((cmd, done)) }
        camera.connected()
        requests[0].1(reply())
        camera.retry()
        let stop = try XCTUnwrap(requests.last)
        XCTAssertEqual(stop.0, 2)
        camera.setVisible(false)
        camera.disconnected()
        stop.1(reply())
        XCTAssertNil(camera.previewID)
        XCTAssertEqual(requests.count, 3)
    }

    func testDoubleTapMapsVisiblePixelsAndIgnoresLetterboxing() throws {
        let screen = CGSize(width: 300, height: 600)
        XCTAssertNil(SubjectFraming.selection(at: CGPoint(x: 50, y: 50), sourceAspect: 2, canvas: screen, fill: false))
        for fill in [true, false] {
            let point = CGPoint(x: 150, y: 275)
            let box = try XCTUnwrap(SubjectFraming.selection(at: point, sourceAspect: 2, canvas: screen, fill: fill))
            let overlay = SubjectFraming.overlay(box, sourceAspect: 2, canvas: screen, fill: fill)
            XCTAssertEqual(overlay.midX, point.x, accuracy: 0.001)
            XCTAssertEqual(overlay.midY, point.y, accuracy: 0.001)
            XCTAssertEqual(SubjectFraming.command(for: box, style: .custom, anchor: CGPoint(x: box.midX, y: box.midY)), .stopped)
        }
    }

    func testReleaseRequiresANewTouchEvenAfterDelayedRefresh() {
        let id = UUID(), old = UUID()
        var lease = ManualStick()
        let command = ManualStick.command(x: -1, y: -1)
        XCTAssertLessThan(command.horizontal, 0)
        XCTAssertGreaterThan(command.vertical, 0)
        XCTAssertEqual(ManualStick.command(x: 0.05, y: 0), .stopped)
        lease.update(id: id, command: command, began: true, at: 2)
        XCTAssertTrue(lease.isFresh(at: 2.2))
        XCTAssertFalse(lease.isFresh(at: 2.4))
        XCTAssertFalse(lease.release(id: old))
        XCTAssertTrue(lease.release(id: id))
        lease.update(id: id, command: command, began: false, at: 3)
        XCTAssertNil(lease.id)
    }

    func testLeavingDuringWakeCannotStartPreviewLater() {
        var requests: [(UInt16, LunaCameraSession.Reply)] = []
        let camera = LunaCameraSession { code, _, _, finish in requests.append((code, finish)) }
        camera.connected()
        XCTAssertEqual(requests.map(\.0), [118])
        camera.setVisible(false)
        requests[0].1(reply())
        XCTAssertNil(camera.previewID)
        XCTAssertEqual(requests.map(\.0), [118])
        camera.setVisible(true)
        requests[1].1(reply())
        XCTAssertEqual(requests.map(\.0), [118,118,1])
        camera.setVisible(false)
        XCTAssertEqual(requests.last?.0, 2)
        requests[2].1(reply())
        XCTAssertNil(camera.previewID)
    }

    func testRecordingRequiresCameraStateAndIgnoresStaleRead() {
        var requests: [(UInt16, LunaCameraSession.Reply)] = []
        var states: [CameraRecording] = []
        let camera = LunaCameraSession { cmd, _, _, done in requests.append((cmd, done)) }
        camera.onEvent = { if case .recording(let s) = $0 { states.append(s) } }
        camera.connected()
        camera.tick(at: 10)
        requests.last!.1(reply([10,2,8,0]))
        camera.toggleRecording(at: 11)
        camera.toggleRecording(at: 11.1)
        XCTAssertEqual(requests.filter { $0.0 == 4 }.count, 1)
        requests.last!.1(reply())
        XCTAssertEqual(states.last, .starting)
        camera.tick(at: 12)
        let previousPoll = requests.last!.1
        camera.observeNotice(Data([8,1]))
        previousPoll(reply([10,2,8,0]))
        XCTAssertEqual(states.last, .recording)
        camera.toggleRecording(at: 13)
        XCTAssertEqual(requests.last?.0, 5)
        camera.disconnected()
        requests.last!.1(reply())
        XCTAssertEqual(states.last, .unknown)
    }

    func testRecordingCuesFollowConfirmedCommandAndExternalStateChanges() {
        var requests: [(UInt16, LunaCameraSession.Reply)] = []
        var cues: [RecordingCue] = []
        let camera = LunaCameraSession { command, _, _, finish in requests.append((command, finish)) }
        camera.onEvent = { if case .recordingCue(let cue) = $0 { cues.append(cue) } }

        camera.connected()
        requests[0].1(reply())
        camera.tick(at: 1)
        requests.last!.1(reply([10, 2, 8, 0]))
        XCTAssertTrue(camera.isConfirmedIdle)
        XCTAssertTrue(cues.isEmpty, "The initial idle snapshot is only a baseline.")

        camera.toggleRecording(at: 2)
        requests.last!.1(reply())
        XCTAssertTrue(cues.isEmpty, "An ACK is not confirmation that recording started.")
        camera.observeNotice(Data([8, 1]))
        XCTAssertEqual(cues, [.started])
        camera.observeNotice(Data([8, 1]))
        XCTAssertEqual(cues, [.started], "Repeated state notifications must not repeat the cue.")

        camera.observeNotice(Data([8, 0]))
        XCTAssertEqual(cues, [.started, .stopped], "A camera-side button transition is announced.")
        camera.disconnected()
        camera.connected()
        requests.last!.1(reply())
        camera.tick(at: 3)
        requests.last!.1(reply([10, 2, 8, 1]))
        XCTAssertEqual(cues, [.started, .stopped], "Reconnection snapshots establish a new baseline.")
    }

    func testRecordingTimeoutProducesOnlyOneUncertainCue() {
        var requests: [(UInt16, LunaCameraSession.Reply)] = []
        var cues: [RecordingCue] = []
        let camera = LunaCameraSession { command, _, _, finish in requests.append((command, finish)) }
        camera.onEvent = { if case .recordingCue(let cue) = $0 { cues.append(cue) } }
        camera.connected()
        requests[0].1(reply())
        camera.tick(at: 1)
        requests.last!.1(reply([10, 2, 8, 0]))
        camera.toggleRecording(at: 2)
        camera.tick(at: 10)
        XCTAssertEqual(cues, [.uncertain])
        camera.disconnected()
        XCTAssertEqual(cues, [.uncertain])
    }

    func testInvalidStatusAndOtherCaptureModesNeverEnableRecord() {
        XCTAssertNil(CameraFields.recording(Data([10,127,8]), notification: false))
        XCTAssertNil(CameraFields.recording(Data([8,128]), notification: true))
        XCTAssertEqual(CameraFields.recording(Data([8,4]), notification: true), .busy)
        XCTAssertEqual(CameraFields.recording(Data([10,0]), notification: false), .idle)
    }

    func testOriginalPhotoUsesSingleShutterWhileIdleAndNeverDuringRecording() throws {
        var requests: [(UInt16, Data, LunaCameraSession.Reply)] = []
        let camera = LunaCameraSession { code, body, _, finish in requests.append((code, body, finish)) }
        camera.connected()
        requests[0].2(reply())
        requests.last!.2(reply())
        camera.observeNotice(Data([8, 0]))
        let stream = try XCTUnwrap(camera.previewID)
        var outcomes: [PhotoShutterResult] = []
        camera.takePhoto(stream: stream) { outcomes.append($0) }
        XCTAssertEqual(requests.last?.0, 8)
        requests.last!.2(reply([0x12, 3, 0xc8, 2, 100]))
        XCTAssertEqual(requests.last?.0, 10)
        requests.last!.2(reply([8, 25, 18, 3, 0xc8, 1, 1]))
        let shutter = requests.last!
        XCTAssertEqual(shutter.0, 3)
        XCTAssertTrue(shutter.1.isEmpty)
        camera.takePhoto(stream: stream) { outcomes.append($0) }
        XCTAssertEqual(outcomes.last, .unavailable)
        shutter.2(reply())
        XCTAssertEqual(outcomes.last, .originalAcknowledged(directoryBeforeShutter: nil))
        camera.observeNotice(Data([8, 1]))
        camera.takePhoto(stream: stream) { outcomes.append($0) }
        XCTAssertEqual(outcomes.last, .unavailable)
        XCTAssertEqual(requests.filter { $0.0 == 3 }.count, 1)
    }

    func testSplitVideoAndCorruptVideoCannotMasqueradeAsCommands() {
        var packet = Data([85,67,68,50,1,12,1,7,15,0,0,0,32,1,0,0,0,0,0,0,0,0,0,0,1,38,1])
        var crc = LunaUcd2Protocol.checksum(packet).littleEndian
        withUnsafeBytes(of: &crc) { packet.append(contentsOf: $0) }
        var damaged = packet
        damaged[damaged.count - 1] ^= 0x80
        var decoder = Ucd2Decoder()
        XCTAssertTrue(decoder.push(packet.prefix(10)).isEmpty)
        let frames = decoder.push(packet.dropFirst(10) + damaged)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].video, Data([0,0,0,1,38,1]))
        XCTAssertNil(frames[0].requestID)
        XCTAssertNil(frames[1].video)
        XCTAssertFalse(frames[1].checksumValid)
    }
}

