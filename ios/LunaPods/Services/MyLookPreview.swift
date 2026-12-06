import AVFoundation
import Combine
import UIKit
import VideoToolbox

@MainActor
final class MyLookPreview: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var scope = LookScope.initial
    @Published private(set) var values = MyLookValues.baseline(.initial)
    @Published private(set) var automatic = true
    @Published private(set) var hint = ""
    @Published private(set) var lastLatency = ""
    @Published private(set) var bypass = false
    @Published private(set) var compareMode = MyLookCompareMode.hold
    @Published private(set) var splitPosition: CGFloat?
    @Published private(set) var draftID: UUID?
    private var book = MyLookBook()
    private var personal = PersonalLookBook()
    private struct OnlineState: Codable {
        var learner = MultiscaleTopicLookLearner()
        var undo: MultiscaleTopicLookLearner?
        var scope: LookScope?
    }
    private static let onlineKey = "studio.myLook.online.v3"
    private var online: OnlineState = {
        guard let data = UserDefaults.standard.data(forKey: MyLookPreview.onlineKey),
              let state = try? JSONDecoder().decode(OnlineState.self, from: data) else { return .init() }
        return state
    }()
    private var onlineBefore: (scope: LookScope, values: MyLookValues)?
    private var originalEditScope: LookScope?
    private var autoAttempted = false
    private var hasAutoDraft = false
    private lazy var onlineContext = CIContext(options: [.cacheIntermediates: false])
    @Published private(set) var learnedLooks: [LearnedLook] = []
    @Published private(set) var namedLooks: [NamedLook] = []
    private var currentLight: LookLight?
    private var lightCandidate: LookLight?
    private var nextLightSample = 0.0
    private var originalForShot = false
    private var rememberAfterDetection = false
    private var detector = LookScopeDetector()
    private var detectedScope = LookScope.initial
    private var firstDetection = true
    private var provisionalBase: MyLookValues?
    var onVoiceResult: ((String) -> Void)?
    var subjectForFrame: (() -> CGRect?)?
    private struct VoiceSubject {
        let key = UUID()
        let stream: UUID
        let box: CGRect
        let jpeg: Data
    }
    private var voiceSubject: VoiceSubject?
    private let guidedTracker = GuidedSubjectTracker()
    private var voiceEdits = [LiveLookAdjustment]()
    private var visualSubjectOnly = false
    private var atNativeDepth = false
    private var receiptTimeout: Task<Void,Never>?
    private var pendingVoiceReply: ((String) -> Void)?
    private var pendingAmounts = LiveLookAmounts()
    private var toneBefore: MyLookValues?
    private var toneReady: (revision: Int, maskAvailable: Bool, difference: Double)?
    private var voiceFreshDraft = false
    private var voiceGlobalTone = false
    private var stream: UUID?
    private var sourceStream: UUID?
    private var lastTime = -Double.infinity
    private var nextDetection = 0.0
    private var revision = 0
    private var busy = false
    private var displayedAt = -Double.infinity
    private var changedAt: (Double,String)?
    private var latest: (pixels: CVPixelBuffer, time: Double)?
    private(set) var presented: (
        pixels: CVPixelBuffer, image: CGImage, scope: LookScope,
        values: MyLookValues, subject: CGRect?, singlePerson: Bool,
        requested: MyLookValues, maskAvailable: Bool, revision: Int
    )?
    private let engine = MyLookRenderer()
    private let queue = DispatchQueue(label:"studio.my-look.render",qos:.userInitiated)
    private let oldDecoder = LookVideoDecoder()
    weak var target: CALayer?
    private weak var originalTarget: CALayer?
    private weak var preview: LunaPreviewRenderer?
    private var displayLink: CADisplayLink?
    private var displayDriver: LookDisplayDriver?
    var remembered: Bool { book.saved[scope.key] == values }
    var supportedSnapshot: Bool {
        guard let presented, presented.requested == values,
              presented.revision == revision, presented.scope == scope,
              stream == preview?.id else { return false }
        return preview?.live == true &&
            ProcessInfo.processInfo.systemUptime - displayedAt < 0.5
    }

    var allowsAutomaticRawDraft: Bool {
        !bypass && !originalForShot && !(remembered && values.strength == 0)
    }

    func shutterGrade(stream id: UUID) -> (LookScope, MyLookValues, CGRect?, CVPixelBuffer?) {
        guard enabled, stream == id, let frame = presented else {
            return (scope, .baseline(scope), nil, nil)
        }
        let recent = ProcessInfo.processInfo.systemUptime - displayedAt < 0.5
        let grade = bypass || originalForShot ? MyLookValues.baseline(frame.scope)
            : recent && frame.revision == revision ? frame.values
            : Self.withoutLocal(frame.values)
        return (frame.scope, grade, recent ? frame.subject : nil, recent ? frame.pixels : nil)
    }

    func attach(to preview: LunaPreviewRenderer, target: CALayer, original: CALayer) {
        if self.preview !== preview || self.target !== target { detach() }
        self.preview = preview; self.target = target; originalTarget = original
        if enabled { runDisplay() }
    }
    func detach() {
        stopDisplay()
        preview = nil; target = nil; originalTarget = nil
    }
    func enable(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        hint = ""
        if value { runDisplay() } else { stopDisplay() }
    }
    private func runDisplay() {
        guard displayLink == nil, let preview, target != nil else { return }
        let driver = LookDisplayDriver()
        driver.tick = { [weak self] in self?.tick() }
        let link = CADisplayLink(target:driver,selector:#selector(LookDisplayDriver.fire))
        link.preferredFramesPerSecond = 30
        link.add(to:.main,forMode:.common)
        displayDriver = driver; displayLink = link
        if #available(iOS 17.4, *) {} else {
            preview.lookSample = { [weak self] id,sample,time,key in self?.oldDecoder.submit(id,sample,time,key) }
            oldDecoder.result = { [weak self] id,pixels,time in
                guard let self, self.enabled, self.preview?.id == id else { return }
                self.latest = (pixels,time); self.sourceStream = id
            }
        }
    }
    private func stopDisplay() {
        receiptTimeout?.cancel(); voiceEdits = []; atNativeDepth = false
        pendingVoiceReply = nil; pendingAmounts = .init()
        toneBefore = nil; toneReady = nil
        displayLink?.invalidate(); displayLink = nil; displayDriver = nil
        preview?.lookSample = nil; oldDecoder.clear()
        revision += 1; stream = nil; latest = nil; sourceStream = nil; changedAt = nil
        lastTime = -.infinity; firstDetection = true; provisionalBase = nil; rememberAfterDetection = false; bypass = false; splitPosition = nil; clearImage()
        currentLight = nil; lightCandidate = nil; nextLightSample = 0; refreshLearnedLooks()
        onlineBefore = nil
        resetAutoDraft()
    }
    private func clearImage() {
        toneReady = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        target?.contents = nil; originalTarget?.contents = nil
        CATransaction.commit()
        presented = nil; displayedAt = -.infinity
    }
    func compare(_ down: Bool) {
        guard down != bypass else { return }
        bypass = down
        if down { clearImage() } else { lastTime = -.infinity }
    }
    func setCompareMode(_ mode: MyLookCompareMode) {
        endCompare()
        compareMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "studio.myLook.compareMode")
    }
    func toggleSplit() {
        if splitPosition == nil {
            compare(false)
            splitPosition = 0.5
            lastTime = -.infinity
        } else { endCompare() }
    }
    func setSplit(_ position: CGFloat) {
        guard splitPosition != nil else { return }
        splitPosition = min(0.95, max(0.05, position))
    }
    func endCompare() {
        compare(false)
        splitPosition = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        originalTarget?.contents = nil
        CATransaction.commit()
    }
    func setAuto(_ on: Bool) {
        resetAutoDraft()
        automatic = on
        UserDefaults.standard.set(on,forKey:"studio.myLook.auto")
        if on {
            if originalEditScope != nil {
                originalEditScope = nil
                onlineBefore = nil
                values = book.values(for: scope)
                revision += 1
                lastTime = -.infinity
                clearImage()
            }
            draftID = nil
            nextDetection = 0
            choose(detectedScope,manual:false)
        }
    }
    init() {
        let prefs = UserDefaults.standard
        automatic = prefs.object(forKey:"studio.myLook.auto") as? Bool ?? true
        compareMode = prefs.string(forKey: "studio.myLook.compareMode").flatMap(MyLookCompareMode.init(rawValue:)) ?? .hold
        if !automatic, let data = prefs.data(forKey:"studio.myLook.scope"), let saved = try? JSONDecoder().decode(LookScope.self,from:data) { scope = saved }
        values = book.values(for:scope)
        namedLooks = personal.named
    }
    func choose(_ next: LookScope, manual: Bool = true) {
        if manual {
            setAuto(false)
            if let bytes = try? JSONEncoder().encode(next) { UserDefaults.standard.set(bytes,forKey:"studio.myLook.scope") }
        }
        guard scope != next else { return }
        autoAttempted = false
        hasAutoDraft = false
        originalEditScope = nil
        if manual { draftID = nil }
        originalForShot = false
        onlineBefore = nil
        scope = next; values = book.values(for:next); changedAt = nil; revision += 1
        refreshLearnedLooks()
        clearImage(); lastTime = -.infinity
    }
    func recordPair(_ sample: LookTrainingSample, pixels: CVPixelBuffer? = nil) {
        personal.record(sample)
        refreshLearnedLooks()
    }

    func useLearnedLook(_ choice: LearnedLook) {
        guard learnedLooks.contains(where: { $0.id == choice.id }) else { return }
        draftID = UUID()
        originalEditScope = nil
        update(choice.grade)
        onlineBefore = nil; hasAutoDraft = false
        hint = LP.text("已预览学到的滤镜", "Previewing your learned look")
    }

    func librarySuggestions(_ samples: [LookTrainingSample]) -> [LearnedLook] {
        personal.librarySuggestions(from: samples)
    }

    func nameLook(_ suggestion: LearnedLook, name: String) -> Bool {
        guard personal.save(suggestion, as: name) else { return false }
        namedLooks = personal.named
        return true
    }

    func useNamedLook(_ look: NamedLook) {
        draftID = UUID()
        originalEditScope = nil
        update(look.grade)
        onlineBefore = nil; hasAutoDraft = false
        hint = look.name
    }

    private func refreshLearnedLooks() {
        learnedLooks = currentLight.map { personal.suggestions(scope: scope, light: $0) } ?? []
    }

    private func persistOnline() {
        if let bytes = try? JSONEncoder().encode(online) { UserDefaults.standard.set(bytes, forKey: Self.onlineKey) }
    }

    private static func onlineScene(_ image: CIImage, context: CIContext) -> SceneContext? {
        let area = image.extent
        guard area.width > 0, area.height > 0 else { return nil }
        let thumbnail = image
            .transformed(by: .init(translationX: -area.minX, y: -area.minY))
            .transformed(by: .init(scaleX: 64 / area.width, y: 64 / area.height))
        var rgba = [UInt8](repeating: 0, count: 64 * 64 * 4)
        rgba.withUnsafeMutableBytes { bytes in
            context.render(thumbnail, toBitmap: bytes.baseAddress!, rowBytes: 256,
                           bounds: CGRect(x: 0, y: 0, width: 64, height: 64),
                           format: .RGBA8, colorSpace: MyLookRenderer.space)
        }
        return SceneContext(rgba: rgba, c3: true)
    }

    private static func localControls(_ grade: MyLookValues) -> SubjectResidual {
        SubjectResidual(subjectEV: grade.detail?.subjectEV ?? 0,
                        backgroundEV: grade.detail?.backgroundEV ?? 0,
                        blur: grade.detail?.blur ?? 0,
                        muteBackground: grade.muteBackground)
    }

    private static func withoutLocal(_ grade: MyLookValues) -> MyLookValues {
        var result = grade
        result.muteBackground = 0
        result.detail?.subjectEV = 0
        result.detail?.backgroundEV = nil
        result.detail?.blur = 0
        return result
    }

    private func resetAutoDraft() {
        autoAttempted = false
        guard hasAutoDraft else { return }
        hasAutoDraft = false
        values = book.values(for: scope)
        revision += 1
        lastTime = -.infinity
        clearImage()
    }

    func startFromOriginal() {
        enable(true)
        guard !automatic || !firstDetection else {
            hint = "Waiting for scene and framing"
            return
        }
        compare(false)
        originalForShot = false
        originalEditScope = scope
        hasAutoDraft = false
        draftID = UUID()
        values = .init(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
        onlineBefore = (scope, values)
        revision += 1
        lastTime = -.infinity
        changedAt = nil
        clearImage()
        hint = "Editing from the original"
    }

    func teachAuto() {
        hint = confirmAutoEvidence()
            ? "Learned from this shooting day"
            : "No new confirmed edit for Auto"
    }

    @discardableResult
    private func confirmAutoEvidence() -> Bool {
        guard !bypass, !automatic || !firstDetection else { return false }
        let pixels: CVPixelBuffer
        var tone: [Double]?
        var colour: [Double]?
        var local: SubjectResidual?

        if originalForShot {
            guard let latest, preview?.live == true, sourceStream == stream,
                  ProcessInfo.processInfo.systemUptime - latest.time < 0.5 else { return false }
            pixels = latest.pixels
            tone = [0, 0]
            colour = [0, 0]
        } else {
            guard supportedSnapshot, let snapshot = presented,
                  let before = onlineBefore, before.scope == scope else { return false }
            pixels = snapshot.pixels
            let s = values.strength

            if originalEditScope == scope && s > 0 {
                if values.fade == 0 && values.detail?.toneShape == nil,
                   values.brightness != 0 || values.contrast != 0 {
                    tone = [max(-1, min(1, values.brightness * s / 0.45)),
                            values.contrast * s]
                }
                if values.warmth != 0 || values.colour != 0 {
                    colour = [values.warmth * s, values.colour * s]
                }
            }

            let requested = Self.localControls(values)
            if snapshot.maskAvailable && requested != Self.localControls(before.values) {
                if requested.isZero {
                    local = SubjectResidual()
                } else if originalEditScope == scope && s > 0 {
                    local = SubjectResidual(subjectEV: requested.subjectEV * s,
                                            backgroundEV: requested.backgroundEV * s,
                                            blur: requested.blur * s,
                                            muteBackground: requested.muteBackground * s)
                }
            }
        }

        guard tone != nil || colour != nil || local != nil,
              let scene = Self.onlineScene(CIImage(cvPixelBuffer: pixels),
                                           context: onlineContext) else { return false }
        let prior = online.learner
        guard online.learner.record(scene, topic: scope.scene.rawValue,
                                    day: MultiscaleTopicLookLearner.shootingDay(),
                                    tone: tone, colour: colour, subject: local) else { return false }
        online.undo = prior
        online.scope = scope
        persistOnline()
        return true
    }

    func update(_ value: MyLookValues, since start: Double? = nil, input: String = "Slider") {
        guard value.valid else { return }
        enable(true)
        var value = value
        if value.strength == 0 && values.strength == 0 && value != values && !values.hasEditableTone {
            value.strength = 0.75
        }
        guard values != value else { return }
        hasAutoDraft = false
        if bypass { compare(false) }
        toneReady = nil
        if input == "Slider" {
            receiptTimeout?.cancel(); voiceEdits = []; atNativeDepth = false
            pendingVoiceReply = nil; toneBefore = nil
        }
        originalForShot = false
        if automatic && firstDetection && provisionalBase == nil { provisionalBase = values }
        if onlineBefore == nil { onlineBefore = (scope, values) }
        values = value
        if originalEditScope != scope { book.update(value, for: scope) }
        revision += 1
        lastTime = -.infinity
        changedAt = (start ?? ProcessInfo.processInfo.systemUptime,input)
    }
    func useOriginal() {
        enable(true)
        originalEditScope = nil; onlineBefore = nil; hasAutoDraft = false
        originalForShot = true; values.strength = 0; provisionalBase = nil; voiceSubject = nil
        revision += 1; lastTime = -.infinity; changedAt = nil; clearImage()
        hint = "Keeping the original for this shot"
    }
    func finishShot() {
        guard originalForShot else { return }
        autoAttempted = false
        originalForShot = false; values = book.values(for:scope); revision += 1
        lastTime = -.infinity; hint = ""
    }
    func remember() {
        if automatic && firstDetection && draftID == nil { rememberAfterDetection = true; hint = "Waiting for scene and framing"; return }
        _ = confirmAutoEvidence()
        onlineBefore = nil; originalEditScope = nil; hasAutoDraft = false
        rememberAfterDetection = false; originalForShot = false; book.update(values,for:scope)
        book.remember(scope); hint = "Remembered for " + scope.scene.rawValue + " · " + scope.scale.rawValue
    }
    func forget() {
        draftID = nil
        onlineBefore = nil; originalEditScope = nil; hasAutoDraft = false; autoAttempted = true
        if online.scope == scope, let undo = online.undo {
            online = OnlineState(learner: undo)
            persistOnline()
        }
        personal.forget(scope: scope, light: currentLight)
        refreshLearnedLooks()
        book.forget(scope); values = book.values(for:scope); revision += 1
        lastTime = -.infinity; hint = "Default restored for these shots"
    }
    func guideSubject(in stream: UUID, box: CGRect, from jpeg: Data) {
        voiceSubject = VoiceSubject(stream: stream, box: box, jpeg: jpeg)
    }

    private func deliverVoiceResult(_ line: String) {
        let completion = pendingVoiceReply ?? onVoiceResult
        pendingVoiceReply = nil; pendingAmounts = .init()
        toneBefore = nil; toneReady = nil
        completion?(line)
    }

    func voice(_ action: MyLookVoice, since start: Double?, visualSubjectOnly: Bool = false,
               amounts: LiveLookAmounts = .init(), completion: ((String) -> Void)? = nil) {
        receiptTimeout?.cancel(); voiceEdits = []; atNativeDepth = false
        toneBefore = nil; toneReady = nil
        pendingVoiceReply = completion; pendingAmounts = amounts
        voiceFreshDraft = action == .freshBright
        if case .globalTone = action { voiceGlobalTone = true } else { voiceGlobalTone = false }
        switch action {
        case .freshBright, .globalTone: break
        case .adjust(let edits) where !edits.contains(where: \.needsSubject): break
        default: self.visualSubjectOnly = visualSubjectOnly
        }
        if let (_,kind) = changedAt, kind != "Slider" { changedAt = nil }
        let input = start == nil ? "Voice command" : "Speech end"
        switch action {
        case .enable:
            enable(true)
            deliverVoiceResult(LP.feedback("My Look 已开启。", "My Look is on."))
            return
        case .disable:
            enable(false)
            deliverVoiceResult(LP.feedback("已切回原画。", "Showing the original."))
            return
        case .remember: remember()
        case .original:
            useOriginal()
            deliverVoiceResult(LP.feedback("当前显示原画。", "Showing the original."))
            return
        case .rememberOriginal: useOriginal(); remember()
        case .freshBright:
            draftID = UUID()
            enable(true)
            if bypass { compare(false) }
            let next = values.freshBrightDraft()
            guard next != values else {
                deliverVoiceResult(LP.feedback("当前草稿已经是这组清新明亮设置。", "The current draft already has these fresh, bright settings."))
                return
            }
            toneBefore = values
            originalEditScope = nil
            update(next,since:start,input:input)
            onlineBefore = nil; hasAutoDraft = false
        case .globalTone(let tone):
            var next = tone.applied(to: values)
            if case .contrast = tone, let latest, next.detail != nil, next.detail?.toneShape == nil {
                next.detail?.toneShape = engine.automaticToneShape(CIImage(cvPixelBuffer: latest.pixels))
            }
            guard next != values else {
                deliverVoiceResult(LP.feedback("这项调整已经到限。", "This adjustment is already at its limit."))
                return
            }
            if draftID == nil { draftID = UUID() }
            toneBefore = values
            update(next, since: start, input: input)
            if values.strength == 0 {
                changedAt = nil
                deliverVoiceResult(LP.feedback("已写入草稿。总强度为 0%，取景仍显示原画。", "Draft updated. Strength is at 0%, so the original is showing."))
                return
            }
        case .adjust(let edits):
            var next = amounts.apply(edits, to: values)
            if edits.contains(where: { $0.axis == 2 }), let latest, next.detail?.toneShape == nil {
                next.detail?.toneShape = engine.automaticToneShape(CIImage(cvPixelBuffer: latest.pixels))
            }
            atNativeDepth = edits.contains(.deeperFocus) && (values.strength == 0 || (values.detail?.blur ?? 0) == 0)
            guard next != values else {
                deliverVoiceResult(atNativeDepth ? nativeDepthMessage : LP.feedback("这项调整已经到限。","This adjustment is already at its limit."))
                return
            }
            let before = values.detail ?? .init(), after = next.detail ?? .init()
            voiceEdits = edits.filter { edit in
                switch edit {
                case .brighterSubject, .darkerSubject: return before.subjectEV != after.subjectEV
                case .lighterBackground, .darkerBackground: return (before.backgroundEV ?? 0) != (after.backgroundEV ?? 0)
                case .moreContrast, .lessContrast: return before.contrast != after.contrast
                case .shallowerFocus, .deeperFocus: return before.blur != after.blur
                }
            }
            toneBefore = values
            update(next,since:start,input:input)
            if values.strength == 0 {
                changedAt = nil
                deliverVoiceResult(LP.feedback("已写入草稿。总强度为 0%，取景仍显示原画。", "Draft updated. Strength is at 0%, so you're seeing the original."))
                return
            }
        case .muted,.moreColour:
            var next = values
            if next.strength == 0 && !next.hasEditableTone { next.warmth = 0; next.colour = 0; next.muteBackground = 0; next.detail = nil }
            next.muteBackground = min(1,max(0,next.muteBackground + (action == .muted ? 0.25 : -0.25)))
            if next.strength == 0 && !next.hasEditableTone { next.strength = 0.75 }
            guard next != values else {
                deliverVoiceResult(LP.feedback("背景饱和度已到限。", "Background saturation is already at its limit."))
                return
            }
            toneBefore = values
            update(next,since:start,input:input)
            if values.strength == 0 {
                changedAt = nil
                deliverVoiceResult(LP.feedback("背景设置已写入草稿。总强度为 0%，取景仍显示原画。", "The background settings are updated in the draft. At 0% strength, the preview shows the original."))
                return
            }
        }
        guard changedAt?.1 == "Voice command" || changedAt?.1 == "Speech end" else { return }
        receiptTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds:3_000_000_000)
            guard !Task.isCancelled, let self,
                  self.changedAt != nil || self.pendingVoiceReply != nil || self.toneBefore != nil else { return }
            self.changedAt = nil
            self.deliverVoiceResult(self.toneBefore == nil
                ? LP.feedback("预览还没有确认这项调整。","The preview hasn't confirmed this adjustment.")
                : LP.feedback("草稿已更新，预览暂时没有可确认的变化。","The draft is updated. A visible preview change hasn't been verified yet."))
        }
    }

    private var nativeDepthMessage: String {
        LP.feedback("预览已经使用镜头原有的景深。想让更多前后景清晰，可以后退一点或用更广的焦段。","The preview is already at the lens's native depth of field. Step back or use a wider view to keep more in focus.")
    }

    private func reportRenderedVoice(maskAvailable: Bool, values: MyLookValues, difference: Double = 0) {
        receiptTimeout?.cancel()
        var en = [String](), zh = [String]()
        func line(_ english: String,_ chinese: String) { en.append(english); zh.append(chinese) }
        let missing = !maskAvailable && (values.requiresMask || toneBefore?.requiresMask == true)
        let priorStrength = toneBefore?.strength ?? values.strength
        let priorDetail = toneBefore?.detail ?? .init()
        let detail = values.detail ?? .init()
        func evChange(_ current: Double, _ previous: Double) -> String {
            String(format: "%+.2f", current * values.strength - previous * priorStrength)
        }
        if voiceFreshDraft, let prior = toneBefore {
            line("Fresh and bright is showing.", "清新明亮效果已显示。")
            let brightness = values.brightness * values.strength
            let contrast = values.contrast * values.strength
            let fade = values.fade * values.strength
            if abs(brightness - prior.brightness * prior.strength) > 0.001 {
                let value = String(format:"%+.2f", brightness)
                line("Brightness \(value) EV.", "亮度 \(value) EV。")
            }
            if abs(contrast - prior.contrast * prior.strength) > 0.001 {
                let value = String(format:"%+d%%", Int((contrast * 100).rounded()))
                line("Contrast \(value).", "反差 \(value)。")
            }
            if abs(fade - prior.fade * prior.strength) > 0.001 {
                let value = String(format:"%d%%", Int((fade * 100).rounded()))
                line("Fade \(value).", "褪色 \(value)。")
            }
        } else if voiceGlobalTone, let prior = toneBefore {
            let beforeBrightness = prior.brightness * priorStrength
            let current = values.brightness * values.strength
            if abs(current - beforeBrightness) > 0.001 {
                let delta = String(format: "%+.2f", current - beforeBrightness)
                line("Preview brightness \(delta) EV.", "预览亮度 \(delta) EV。")
            }
            let beforeContrast = prior.contrast * priorStrength
            let contrast = values.contrast * values.strength
            if abs(contrast - beforeContrast) > 0.001 {
                let delta = String(format: "%+d%%", Int(((contrast - beforeContrast) * 100).rounded()))
                line("Midtone contrast \(delta), with highlights and shadows protected.", "中间调反差 \(delta)，保留亮暗部。")
            }
        } else if voiceEdits.isEmpty && !missing {
            let saturation = Int(((1 - values.muteBackground * values.strength) * 100).rounded())
            line("Background saturation is now \(saturation)% in the preview.", "预览背景饱和度为 \(saturation)%。")
        }
        for edit in voiceEdits where !edit.needsSubject || !missing {
            switch edit {
            case .brighterSubject, .darkerSubject:
                let delta = evChange(detail.subjectEV, priorDetail.subjectEV)
                line("Subject brightness \(delta) EV.", "预览主体亮度 \(delta) EV。")
            case .moreContrast, .lessContrast:
                let applied = Int(((values.detail?.contrast ?? 0) * values.strength * 100).rounded())
                let label = String(format: "%+d%%", applied)
                line("Preview contrast is now \(label).", "当前预览对比度 \(label)。")
            case .darkerBackground, .lighterBackground:
                let delta = evChange(detail.backgroundEV ?? 0, priorDetail.backgroundEV ?? 0)
                line("Background brightness \(delta) EV.", "预览背景亮度 \(delta) EV。")
            case .shallowerFocus, .deeperFocus:
                if !atNativeDepth {
                    let amount = Int((detail.blur * values.strength * 100).rounded())
                    line("Preview blur is now \(amount)%.", "预览虚化强度为 \(amount)%。")
                }
            }
        }
        if missing && visualSubjectOnly { line("I couldn't isolate the requested subject. Describe it further or double-tap it.","未能分离目标。可以进一步描述，或双击选中。") }
        else if missing { line("Waiting for a distinct subject for the local edit.","正在等待能分离的主体，再调整局部效果。") }
        if atNativeDepth { line(nativeDepthMessage, LP.mandarinFeedback(nativeDepthMessage) ?? "已使用镜头原有景深。") }
        if difference > 0 && difference < 1 {
            line("The change is subtle. Tap Original to compare.", "变化较轻。点「原画」可以对比。")
        }
        deliverVoiceResult(LP.feedback(zh.joined(),en.joined(separator:" ")))
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let preview, let id = preview.id, preview.live, enabled else {
            if stream != nil {
                revision += 1; stream = nil; latest = nil; clearImage(); changedAt = nil
                if toneBefore != nil {
                    receiptTimeout?.cancel()
                    deliverVoiceResult(LP.feedback("已保留草稿。取景中断，暂时无法确认效果。",
                                                  "The draft is kept. Live view stopped before the effect could be confirmed."))
                }
            }
            return
        }
        if stream != id {
            resetAutoDraft()
            stream = id; revision += 1; lastTime = -.infinity; nextDetection = 0; detector = LookScopeDetector()
            firstDetection = true
            currentLight = nil; lightCandidate = nil; nextLightSample = 0; refreshLearnedLooks()
            clearImage()
            if sourceStream != id { latest = nil }
        }
        guard !bypass else { return }
        if let receipt = toneReady, receipt.revision == revision, target?.contents != nil,
           now - displayedAt < 0.5, presented?.requested == values {
            var traceValues = ["meanRgbChange": receipt.difference]
            if let (start, _) = changedAt { traceValues["durationMs"] = (now-start)*1000 }
            ValidationTrace.shared.record(.preview_edit_verified, at: now, stage: "render_difference", values: traceValues)
            changedAt = nil
            toneReady = nil
            reportRenderedVoice(maskAvailable: receipt.maskAvailable, values: values, difference: receipt.difference)
        }
        if #available(iOS 17.4, *), let frame = preview.trackingFrame(after:latest?.time ?? -.infinity) {
            latest = (frame.pixels,frame.time); sourceStream = id
        }
        if now-displayedAt > 0.5 && presented != nil { clearImage() }
        guard !busy, let frame = latest, sourceStream == id, now-frame.time < 0.38, frame.time > lastTime else { return }
        busy = true; lastTime = frame.time
        let version = revision, params = values, scope = self.scope, engine = self.engine
        let day = MultiscaleTopicLookLearner.shootingDay()
        let tryAuto = automatic && !firstDetection && draftID == nil && !originalForShot &&
            !autoAttempted && onlineBefore == nil && !book.hasOverride(for: scope) &&
            online.learner.sampleCount(topic: scope.scene.rawValue, before: day) >= 2
        let checkClearedMask = onlineBefore?.scope == scope &&
            onlineBefore?.values.requiresMask == true && !params.requiresMask
        let subject = subjectForFrame?()
        let guide = voiceSubject.flatMap { $0.stream == id && params.requiresMask ? $0 : nil }
        let tracker = guidedTracker
        let singlePerson = visualSubjectOnly
        let detect = automatic && draftID == nil && now >= nextDetection
        let before = toneBefore
        let needsOriginal = splitPosition != nil
        if detect { nextDetection = now + 0.65 }
        let sampleLight = now >= nextLightSample
        if sampleLight { nextLightSample = now + 1.0 }
        queue.async { [weak self] in
            let resultTuple = autoreleasepool {
                let pixels = CIImage(cvPixelBuffer: frame.pixels)
                let region = guide.map { tracker.box(key: $0.key, seed: $0.jpeg, bounds: $0.box, next: pixels, time: frame.time) ?? .null } ?? subject
                let rendered = try? engine.render(pixels,scope:scope,values:params,maxEdge:960,
                                                  detectScope:detect,subject:region,singlePerson:singlePerson,verifyAgainst:before, includeOriginal: needsOriginal, verifyMask: tryAuto || checkClearedMask)
                return (rendered, region, sampleLight ? engine.sceneLight(pixels) : nil,
                        tryAuto ? Self.onlineScene(pixels, context: engine.context) : nil)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.enabled, !self.bypass, self.stream == id, self.preview?.id == id,
                      self.preview?.live == true, self.scope == scope, let rendered = resultTuple.0 else { return }
                if let light = resultTuple.2 {
                    if self.lightCandidate == light, self.currentLight != light {
                        self.currentLight = light
                        self.refreshLearnedLooks()
                    }
                    self.lightCandidate = light
                }
                let subject = resultTuple.1
                let result = rendered
                let currentSettings = self.revision == version
                guard currentSettings || (self.changedAt?.1 == "Slider" && self.values.strength > 0) else { return }
                let finish = ProcessInfo.processInfo.systemUptime
                guard finish-frame.time < 0.5 else { return }
                if currentSettings, let found = result.detected, self.automatic, self.draftID == nil {
                    let stable = self.detector.observe(found)
                    if self.firstDetection || stable != nil {
                        let first = self.firstDetection
                        self.firstDetection = false; self.detectedScope = found
                        let keepThisOriginal = self.originalForShot, base = self.provisionalBase, edits = self.values
                        self.provisionalBase = nil
                        if self.scope != found {
                            let pending = self.changedAt
                            if first, let base { self.book.update(base,for:self.scope) }
                            self.choose(found,manual:false)
                            if keepThisOriginal { self.useOriginal() }
                            else if first, let base {
                                var next = self.values
                                next.muteBackground = min(1,max(0,next.muteBackground + edits.muteBackground - base.muteBackground))
                                next.colour = min(1,max(-1,next.colour + edits.colour - base.colour))
                                next.warmth = min(1,max(-1,next.warmth + edits.warmth - base.warmth))
                                if edits.detail != base.detail {
                                    if !self.voiceEdits.isEmpty { next = self.pendingAmounts.apply(self.voiceEdits,to:next) }
                                    else { next.detail = edits.detail }
                                }
                                if edits.strength != base.strength { next.strength = edits.strength }
                                self.update(next,since:pending?.0,input:pending?.1 ?? "Slider")
                            }
                            return
                        }
                    }
                }
                if currentSettings && tryAuto {
                    self.autoAttempted = true
                    if let scene = resultTuple.3,
                       let prediction = self.online.learner.predict(
                           scene, topic: scope.scene.rawValue, before: day,
                           hasSubjectMask: result.protectionAvailable
                       ) {
                        let global = prediction.global
                        var draft = MyLookValues(warmth: global[1], colour: global[3],
                                                 muteBackground: 0, strength: 1)
                        draft.brightness = max(-0.45, min(0.45, global[0] * 0.45))
                        draft.contrast = max(-0.6, min(0.6, global[2]))
                        if let local = prediction.subject {
                            draft.detail?.subjectEV = local.subjectEV
                            draft.detail?.backgroundEV = local.backgroundEV
                            draft.detail?.blur = local.blur
                            draft.muteBackground = local.muteBackground
                        }
                        if draft.valid && (draft.requiresMask || draft.brightness != 0 ||
                                           draft.contrast != 0 || draft.warmth != 0 || draft.colour != 0) {
                            self.values = draft
                            self.hasAutoDraft = true
                            self.revision += 1
                            self.lastTime = -.infinity
                            self.clearImage()
                            return
                        }
                    }
                }
                let applied = result.protectionAvailable ? params : Self.withoutLocal(params)
                self.presented = (frame.pixels, result.image, scope, applied, subject, singlePerson,
                                  params, result.protectionAvailable, version)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.target?.contents = params.strength == 0 ? nil : result.image
                self.originalTarget?.contents = self.splitPosition != nil ? result.original : nil
                CATransaction.commit()
                self.displayedAt = finish
                if currentSettings && self.rememberAfterDetection && !self.firstDetection {
                    self.remember()
                }
                if currentSettings, let (begin,kind) = self.changedAt {
                    self.lastLatency = "\(kind) → preview submit: \(Int(max(0,finish-begin)*1000)) ms"
                    if self.toneBefore != nil {
                        // The next display tick acknowledges a fresh frame with measurable differences.
                        let difference = result.meanRGBChange ?? 0
                        if difference >= 0.05, self.target?.contents != nil {
                            self.toneReady = (version, result.protectionAvailable, difference)
                        } else if !result.protectionAvailable && params.requiresMask && !self.voiceFreshDraft && !self.voiceGlobalTone &&
                                    self.voiceEdits.allSatisfy(\.needsSubject) {
                            self.changedAt = nil
                            self.reportRenderedVoice(maskAvailable: false, values: params)
                        }
                    } else {
                        self.changedAt = nil
                        if kind != "Slider" { self.reportRenderedVoice(maskAvailable:result.protectionAvailable,values:params) }
                    }
                }
                let missing = params.requiresMask && !result.protectionAvailable
                let note = scope.scene == .landscape ? "Waiting for a distinct foreground" : "Waiting for a visible person"
                if missing && self.hint != note { self.hint = note }
                if !missing && self.hint.hasPrefix("Waiting for") { self.hint = "" }
            }
        }
    }
}

