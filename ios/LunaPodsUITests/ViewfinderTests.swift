import Network
import XCTest

// A local camera peer exercises the production TCP, HEVC and SwiftUI paths together.
// The test-only keyframe is an FFmpeg-generated 160x90 SMPTE color-bar picture.
private final class TestCamera {
    let listener: NWListener
    private let queue = DispatchQueue(label: "viewfinder-test-peer")
    private var client: NWConnection?
    private var decoder = Ucd2Decoder()
    private var clock: DispatchSourceTimer?
    private var stream = false
    private var recording = false
    private var originals = 0
    private var angle = (pitch: Float(0), yaw: Float(0))
    func pointCamera(yaw: Float) { queue.sync { angle.yaw = yaw } }
    private var gimbal: [Data] = []
    private var recordCommands: [UInt16] = []
    private let key = Data(base64Encoded: "AAAAAUABDAH//wFgAAADAJAAAAMAAAMAHpWYCQAAAAFCAQEBYAAAAwCQAAADAAADAB6gFCBh8mWVmkkyvAWgIAAAAwAgAAADAyEAAAABRAHBcrRiQAAAASgBrx1CLaC576EfuLmjQ2t6foY/oyGDmFBsfmmUzAN67aYns3Wqn1/saqfEU1W5EIwq4pDpUnXJYbboAXu3VTHd9lLPY5s8eUmh1xjsfkBIXdyVkJxb39bMgXY3AAfzu37yck6npy6H9D04nqoD5Bb/8PB17zo/4X6xhUT8AyFLbJFAUwQrNT8sPf7NpSZujl1B3C1vzZFRz503tl2Sl46ORsdzxTbLal7AE1ey0G2ssCddXgW4/Yjd7d4pRjCCl3dfBXLBl5RCTctDwUF/EkILgLVmbp6CQIjiN+HmYg6EhCWfibDEUc37nKnUoAwlMM599ys8P+DUCYL7Zwnlz9R8nxp2o4/cBd1UZcnnEJmbOvXEjFj7Hj79gGWXPar2FiNS6ZrMqQDbycI7cZHrfaKHj8FSg6aQtE7xbVwkD2DuUHR4CGC9/mA=")!

    init() throws { listener = try NWListener(using: .tcp, on: .any) }
    var moves: [Data] { queue.sync { gimbal } }
    var takes: [UInt16] { queue.sync { recordCommands } }
    var originalPhotos: Int { queue.sync { originals } }

