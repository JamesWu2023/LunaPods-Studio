import Foundation
import AVFoundation
import CoreImage
import Vision

private final class LatePersonDetector: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func detects(_ image: CIImage, width: CGFloat, box: CGRect) -> [CGRect] {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        // The first attempt sees neither a full-frame body nor a local body.
        return calls > 2 && image.extent.width == width ? [box] : []
    }
}

@main struct TrackedVideo {
    static func main() async throws {
        let video = AVURLAsset(url:URL(fileURLWithPath:"testing/0.8.18/pedestrians.mp4"))
        let track = try await video.loadTracks(withMediaType:.video)[0]
        let reader = try AVAssetReader(asset:video)
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(output); guard reader.startReading() else { throw FollowFailure.stale }
        let follower = FollowSequence(), memory = SubjectAppearance()
        // Rightmost pedestrian in black and blue. Landmarks measured in a 480 × 360 contact sheet.
        let seed = CGRect(x:418.0/480,y:1-231.0/360,width:28.0/480,height:69.0/360)
        let landmarks: [Int:CGPoint] = [0:CGPoint(x:432,y:196),19:CGPoint(x:378,y:163),39:CGPoint(x:365,y:135)]
        var count = 0, boxes = 0, weak = 0, partial = 0, mismatches = 0, checked = 0
        var errors = [Double](), longestContradiction = 0, consecutiveContradictions = 0, continuity = 0
        var negativeChecks = 0, wrongReturns = 0
        // Independently exercise the camera's return proposal and the phone's
        // full-frame fallback. Neither memory sees any frames during the gap.
        let returnMemory = SubjectAppearance()
        var previousNative: (CGRect, Double)?, previousSearch: (CGRect, Double)?
        var nativeReturnFrame: Int?, searchReturnFrame: Int?, wrongSearchReturns = 0
        var nativeMatches = 0, candidates = 0, frozenNegativeChecks = 0, frozenFalseMatches = 0
        var scanTimesMS: [Double] = []
        while let sample = output.copyNextSampleBuffer(), let pixels = CMSampleBufferGetImageBuffer(sample) {
            if count == 0 { try await follower.startLocal(pixels,box:seed) }
            do {
                if case let .tracked(rect) = try await follower.frame(pixels) {
                    boxes += 1
                    let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    if count == 0 {
                        for freeze in [false, true] {
                            let detector = LatePersonDetector()
                            let width = CGFloat(CVPixelBufferGetWidth(pixels))
                            let late = SubjectAppearance { detector.detects($0, width: width, box: rect) }
                            _ = await late.compare(pixels, box: rect, at: 0.1, returning: false)
                            let first = await late.hasPersonMemory()
                            if freeze { await late.freeze() }
                            for stamp in [0.35, 0.60, 0.85, 1.10] {
                                _ = await late.compare(pixels, box: rect, at: stamp, returning: false)
                            }
                            let later = await late.hasPersonMemory()
                            precondition(!first && later == !freeze, "Retry once clean and close enrollment on freeze.")
                        }
                    }
                    if count <= 6 {
                        _ = await returnMemory.compare(pixels, box: rect, at: time, returning: false)
                    }
                    if count == 7 { await returnMemory.freeze() }
                    if count >= 22 {
                        if case .match = await returnMemory.compare(pixels, box: rect, at: time, returning: true) {
                            nativeMatches += 1
                            if let last = previousNative, nativeReturnFrame == nil,
                               SubjectTracklet.confirmsReturn(rect, after: last.0, elapsed: time - last.1) { nativeReturnFrame = count }
                            previousNative = (rect, time)
                        } else { previousNative = nil }
                        if count >= 30 {
                            let distractor = CGRect(x: 303.0/480, y: 1-157.0/360, width: 18.0/480, height: 57.0/360)
                            frozenNegativeChecks += 1
                            if case .match = await returnMemory.compare(pixels, box: distractor, at: time, returning: true) {
                                frozenFalseMatches += 1
                            }
                            let verified = await returnMemory.verifiesPersonReturn(pixels, box: distractor)
                            precondition(!verified, "A competing walker must fail camera confirmation.")
                        }
                        let scanBegan = ProcessInfo.processInfo.systemUptime
                        let proposal = await returnMemory.locate(pixels, near: nil)
                        let scanSeconds = ProcessInfo.processInfo.systemUptime - scanBegan
                        scanTimesMS.append(1000 * scanSeconds)
                        if let proposal {
                            candidates += 1
                            if let last = previousSearch,
                               SubjectTracklet.confirmsReturn(proposal, after: last.0, elapsed: time - last.1) {
                                if ZoomIdentity.intersection(proposal, rect) >= 0.4 {
                                    // Production rejects a stale result before asking the camera to move.
                                    if searchReturnFrame == nil, scanSeconds < 0.45,
                                       await returnMemory.verifiesPersonReturn(pixels, box: rect) {
                                        searchReturnFrame = count
                                    }
                                } else { wrongSearchReturns += 1 }
                            }
                            previousSearch = (proposal, time)
                        } else { previousSearch = nil }
                    }
                    if let pt = landmarks[count] {
                        errors.append(hypot(rect.midX-pt.x/480,rect.midY-(1-pt.y/360)))
                    }
                    if count % 4 == 0 {
                        checked += 1
                        switch await memory.compare(pixels,box:rect,at:Double(count)*0.1,returning:false) {
                        case .partial: partial += 1; consecutiveContradictions = 0
                        case .different: mismatches += 1; consecutiveContradictions += 1
                        case .continuous: continuity += 1; consecutiveContradictions = 0
                        default: consecutiveContradictions = 0
                        }
                        longestContradiction = max(longestContradiction,consecutiveContradictions)
                        // At the end of the clip the second dark-coated walker stands near x=313.
                        // Also check grass and the van. Re-entry requires the original strict evidence.
                        if count >= 28 {
                            for wrong in [CGRect(x:0.02,y:0.05,width:0.07,height:0.17),CGRect(x:0.84,y:0.84,width:0.09,height:0.09),CGRect(x:0.63,y:0.55,width:0.05,height:0.16)] {
                                negativeChecks += 1
                                if case .match = await memory.compare(pixels,box:wrong,at:Double(count)*0.1,returning:true) { wrongReturns += 1 }
                            }
                        }
                    }
                }
            } catch FollowFailure.lost { weak += 1 }
            count += 1
        }
        let enrolled = await returnMemory.hasPersonMemory()
        let sortedTimes = scanTimesMS.sorted()
        let scanP95 = sortedTimes.isEmpty ? 0 : sortedTimes[Int(ceil(Double(sortedTimes.count) * 0.95)) - 1]
        let report = "personMemory=\(enrolled) nativeMatches=\(nativeMatches) fullFrameCandidates=\(candidates) nativeReturn=\(String(describing: nativeReturnFrame)) globalReturn=\(String(describing: searchReturnFrame)) wrongGlobal=\(wrongSearchReturns) frozenFalse=\(frozenFalseMatches)/\(frozenNegativeChecks) false=\(wrongReturns)/\(negativeChecks) consecutiveContradictions=\(longestContradiction) landmarks=\(errors)"
        FileHandle.standardError.write(Data(("OCCLUSION_REPLAY " + report + " scanP95MS=\(scanP95)\n").utf8))
        guard enrolled, nativeReturnFrame != nil, searchReturnFrame != nil, wrongSearchReturns == 0,
              frozenNegativeChecks >= 8, frozenFalseMatches == 0 else {
            throw NSError(domain: "Pedestrian return after withheld frames", code: 1)
        }
        guard longestContradiction < 2 && wrongReturns == 0 && checked >= 9 && reader.status == .completed && count == 40 && boxes >= 35 && errors.count == 3 && errors.allSatisfy({ $0 < 0.10 }) else {
            throw NSError(domain:"Real pedestrian tracking",code:1,userInfo:[NSLocalizedDescriptionKey:"\(boxes)/\(count) boxes, center errors \(errors)"])
        }
        let row: [String:Any] = ["returnEvidence": report, "searchP95MSOnMac": scanP95, "withheldFrameRange": [7, 21], "frames":count,"trackedBoxes":boxes,"weakFrames":weak,"continuity":continuity,"longestContradiction":longestContradiction,"negativeReturnsTested":negativeChecks,"falseReturns":wrongReturns,"identitySamples":checked,"partialEvidence":partial,"differentEvidence":mismatches,"centerErrorsNormalized":errors,"target":"Rightmost walking pedestrian, one unoccluded 4 s clip. iPhone vision code on Mac; no physical motor."]
        try JSONSerialization.data(withJSONObject:row,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
        print("TRACKED_VIDEO",row)
    }
}
