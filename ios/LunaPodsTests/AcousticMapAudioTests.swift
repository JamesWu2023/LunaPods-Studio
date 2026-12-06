import XCTest
#if canImport(UIKit)
import AVFAudio
#endif
@testable import LunaPods

final class AcousticMapAudioTests: XCTestCase {
    private func tone(_ direction: Double = 0, _ meters: Double = 1, stereo: Bool = true,
                      family: AcousticFamily = .surface, color: AcousticColor? = nil) throws -> AcousticMapTone {
        try XCTUnwrap(AcousticMapTone(direction: direction, meters: meters, stereo: stereo, family: family, color: color))
    }

    func testInvalidInputYieldsNoCue() {
        for (direction, distance) in [(Double.nan, 1.0), (.infinity, 1), (0, .nan), (0, .infinity), (0, 0), (0, -1)] {
            XCTAssertNil(AcousticMapTone(direction: direction, meters: distance, stereo: true, family: .surface))
        }
    }

    func testClampedStereoMirrorsAndRetainsBothChannels() throws {
        let left = try tone(-10).render()
        let right = try tone(10).render()
        let mono = try tone(-1, stereo: false).render()
        var loud: Float = 0
        var quiet: Float = 0
        var mirrorError: Float = 0
        var monoError: Float = 0
        for i in left.left.indices {
            mirrorError = max(mirrorError, abs(left.left[i] - right.right[i]), abs(left.right[i] - right.left[i]))
            monoError = max(monoError, abs(mono.left[i] - mono.right[i]))
            loud = max(loud, abs(left.left[i]))
            quiet = max(quiet, abs(left.right[i]))
        }
        XCTAssertLessThan(mirrorError, 0.00001)
        XCTAssertLessThan(monoError, 0.00001)
        XCTAssertGreaterThan(quiet, 0.01)
        XCTAssertGreaterThan(loud, quiet * 2)
        XCTAssertLessThanOrEqual(loud, 0.16)
    }

    func testRangeChangesSpeedAndLevelWithinFixedBounds() throws {
        let near = try tone(0, 0.1)
        let middle = try tone(0, 1.5)
        let far = try tone(0, 100)
        XCTAssertEqual(near.secondPulse, 0.14, accuracy: 0.00001)
        XCTAssertLessThan(near.secondPulse, middle.secondPulse)
        XCTAssertLessThan(middle.secondPulse, far.secondPulse)
        XCTAssertEqual(far.secondPulse, 0.33, accuracy: 0.00001)
        XCTAssertGreaterThan(near.peak, middle.peak)
        XCTAssertGreaterThan(middle.peak, far.peak)
        for family in AcousticFamily.allCases {
            let cue = try tone(0, 4, family: family)
            let samples = cue.render().left
            let gap = Int(0.12 * AcousticMapTone.sampleRate)..<Int(cue.secondPulse * AcousticMapTone.sampleRate)
            XCTAssertTrue(gap.allSatisfy { samples[$0] == 0 })
            XCTAssertLessThan(samples.count, Int(0.45 * AcousticMapTone.sampleRate))
        }
    }

    func testSingleEarAddsOneTwoOrThreeCenteredClicksBeforeUnmodifiedCues() throws {
        let directions = [-0.65, 0.0, 0.8]
        for (i, direction) in directions.enumerated() {
            let reference = try tone(direction, stereo: false).render()
            let cue = try XCTUnwrap(AcousticMapTone(direction: direction, meters: 1, stereo: true,
                                                   family: .surface, singleEar: true))
            let output = cue.render()
            XCTAssertEqual(output.left, output.right)
            let prefix = output.left.count - reference.left.count
            XCTAssertGreaterThan(prefix, 0)
            XCTAssertEqual(Array(output.left.suffix(reference.left.count)), reference.left)
            let chunks = stride(from: 0, to: prefix, by: 240).map { start in
                output.left[start..<min(prefix,start+240)].contains { abs($0) > 0.001 }
            }
            let pulses = chunks.indices.filter { chunks[$0] && ($0 == 0 || !chunks[$0-1]) }
            XCTAssertEqual(pulses.count, i+1)
        }
    }

    func testColorIntervalsInRenderedSignal() throws {
        let cases: [(AcousticColor, Double, Double)] = [
            (.red, 520, 7), (.yellow, 520, 4), (.green, 520, 0), (.blue, 520, -7),
            (.neutral, 520, -3), (.dark, 330, 0), (.light, 780, 0)
        ]
        for (color, base, semitones) in cases {
            let cue = try tone(color: color)
            let samples = cue.render().left
            let pulse = Int(0.075 * AcousticMapTone.sampleRate)
            let offset = Int(cue.secondPulse * AcousticMapTone.sampleRate)
            func upwardCrossings(_ start: Int) -> Double {
                Double((1..<pulse).filter { i in samples[start + i - 1] <= 0 && samples[start + i] > 0 }.count)
            }
            XCTAssertEqual(upwardCrossings(0), base * 0.075, accuracy: 1.1)
            XCTAssertEqual(upwardCrossings(offset), base * pow(2, semitones / 12) * 0.075, accuracy: 1.1)
        }
    }