@MainActor private final class LookDisplayDriver: NSObject {
    var tick: (() -> Void)?
    @objc func fire() { tick?() }
}

/// Older display layers do not expose displayedPixelBuffer. Keep decoding bounded
/// and restart at an independent frame after any dropped dependency.
@MainActor private final class LookVideoDecoder {
    var result: ((UUID,CVPixelBuffer,Double)->Void)?
    private let decode = LookDecodeState()
    private let queue = DispatchQueue(label:"studio.my-look.legacy-video")
    private var count = 0
    private var epoch = UUID()
    private var stream: UUID?
    private var needsKey = true
    func clear() {
        epoch = UUID(); stream = nil; needsKey = true
        queue.async { [decode] in decode.reset() }
    }
    func submit(_ id: UUID, _ sample: CMSampleBuffer, _ time: Double, _ key: Bool) {
        if stream != id { clear(); stream = id }
        guard count < 4 else { if !needsKey { clear(); stream = id }; return }
        guard key || !needsKey else { return }
        needsKey = false; count += 1
        let version = epoch
        queue.async { [weak self,decode] in
            let pixels = decode.frame(sample)
            DispatchQueue.main.async {
                guard let self else { return }
                self.count -= 1
                guard self.epoch == version else { return }
                if let pixels { self.result?(id,pixels,time) }
                else { self.clear() }
            }
        }
    }
}
// Confined to MyLookPreview's render queue. A failed match leaves the image unmasked.
private final class GuidedSubjectTracker {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var key: UUID?
    private var tracking: CameraTargetTracker.TrackingSequence?
    private var lastTime = -Double.infinity
    private var lastBox: CGRect?

