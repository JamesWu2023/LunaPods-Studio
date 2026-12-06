import UIKit
import XCTest

final class AcousticPracticeTests: XCTestCase {
    func testBlockedDemoDisablesRoutePlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-interfaceLanguage", "zh-Hans"]
        app.launchArguments += ["-voiceOnOpen", "NO"]
        app.launch()
        let controls = app.buttons["shot.menu"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        controls.tap()
        let open = app.buttons["map.open"]
        for _ in 0..<5 where !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 10), app.debugDescription)
        open.tap()
        let route = app.buttons["map.route"]
        XCTAssertTrue(route.waitForExistence(timeout: 6), app.debugDescription)
        route.tap()
        let play = app.buttons["route.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(play.isEnabled)
        let blocked = app.buttons["route.layout.blocked"]
        XCTAssertTrue(blocked.waitForExistence(timeout: 6), app.debugDescription)
        blocked.tap()
        XCTAssertTrue(app.staticTexts["route.blocked"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(play.isEnabled)
        let right = app.buttons["route.layout.right"]
        XCTAssertTrue(right.waitForExistence(timeout: 4), app.debugDescription)
        right.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed, app.debugDescription)
    }

    func testPracticeCanBeUsedWithoutDepthHardwareOrPermissions() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-interfaceLanguage", "zh-Hans"]
        app.launchArguments += ["-voiceOnOpen", "NO"]
        app.launch()
        let controls = app.buttons["shot.menu"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        controls.tap()
        let open = app.buttons["map.open"]
        for _ in 0..<5 where !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        app.buttons["map.practice"].tap()
        XCTAssertTrue(app.staticTexts["map.status"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["map.status"].label.contains("Practice scene"))
        XCTAssertTrue(app.buttons["map.listen"].exists)
        XCTAssertTrue(app.buttons["Plane outline"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "AcousticPractice"
        shot.lifetime = .keepAlways
        add(shot)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let listen = app.buttons["map.listen"]
        XCTAssertTrue(listen.waitForExistence(timeout: 6), app.debugDescription)
        let sideBySide = NSPredicate { _, _ in
            let screen = app.frame
            return screen.width > screen.height && listen.isHittable && listen.frame.midX > screen.midX
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: sideBySide, object: app)], timeout: 12), .completed, app.debugDescription)
        listen.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["map.result"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, app.debugDescription)
        let image = app.screenshot().image
        let targetSize = CGSize(width: max(image.size.width, image.size.height),
                                height: min(image.size.width, image.size.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let normalized = UIGraphicsImageRenderer(size: targetSize, format: format).image { context in
            let alreadyOriented = [.left, .right, .leftMirrored, .rightMirrored].contains(image.imageOrientation)
            if image.size.width >= image.size.height || alreadyOriented {
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            } else {
                context.cgContext.translateBy(x: targetSize.width, y: 0)
                context.cgContext.rotate(by: .pi / 2)
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }
        XCTAssertGreaterThan(normalized.size.width, normalized.size.height)
        let landscape = XCTAttachment(image: normalized)
        landscape.name = "AcousticComparison"
        landscape.lifetime = .keepAlways
        add(landscape)
        app.buttons["map.stop"].tap()
        XCTAssertTrue(app.buttons["map.practice"].waitForExistence(timeout: 6), app.debugDescription)
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 4), app.debugDescription)
        close.tap()
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
    }
}