    func testFamiliesRetainDifferentWaveformsAtIdenticalPitch() throws {
        var fingerprints = Set<[Int]>()
        for family in AcousticFamily.allCases {
            let cue = try tone(family: family, color: .green)
            XCTAssertEqual(cue.firstHz, 520)
            let channel = cue.render().left
            let samples = [97, 285, 507, 763, 1081].map { Int(channel[$0] * 10_000) }
            fingerprints.insert(samples)
        }
        XCTAssertEqual(fingerprints.count, 4)
    }

    #if canImport(UIKit)
    @MainActor
    func testRouteAndInterruptionInvalidateWithoutAutoResume() {
        let center = NotificationCenter()
        let audio = AcousticMapAudio(notifications: center)
        var interruptions = 0
        audio.onInterruption = { interruptions += 1 }
        center.post(name: AVAudioSession.routeChangeNotification, object: nil,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        center.post(name: AVAudioSession.routeChangeNotification, object: nil,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue])
        center.post(name: AVAudioSession.routeChangeNotification, object: nil,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue])
        audio.isExpectedVoiceRoute = { true }
        center.post(name: AVAudioSession.routeChangeNotification, object: nil,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        center.post(name: AVAudioSession.mediaServicesWereLostNotification, object: nil)
        XCTAssertEqual(interruptions, 3)
    }
    #endif

    private let rectangle = [
        CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.9, y: 0.2),
        CGPoint(x: 0.9, y: 0.6), CGPoint(x: 0.1, y: 0.6)
    ]

    func testOutlineCanonicalStartClockwiseAndUniformTraversal() throws {
        let tone = try XCTUnwrap(AcousticOutlineTone(vertices: rectangle))
        let reversed = [rectangle[2], rectangle[1], rectangle[0], rectangle[3], rectangle[2]]
        let same = try XCTUnwrap(AcousticOutlineTone(vertices: reversed))
        XCTAssertEqual(tone.vertices, same.vertices)
        var edge = 0
        let checkpoints: [(Double, CGPoint)] = [
            (0, rectangle[0]), (1.0/6, CGPoint(x: 0.5, y: 0.2)),
            (1.0/3, rectangle[1]), (0.5, rectangle[2]), (1, rectangle[0])
        ]
        for (progress, point) in checkpoints {
            let actual = tone.point(at: progress, edge: &edge)
            XCTAssertEqual(actual.x, point.x, accuracy: 0.00001)
            XCTAssertEqual(actual.y, point.y, accuracy: 0.00001)
        }
    }

    func testRejectsAmbiguousDegenerateAndOffscreenOutlines() {
        let bowtie = [rectangle[0], rectangle[2], rectangle[1], rectangle[3]]
        let tiny = [CGPoint.zero, CGPoint(x: 0.001, y: 0), CGPoint(x: 0.001, y: 0.001)]
        for points in [[CGPoint](), Array(rectangle.prefix(2)), bowtie, tiny,
                       rectangle + [rectangle[1]], [rectangle[0]] + rectangle,
                       rectangle + [CGPoint(x: -0.01, y: 0.5)], rectangle + [CGPoint(x: CGFloat.nan, y: 0)]] {
            XCTAssertNil(AcousticOutlineTone(vertices: points))
        }
    }

    func testRenderedOutlineSwapsEarsAndLowersPitchAcrossRectangle() throws {
        let path = try XCTUnwrap(AcousticOutlineTone(vertices: rectangle))
        let stereo = path.render(stereo: true)
        let mono = path.render(stereo: false)
        XCTAssertEqual(stereo.left.count, Int(0.8 * AcousticPCM.sampleRate))
        XCTAssertEqual(mono.left, mono.right)
        XCTAssertEqual(stereo.left.first, 0)
        XCTAssertEqual(stereo.left.last, 0)
        func energy(_ channel: [Float], at fraction: Double) -> Float {
            let start = Int(fraction * Double(channel.count))
            return channel[start..<(start+400)].reduce(0) { $0 + abs($1) }
        }
        XCTAssertGreaterThan(energy(stereo.left, at: 0.04), energy(stereo.right, at: 0.04))
        XCTAssertLessThan(energy(stereo.left, at: 0.40), energy(stereo.right, at: 0.40))
        func cycles(_ fraction: Double) -> Int {
            let start = Int(fraction * Double(mono.left.count))
            return (start..<(start+1_800)).filter { mono.left[$0] <= 0 && mono.left[$0+1] > 0 }.count
        }
        XCTAssertGreaterThan(cycles(0.08), cycles(0.6) + 9)
    }
}
