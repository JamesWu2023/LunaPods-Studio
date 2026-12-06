import Foundation
import AVFoundation
import CoreImage
import Vision

@main struct LiveLookTests {
    static let fixtures = URL(fileURLWithPath:"testing/0.8.18")
    static let output = URL(fileURLWithPath:CommandLine.arguments[1])
    static let engine = MyLookRenderer()
    static let neutral = MyLookValues(warmth:0,colour:0,muteBackground:0,strength:0)
    static let muted = MyLookValues(warmth:0,colour:0,muteBackground:0.8,strength:1)
    static func milliseconds() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    static func verify(_ condition: Bool, _ message: @autoclosure () -> String = "Unexpected result", line: Int = #line) {
        guard condition else {
            FileHandle.standardError.write(Data("My Look regression failed at line \(line): \(message())\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func preferences() {
        let suite = UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        var book = MyLookBook(defaults:defaults), index = 0
        for scene in LookScene.allCases { for scale in LookScale.allCases {
            let scope = LookScope(scene:scene,scale:scale)
            verify(book.values(for:scope).strength == 0)
            var setting = muted
            index += 1; setting.strength = Double(index)/10
            book.update(setting,for:scope); book.remember(scope)
        } }
        let own = LookScope(scene:.portrait,scale:.wide)
        book.update(neutral,for:own)
        let reload = MyLookBook(defaults:defaults)
        verify(reload.saved.count == 9 && reload.values(for:own).strength == 0.3)
        var detector = LookScopeDetector()
        verify(detector.observe(own) == nil && detector.observe(own) == nil && detector.observe(own) == own)
        verify(MyLookVoice.parse("背景再淡一点。") == .muted && MyLookVoice.parse("Tone down the background.") == .muted)
        let old = Data(#"{"warmth":0.1,"colour":0,"muteBackground":0,"strength":0.8}"#.utf8)
        verify((try? JSONDecoder().decode(MyLookValues.self,from:old))?.strength == 0.8)
        verify(MyLookVoice.parse("More depth of field, brighter subject, and more contrast.") == .adjust([.deeperFocus,.brighterSubject,.moreContrast]))
        verify(MyLookVoice.parse("Could you please make the subject a little brighter?") == .adjust([.brighterSubject]))
        verify(MyLookVoice.parse("提亮主体，然后提高对比度") == .adjust([.brighterSubject,.moreContrast]))
        verify(MyLookVoice.parse("Don't increase contrast") == nil && MyLookVoice.parse("What is depth of field?") == nil)
    }

    static func adjust(_ words: String, _ current: MyLookValues) throws -> MyLookValues {
        switch MyLookVoice.parse(words) {
        case .globalTone(let tone): return tone.applied(to: current)
        case .adjust(let edits): return LiveLookAdjustment.applying(edits, to: current)
        default: throw PortraitError.verification
        }
    }

    static func spokenPreview(_ input: CIImage, portrait: PortraitFrame, scope: LookScope) throws {
        func frame(_ values: MyLookValues, subject: CGRect? = nil, singlePerson: Bool = false) throws -> CIImage {
            CIImage(cgImage:try engine.render(input,scope:scope,values:values,maxEdge:max(input.extent.width,input.extent.height),subject:subject,singlePerson:singlePerson).image)
        }
        func measure(_ image: CIImage) throws -> PortraitMetrics {
            try PortraitFrame.measure(image,mask:portrait.mask,face:portrait.face,bounds:image.extent).0
        }
        let original = try frame(neutral), stats = try measure(original)
        let brighter = try adjust("brighter subject",neutral), lifted = try measure(frame(brighter))
        verify(lifted.face > stats.face + 0.012 && abs(lifted.background-stats.background) < lifted.face-stats.face)
        let lost = try measure(frame(brighter,subject:.null))
        verify(abs(lost.face-stats.face) < 0.001)
        let contrasted = try engine.render(input, scope: scope, values: adjust("more contrast",neutral),
                                           maxEdge: max(input.extent.width,input.extent.height), verifyAgainst: neutral)
        // Expanding the midtone spread can leave average face and background luma unchanged.
        verify((contrasted.meanRGBChange ?? 0) >= 1, "Contrast did not change the rendered portrait: \(String(describing: contrasted.meanRGBChange))")
        let contrast = try measure(CIImage(cgImage: contrasted.image))
        let soft = try adjust("less depth of field",brighter)
        let softStats = try measure(frame(soft))
        let deeper = try adjust("more depth of field",soft)
        let deepStats = try measure(frame(deeper))
        verify(softStats.texture < deepStats.texture && abs(deepStats.face-lifted.face) < 0.002)
        let atLimit = try adjust("more depth of field",neutral)
        verify(atLimit == neutral)
        let combined = LiveLookAdjustment.applying([.brighterSubject,.darkerBackground],to:neutral)
        let visual = try measure(frame(combined,singlePerson:true))
        verify(visual.face > stats.face + 0.012 && visual.background < stats.background - 0.012)
        print("LIVE_VISUAL_PIXELS", "face \(stats.face) -> \(visual.face)", "background \(stats.background) -> \(visual.background)")
        print("VOICE_PREVIEW", "face luma",stats.face,lifted.face,"background",stats.background,lifted.background,
              "contrast face",contrast.face,"background texture shallow/deep",softStats.texture,deepStats.texture)
    }
    static func pair(_ a: CIImage,_ b: CIImage) -> CIImage {
        b.transformed(by:CGAffineTransform(translationX:a.extent.width,y:0)).composited(over:a)
    }
    static func save(_ image: CIImage,_ name: String) throws {
        try engine.context.writeJPEGRepresentation(of:image,to:output.appendingPathComponent(name),colorSpace:MyLookRenderer.space)
    }
    static func draftOnRealFrame(_ input: CIImage, scope: LookScope, saveAs name: String? = nil) throws -> [String: Double] {
        func render(_ edit: MyLookValues, against prior: MyLookValues) throws -> MyLookRenderer.Frame {
            try engine.render(input,scope:scope,values:edit,maxEdge:960,verifyAgainst:prior)
        }
        let draft = neutral.freshBrightDraft()
        let start = milliseconds()
        let fresh = try render(draft,against:neutral)
        let draftMS = milliseconds() - start
        let freshChange = fresh.meanRGBChange ?? 0
        verify(freshChange >= 1, "Expected a visible fresh and bright edit.")
        var original = draft
        original.strength = 0
        let originalFrame = try render(original,against:neutral)
        verify(originalFrame.meanRGBChange == 0, "0% strength must match the unfiltered image.")
        let unchanged = try render(draft,against:draft)
        verify((unchanged.meanRGBChange ?? .infinity) < 0.1, "An unchanged look must not produce a success receipt.")
        var half = draft
        half.strength /= 2
        let halfChange = try render(half,against:neutral).meanRGBChange ?? 0
        verify(halfChange > 0.5 && halfChange < freshChange)

        guard case .globalTone(let tone)? = MyLookVoice.parse("反差高一点") else { throw PortraitError.verification }
        let moreContrast = tone.applied(to:draft)
        verify(moreContrast.brightness == draft.brightness && moreContrast.fade == draft.fade)
        let followed = try render(moreContrast,against:draft)
        var brighter = moreContrast; brighter.brightness += 0.18
        let brightness = try render(brighter,against:moreContrast).meanRGBChange ?? 0
        var faded = brighter; faded.fade += 0.32
        let fade = try render(faded,against:brighter).meanRGBChange ?? 0
        let contrast = followed.meanRGBChange ?? 0
        verify(min(brightness,fade,contrast) >= 1, "Rendered RGB deltas. Brightness: \(brightness), fade: \(fade), contrast: \(contrast).")
        if let name {
            try save(pair(CIImage(cgImage:originalFrame.image),CIImage(cgImage:fresh.image)),name)
        }
        return ["draftRGB":freshChange,"halfStrengthRGB":halfChange,"originalRGB":0,
                "contrastRGB":contrast,"brightnessRGB":brightness,"fadeRGB":fade,"withVerificationMS":draftMS]
    }

    static func still(_ name: String, landscape: Bool = false) throws -> [String:Any] {
        let dir = landscape ? fixtures : URL(fileURLWithPath:"testing/0.8.17")
        let url = dir.appendingPathComponent(name), bytes = try Data(contentsOf:url)
        let input = try PortraitFrame.image(bytes)
        let scope = LookScope(scene:landscape ? .landscape : .portrait,scale:landscape ? .wide : .medium)
        let edge = max(input.extent.width,input.extent.height)
        let baseline = try engine.render(input,scope:scope,values:neutral,maxEdge:edge)
        let fresh = try engine.render(input,scope:scope,values:.baseline(scope),maxEdge:edge)
        func rgba(_ bitmap: CGImage) -> [UInt8] {
            let w = bitmap.width, h = bitmap.height
            var data = [UInt8](repeating:0,count:w*h*4)
            data.withUnsafeMutableBytes {
                engine.context.render(CIImage(cgImage:bitmap),toBitmap:$0.baseAddress!,rowBytes:w*4,bounds:CGRect(x:0,y:0,width:w,height:h),format:.RGBA8,colorSpace:MyLookRenderer.space)
            }
            return data
        }
        guard rgba(baseline.image) == rgba(fresh.image) else { throw PortraitError.verification }
        let start = milliseconds()
        let edited = try engine.render(input,scope:scope,values:muted,maxEdge:edge,detectScope:true)
        let dt = milliseconds()-start
        let before = CIImage(cgImage:baseline.image), after = CIImage(cgImage:edited.image)
        let plate = pair(before,after)
        let factor = min(1,1280/plate.extent.width)
        try save(plate.transformed(by:CGAffineTransform(scaleX:factor,y:factor)),name+"-comparison.jpg")
        var row: [String:Any] = ["file":name,"originalDefaultPixelMatch":true,"detected":edited.detected?.key ?? "unknown","protected":edited.protectionAvailable,"fullSizeRenderMs":dt]
        if !landscape {
            let portrait = try PortraitFrame.analyse(bytes,hint:nil,side:nil)
            try spokenPreview(input,portrait:portrait,scope:scope)
            let (original,_) = try PortraitFrame.measure(before,mask:portrait.mask,face:portrait.face,bounds:before.extent)
            let (filtered,_) = try PortraitFrame.measure(after,mask:portrait.mask,face:portrait.face,bounds:after.extent)
            row["backgroundChromaBefore"] = original.colour; row["backgroundChromaAfter"] = filtered.colour
            row["faceLumaAbsChange"] = abs(filtered.face-original.face)
            verify(edited.protectionAvailable && filtered.colour < original.colour*0.96 && abs(filtered.face-original.face)<0.035, "Portrait protection or chroma check failed: \(row)")
        } else { verify(edited.detected == .initial) }
        let draft = try draftOnRealFrame(input,scope:scope,saveAs:name+"-fresh-bright.jpg")
        row["freshBrightDraft"] = draft
        let reread = try Data(contentsOf:url)
        verify(bytes == reread)
        print("MY_LOOK_PHOTO",row)
        return row
    }
    static func video() throws -> [String:Any] {
        let asset = AVURLAsset(url:fixtures.appendingPathComponent("pedestrians.mp4"))
        let reader = try AVAssetReader(asset:asset)
        let track = asset.tracks(withMediaType:.video).first!
        let src = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        src.alwaysCopiesSampleData = false
        reader.add(src); guard reader.startReading() else { throw reader.error ?? PortraitError.frame }
        let width = Int(track.naturalSize.width), height = Int(track.naturalSize.height)
        let movie = try AVAssetWriter(outputURL:output.appendingPathComponent("original-and-look.mp4"),fileType:.mp4)
        let sink = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width*2,AVVideoHeightKey:height])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:sink,sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:width*2,kCVPixelBufferHeightKey as String:height])
        movie.add(sink); guard movie.startWriting() else { throw movie.error ?? PortraitError.frame }
        movie.startSession(atSourceTime:.zero)
        let scope = LookScope(scene:.combined,scale:.wide)
        var times=[Double](), count=0, protected=0, change=[String:Double]()
        var settings = MyLookValues(warmth:0.2,colour:0.45,muteBackground:0.25,strength:0.25)
        var detectedScopes = [String:Int]()
        var draftFrames = [[String: Double]]()
        while let sample = src.copyNextSampleBuffer() {
            try autoreleasepool {
                guard let pixels = CMSampleBufferGetImageBuffer(sample) else { throw PortraitError.frame }
                let input = CIImage(cvPixelBuffer:pixels), start = milliseconds()
                if count == 12 { settings.strength = 1 }
                if [16,20,24,28].contains(count) {
                    let prompt = [16:"brighter subject",20:"less depth of field",24:"more contrast",28:"more depth of field"][count]!
                    let updated = try adjust(prompt, settings)
                    guard updated != settings else { throw PortraitError.verification }
                    settings = updated
                }
                let result = try engine.render(input,scope:scope,values:settings,maxEdge:960,detectScope:count % 7 == 0)
                let dt = milliseconds()-start
                if count==12 { change["sliderToRenderedFrameMs"]=dt }
                if count==24 { change["decodedSpeechCommandToRenderedFrameMs"]=dt }
                times.append(dt)
                if [4,16,32].contains(count) { draftFrames.append(try draftOnRealFrame(input,scope:scope)) }
                if let found = result.detected { detectedScopes[found.key,default:0] += 1 }
                if result.protectionAvailable { protected += 1 }
                let plate = pair(input,CIImage(cgImage:result.image))
                guard let pool = adapter.pixelBufferPool else { throw PortraitError.frame }
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer) == kCVReturnSuccess, let buffer else { throw PortraitError.frame }
                engine.context.render(plate,to:buffer,bounds:plate.extent,colorSpace:MyLookRenderer.space)
                let until = milliseconds()+5000
                while !sink.isReadyForMoreMediaData && movie.status == .writing && milliseconds()<until { Thread.sleep(forTimeInterval:0.005) }
                guard sink.isReadyForMoreMediaData, adapter.append(buffer,withPresentationTime:CMSampleBufferGetPresentationTimeStamp(sample)) else { throw movie.error ?? PortraitError.frame }
                count += 1
            }
        }
        guard reader.status == .completed && count == 40 else { throw reader.error ?? PortraitError.frame }
        sink.markAsFinished()
        let end = DispatchSemaphore(value:0)
        movie.finishWriting { end.signal() }
        guard end.wait(timeout:.now()+20) == .success && movie.status == .completed else { throw movie.error ?? PortraitError.frame }
        let sorted = times.sorted()
        return ["clip":"pedestrians.mp4","frames":count,"protectedFrames":protected,"detectedScopes":detectedScopes,"width":width,"height":height,
                "firstVideoFrameMs":times[0],"renderP50Ms":sorted[(count-1)/2],"renderP95Ms":sorted[Int(ceil(Double(count)*0.95))-1],"steps":change,"freshBrightFrameChecks":draftFrames]
    }
    static func main() throws {
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        preferences()
        let stills = try [still("astronaut.png"),still("grace_hopper.jpg"),still("rocket.jpg",landscape:true)]
        let clip = try video()
        let report: [String:Any] = ["version":"0.8.18","preferenceScopes":9,"host":ProcessInfo.processInfo.operatingSystemVersionString,"stills":stills,"video":clip,"timing":"App renderer on prerecorded pixels. Excludes Luna transport, microphone, ASR and display scanout."]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("measurements.json"))
        print("MY_LOOK_VIDEO",clip)
    }
}