    func start(ready: XCTestExpectation) {
        listener.stateUpdateHandler = { state in if case .ready = state { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] link in
            guard let self else { return }
            self.client = link
            link.start(queue: self.queue)
            self.receive(link)
        }
        listener.start(queue: queue)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.12)
        timer.setEventHandler { [weak self] in self?.picture() }
        clock = timer
        timer.resume()
    }
    func stop() { queue.sync { clock?.cancel(); client?.cancel(); listener.cancel() } }

    private func receive(_ link: NWConnection) {
        link.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { return }
            if let data {
                if data.starts(with: LunaUcd2Protocol.tcpPreface) {
                    self.write(LunaUcd2Protocol.heartbeat(sequence: 1))
                }
                for frame in self.decoder.push(data) where frame.checksumValid {
                    guard let cmd = frame.command, let id = frame.requestID else { continue }
                    var body = Data()
                    switch cmd {
                    case 1: self.stream = true
                    case 2: self.stream = false
                    case 3: self.originals += 1
                    case 8: body = Data([0x12, 3, 0xc8, 2, 100])
                    case 15: body = Data([10, 2, 8, self.recording ? 1 : 0])
                    case 226:
                        self.gimbal.append(frame.body)
                        if frame.body == Data([8,6]) {
                            body = Data([8,0])
                            for (tag, value) in [(UInt8(29), self.angle.pitch), (UInt8(37), self.angle.yaw)] {
                                body.append(tag)
                                for shift in stride(from: 0, to: 32, by: 8) { body.append(UInt8(truncatingIfNeeded: value.bitPattern >> shift)) }
                            }
                        } else if frame.body.starts(with: [8,5,42,10]), frame.body.count == 14 {
                            func number(_ index: Int) -> Float {
                                var bits: UInt32 = 0
                                for i in 0..<4 { bits |= UInt32(frame.body[index+i]) << (i * 8) }
                                return Float(bitPattern: bits)
                            }
                            self.angle = (number(5), number(10))
                            body = Data([8,1])
                        }
                    case 4, 5:
                        self.recordCommands.append(cmd)
                        self.recording = cmd == 4
                        self.write(LunaUcd2Protocol.fileCommand(sequence: 1, command: 8208,
                                   requestID: 0, body: Data([8, self.recording ? 1 : 0])))
                    default: break
                    }
                    self.write(LunaUcd2Protocol.fileCommand(sequence: frame.sequence, command: 200,
                               requestID: id, body: body))
                }
            }
            if !done { self.receive(link) }
        }
    }
    private func write(_ data: Data) { client?.send(content: data, completion: .idempotent) }
    private func picture() {
        guard stream else { return }
        let length = UInt32(9 + key.count)
        var frame = Data([85,67,68,50,1,12,1,1])
        func le(_ n: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        frame.append(contentsOf: le(length))
        frame.append(contentsOf: [32,0,0,0,0,0,0,0,0])
        frame.append(key)
        frame.append(contentsOf: le(LunaUcd2Protocol.checksum(frame)))
        write(frame)
    }
}