    func box(key: UUID, seed: Data, bounds: CGRect, next: CIImage, time: Double) -> CGRect? {
        if self.key != key {
            self.key = key
            lastTime = -.infinity; lastBox = nil; tracking = nil
            if let image = UIImage(data: seed)?.cgImage {
                let sequence = CameraTargetTracker.TrackingSequence(id: key, bounds: bounds)
                if (try? sequence.track(image)) != nil { tracking = sequence }
            }
        }
        guard let tracking else { return nil }
        if time - lastTime < 0.10 { return lastBox }
        lastTime = time
        let factor = 848 / max(next.extent.width, next.extent.height)
        let scaled = next.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        if let image = context.createCGImage(scaled, from: scaled.extent.integral),
           let result = try? tracking.track(image), result.confidence >= 0.66 {
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            let safe = result.boundingBox.intersection(unit)
            if !safe.isEmpty { lastBox = safe; return safe }
        }
        self.tracking = nil; lastBox = nil
        return nil
    }
}

private final class LookDecodeState {
    var session: VTDecompressionSession?
    func reset() { if let session { VTDecompressionSessionInvalidate(session) }; session = nil }
    func frame(_ sample: CMSampleBuffer) -> CVPixelBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        if let existing = session, !VTDecompressionSessionCanAcceptFormatDescription(existing,formatDescription:format) { reset() }
        if session == nil {
            let attrs = [kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA] as CFDictionary
            guard VTDecompressionSessionCreate(allocator:nil,formatDescription:format,decoderSpecification:nil,imageBufferAttributes:attrs,outputCallback:nil,decompressionSessionOut:&session) == noErr else { return nil }
        }
        guard let session else { return nil }
        var output: CVPixelBuffer?
        let status = VTDecompressionSessionDecodeFrame(session,sampleBuffer:sample,flags:[],infoFlagsOut:nil) { code,_,image,_,_ in
            if code == noErr { output = image }
        }
        return status == noErr ? output : nil
    }
}
