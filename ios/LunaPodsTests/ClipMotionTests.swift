import CoreVideo
import XCTest
@testable import LunaPods

final class ClipMotionTests: XCTestCase {
    func testDirectionHintsAndRelativeKeyframes() throws {
        XCTAssertEqual(ClipDirectionHint.parse("镜头先向右摇，再轻轻上仰")?.yaw, 1)
        XCTAssertEqual(ClipDirectionHint.parse("镜头先向右摇，再轻轻上仰")?.pitch, 1)
        XCTAssertEqual(ClipDirectionHint.parse("Pan left, then tilt down")?.yaw, -1)
        XCTAssertEqual(ClipDirectionHint.parse("Pan left, then tilt down")?.pitch, -1)

        let returning = [
            ClipKeyframe(time: 0, yaw: 0, pitch: 0),
            ClipKeyframe(time: 1, yaw: 8, pitch: 0),
            ClipKeyframe(time: 2, yaw: 0, pitch: 0)
        ]
        XCTAssertTrue(FilmMoveDirector.valid(returning), "An out-and-back path is still a real move.")
        XCTAssertEqual(try JSONDecoder().decode([ClipKeyframe].self, from: JSONEncoder().encode(returning)), returning)
        let legacyJSON = Data(#"[{"time":0,"yaw":0,"pitch":0},{"time":1,"yaw":8,"pitch":0}]"#.utf8)
        XCTAssertNil(try JSONDecoder().decode([ClipKeyframe].self, from: legacyJSON)[0].zoom)
        XCTAssertFalse(FilmMoveDirector.valid([returning[0], .init(time: 0.5, yaw: 30, pitch: 0)]))
    }

    func testVoiceBuildsChineseEnglishAndSynchronizedPureZoomMoves() throws {
        let chinese = try FilmMoveDirector.local("五秒从1倍变到3倍，先慢后快", previous: [])
        XCTAssertTrue(FilmMoveDirector.valid(chinese))
        XCTAssertEqual(chinese.first?.zoom, 1)
        XCTAssertEqual(chinese.last?.zoom, 3)
        XCTAssertEqual(chinese.first?.zoomEasing, .easeIn)
        XCTAssertEqual(chinese.last?.yaw, 0)
        let spoken = try FilmMoveDirector.local("用五秒从 1 倍放大到 3 倍，先慢后快", previous: [])
        XCTAssertEqual(spoken.last?.zoom, 3)
        XCTAssertEqual(spoken.first?.zoomEasing, .easeIn)

        let english = try FilmMoveDirector.local("zoom from 1x to 3x in five seconds, ease out", previous: [])
        XCTAssertEqual(english.last?.time, 5)
        XCTAssertEqual(english.first?.zoomEasing, .easeOut)

        let synced = try FilmMoveDirector.local("five seconds pan right while zooming from 1x to 3x, ease in", previous: [])
        XCTAssertGreaterThan(synced.last!.yaw, 0)
        XCTAssertEqual(synced.last?.zoom, 3)
    }

    func testZoomRangeRateAndHoldPreservation() throws {
        XCTAssertFalse(FilmMoveDirector.valid([.init(time: 0, yaw: 0, pitch: 0, zoom: 0.9),
                                               .init(time: 5, yaw: 0, pitch: 0, zoom: 3)]))
        XCTAssertFalse(FilmMoveDirector.valid([.init(time: 0, yaw: 0, pitch: 0, zoom: 1),
                                               .init(time: 1, yaw: 0, pitch: 0, zoom: 15)]))
        let zoom = try FilmMoveDirector.local("五秒从1倍变到3倍，先慢后快", previous: [])
        let hold = try FilmMoveDirector.local("最后一秒停住", previous: zoom)
        XCTAssertTrue(FilmMoveDirector.valid(hold))
        XCTAssertEqual(hold.last?.zoom, 3)
        XCTAssertEqual(hold.last?.time, 5)
    }

    func testVisionPreviousToTargetFlowMeansRightAndUpCameraMove() throws {
        let source = try texturedFrame(sceneOffsetX: 0, sceneOffsetY: 0)
        // A camera pan right moves the static scene left; tilting up moves it down.
        let target = try texturedFrame(sceneOffsetX: 8, sceneOffsetY: -8)
        let observed = try ClipMotionAnalyzer.measure(from: source, to: target, elapsed: 1)
        XCTAssertGreaterThan(observed.backgroundSupport, 0.74)
        XCTAssertGreaterThan(observed.keyframe.yaw, 0, "The extracted camera yaw must be positive for a rightward pan.")
        XCTAssertGreaterThan(observed.keyframe.pitch, 0, "The extracted camera pitch must be positive for an upward tilt.")
        XCTAssertLessThan(observed.keyframe.yaw, 8, "The estimate should use pixel displacement, not magnify subpixel flow.")
        XCTAssertLessThan(observed.keyframe.pitch, 8)
    }

    func testCPUFallbackRequiresUniqueTexturedMatchesAndKeepsDirection() throws {
        let source = try texturedFrame(sceneOffsetX: 0, sceneOffsetY: 0)
        let target = try texturedFrame(sceneOffsetX: 8, sceneOffsetY: -8)
        let observed = try ClipMotionAnalyzer.measureCPU(from: source, to: target, elapsed: 1)
        XCTAssertGreaterThan(observed.backgroundSupport, 0.74)
        XCTAssertGreaterThan(observed.keyframe.yaw, 0)
        XCTAssertGreaterThan(observed.keyframe.pitch, 0)
        XCTAssertLessThan(observed.keyframe.yaw, 8)
        XCTAssertLessThan(observed.keyframe.pitch, 8)
    }

    private func texturedFrame(sceneOffsetX: Int, sceneOffsetY: Int) throws -> CVPixelBuffer {
        let width = 320, height = 240, padding = 32
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attributes, &output) == kCVReturnSuccess, let buffer = output,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddress(buffer) else { throw ClipMotionError.unreadable }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let sourceX = x + padding + sceneOffsetX
                let sourceY = y + padding + sceneOffsetY
                let mixed = (sourceX &* 73_856_093) ^ (sourceY &* 19_349_663) ^ (sourceX &* sourceY &* 83_492_791)
                let value = (mixed >> 16) & 255
                let offset = y * row + x * 4
                pixels[offset] = UInt8(value)
                pixels[offset + 1] = UInt8((value * 53 + sourceX * 19) & 255)
                pixels[offset + 2] = UInt8((value * 97 + sourceY * 23) & 255)
                pixels[offset + 3] = 255
            }
        }
        return buffer
    }
}