final class ViewfinderTests: XCTestCase {
    func testDirectDragReleaseCenterAndRecord() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let peer = try TestCamera()
        defer { peer.stop(); XCUIDevice.shared.orientation = .portrait }
        let ready = expectation(description: "Camera listening")
        peer.start(ready: ready)
        wait(for: [ready], timeout: 5)
        let app = XCUIApplication()
        app.launchArguments = ["-lunaHost", "127.0.0.1", "-lunaPort", "\(try XCTUnwrap(peer.listener.port).rawValue)",
                               "-controlTarget", "lunaDirect", "-autoStartEnabled", "YES"]
        app.launchArguments += ["-interfaceLanguage", "zh-Hans"]
        app.launchArguments += ["-voiceOnOpen", "NO"]
        app.launch()
        let record = app.buttons["Record"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: record)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 15), .completed, app.debugDescription)
        attach(XCUIScreen.main.screenshot(), name: "PortraitViewfinder")

        app.buttons["Photo"].tap()
        app.buttons["travel.capture"].tap()
        XCTAssertTrue(app.staticTexts["Luna confirmed the original-photo shutter. Check the Luna SD card."].waitForExistence(timeout: 8))
        XCTAssertEqual(peer.originalPhotos, 1)
        XCTAssertTrue(app.buttons["viewfinder.microphone"].exists)
        app.buttons["shot.menu"].tap()
        app.buttons["Photo options"].tap()
        app.buttons["Review a preview frame"].tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
        save.tap()
        app.buttons["Keep in Library"].tap()
        app.buttons["Mono"].tap()
        app.buttons["Ask"].tap()
        app.buttons["Suggest angles"].tap()
        XCTAssertTrue(app.buttons["travel.configureAI"].exists)
        app.buttons["Live view"].tap()
        app.buttons["Video"].tap()
        app.buttons["studio.open"].tap()
        XCTAssertTrue(app.buttons["Media actions"].firstMatch.waitForExistence(timeout: 8))
        attach(XCUIScreen.main.screenshot(), name: "SavedFrameLibrary")
        app.buttons["Close"].tap()

        let surface = app.descendants(matching: .any).matching(identifier: "viewfinder.touch").firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 5), app.debugDescription)
        for (x, y) in [(0.85, 0.5), (0.15, 0.5), (0.5, 0.15), (0.5, 0.85)] {
            let start = peer.moves.count
            let origin = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = origin.withOffset(CGVector(dx: (x - 0.5) * 145, dy: (y - 0.5) * 145))
            origin.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.18)
            let stop = LunaUcd2Protocol.gimbalVelocityBody(horizontal: 0, vertical: 0)
            let wantedAxis: UInt8 = x == 0.5 ? 8 : 16
            let positive = x > 0.5 || y < 0.5
            let stopped = expectation(description: "Correct axis and release")
            DispatchQueue.global().async {
                let until = Date().addingTimeInterval(3)
                while Date() < until {
                    let received = Array(peer.moves.dropFirst(start))
                    let rightAxis = received.contains { m in
                        m.count >= 6 && m[3] != 0 && m[4] == wantedAxis && ((m[5] & 1 == 0) == positive)
                    }
                    if rightAxis && received.suffix(2) == [stop, stop] {
                        stopped.fulfill()
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.04)
                }
            }
            wait(for: [stopped], timeout: 4)
        }
        app.buttons["Recenter"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Centered reading")).firstMatch
            .waitForExistence(timeout: 7))
        XCTAssertTrue(peer.moves.contains(Data([8,2])))
        record.tap()
        let stop = app.buttons["Stop recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let screen = app.frame
            return screen.width > screen.height && stop.isHittable &&
                stop.frame.midX > screen.midX && surface.frame.width > screen.width * 0.8
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 10), .completed)
        let screenshot = XCUIScreen.main.screenshot()
        XCTAssertGreaterThan(screenshot.image.size.width, screenshot.image.size.height)
        attach(screenshot, name: "LandscapeRecording")
        stop.tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertEqual(peer.takes, [4,5])
    }

    func testEnglishViewfinderReplaysMarkedAngles() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let peer = try TestCamera()
        defer { peer.stop() }
        let ready = expectation(description: "Camera listening")
        peer.start(ready: ready)
        wait(for: [ready], timeout: 5)
        let app = XCUIApplication()
        app.launchArguments = ["-lunaHost", "127.0.0.1", "-lunaPort", "\(try XCTUnwrap(peer.listener.port).rawValue)",
                               "-controlTarget", "lunaDirect", "-autoStartEnabled", "YES", "-interfaceLanguage", "en"]
        app.launchArguments += ["-voiceOnOpen", "NO"]
        app.launch()
        let record = app.buttons["Record"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: record)], timeout: 15), .completed)
        app.buttons["Move"].tap()
        app.buttons["shot.markStart"].tap()
        XCTAssertTrue(app.staticTexts["Start marked"].waitForExistence(timeout: 4))
        peer.pointCamera(yaw: 12)
        app.buttons["shot.markEnd"].tap()
        XCTAssertTrue(app.staticTexts["End marked"].waitForExistence(timeout: 4))
        app.buttons["shot.replay"].tap()
        XCTAssertTrue(app.staticTexts["Move complete"].waitForExistence(timeout: 12))
        XCTAssertGreaterThan(peer.moves.filter { $0.starts(with: [8,5]) }.count, 12)
    }

    func testLibraryAndFramingControlsUseEnglishWithLegacyPreferences() {
        let app = XCUIApplication()
        app.launchArguments += ["-interfaceLanguage", "zh-Hans"]
        app.launchArguments += ["-voiceOnOpen", "NO"]
        app.launch()
        let tools = app.buttons["shot.menu"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        tools.tap()
        let grid = app.switches["Composition grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        grid.tap()
        grid.tap()
        app.buttons["Done"].tap()
        app.buttons["studio.open"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.import"].exists)
        attach(XCUIScreen.main.screenshot(), name: "EnglishLibrary")
        app.buttons["library.filters"].tap()
        XCTAssertTrue(app.navigationBars["Library settings"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["Close"].tap()
        XCTAssertTrue(tools.waitForExistence(timeout: 5))
    }

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let image = XCTAttachment(screenshot: screenshot)
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

