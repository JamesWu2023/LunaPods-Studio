import CoreImage
import CoreVideo
import Foundation
import SwiftUI
import Vision

enum FollowFailure: LocalizedError {
    case lost, stale, ambiguous, unavailable, inactive
    var errorDescription: String? {
        if LP.english {
            switch self {
            case .lost: return "Target lost. The gimbal stopped. Say what to follow again."
            case .stale: return "The live frame or tracking result is stale. Tracking stopped."
            case .ambiguous: return "No clear subject matched. Try adding a colour, position, or feature."
            case .unavailable: return "Live subject tracking requires iOS 17.4 or later."
            case .inactive: return "Tracking needs a direct camera connection, live preview, and an available gimbal."
            }
        }
        switch self {
        case .lost: return "已丢失目标，云台已停止。可重新说要跟随什么。"
        case .stale: return "画面或跟踪结果过期，跟拍已停止。"
        case .ambiguous: return "画面中没有明确匹配的主体。试着说颜色、位置或特征。"
        case .unavailable: return "实时主体跟拍需要 iOS 17.4 或以上版本。"
        case .inactive: return "跟拍需要直连相机、实时图传和可用的云台。"
        }
    }
}

enum FollowStyle: String, CaseIterable {
    case relaxed = "保持入镜", centered = "主体居中", leftThird = "主体靠左", rightThird = "主体靠右", custom = "保持当前位置"
    case adaptive = "移动三分构图"
    static var available: [Self] { [.centered, .leftThird, .rightThird, .adaptive, .custom] }
    var label: String {
        switch self {
        case .adaptive: LP.text("移动三分构图", "Moving thirds")
        case .custom: LP.text("保持当前位置", "Hold chosen position")
        case .relaxed: LP.text("保持入镜", "Keep in frame")
        case .centered: LP.text("主体居中", "Centre subject")
        case .leftThird: LP.text("主体靠左", "Subject on left third")
        case .rightThird: LP.text("主体靠右", "Subject on right third")
        }
    }
}

#if DEBUG
struct FollowExit {
    var seconds: Double?
    var started: Double?
    mutating func gain(at now: Double) -> Double {
        guard let seconds else { return 1 }
        if started == nil { started = now }
        let left = seconds - (now - (started ?? now))
        return min(1, max(0, left / min(seconds, 1)))
    }
}

// Short-horizon image-plane prediction for the phone control loop.
struct SubjectLead {
    private var previous: (CGRect, Double)?
    private var velocity = CGPoint.zero
    private var samples = 0

    mutating func observed(_ rect: CGRect, at time: Double) -> CGRect {
        defer { previous = (rect, time) }
        guard let (old, stamp) = previous else { return rect }
        let dt = time - stamp
        let dx = rect.midX - old.midX, dy = rect.midY - old.midY
        guard dt >= 0.008, dt <= 0.2, hypot(dx, dy) < 0.12,
              abs(log(max(0.001, rect.width) / max(0.001, old.width))) < 0.18 else {
            velocity = .zero; samples = 0; return rect
        }
        func rate(_ delta: CGFloat, _ prior: CGFloat) -> CGFloat {
            let instant = delta / CGFloat(dt)
            if abs(instant) < 0.025 || instant * prior < 0 { return 0 }
            let weight = CGFloat(1-exp(-dt/0.07))
            return prior + weight * (instant-prior)
        }
        velocity = CGPoint(x: rate(dx,velocity.x), y: rate(dy,velocity.y))
        samples += 1
        guard samples >= 3 else { return rect }
        func lead(_ v: CGFloat) -> CGFloat { max(-0.025, min(0.025, v * 0.07)) }
        return rect.offsetBy(dx: lead(velocity.x), dy: lead(velocity.y))
    }
}

#endif

enum SubjectFraming {
    #if DEBUG
    static func command(for box: CGRect, style: FollowStyle = .centered, anchor: CGPoint? = nil) -> GimbalCommand {
        func axis(_ center: CGFloat, span: CGFloat, target: CGFloat = 0.5) -> Int {
            let margin = min(0.5, span / 2 + 0.04)
            let desired = max(margin, min(1 - margin, target))
            let offset = Double(center - desired)
            let quiet: Double
            switch style {
            case .custom: quiet = 0.01
            case .relaxed: quiet = max(0.065, 0.38 - Double(span) / 2)
            default: quiet = 0.01
            }
            let magnitude = max(0, abs(offset) - quiet)
            return Int((min(65, magnitude * 160) * (offset < 0 ? -1 : 1)).rounded())
        }
        let target: CGFloat = style == .leftThird ? 1.0/3.0 : (style == .rightThird ? 2.0/3.0 : 0.5)
        let point = style == .custom ? anchor : nil
        return GimbalCommand(horizontal: axis(box.midX, span: box.width, target: point?.x ?? target),
                             vertical: axis(box.midY, span: box.height, target: point?.y ?? 0.5))
    }

    #endif

    static func placement(center: CGPoint, drag: CGSize, box: CGRect, sourceAspect: CGFloat, canvas: CGSize, fill: Bool) -> CGPoint? {
        guard sourceAspect > 0, canvas.width > 0, canvas.height > 0 else { return nil }
        let image = overlay(CGRect(x: 0, y: 0, width: 1, height: 1), sourceAspect: sourceAspect, canvas: canvas, fill: fill)
        let visible = image.intersection(CGRect(origin: .zero, size: canvas))
        func fit(_ candidate: CGFloat, _ low: CGFloat, _ high: CGFloat, _ margin: CGFloat) -> CGFloat {
            let inset = min(margin, (high - low) / 2)
            return max(low + inset, min(high - inset, candidate))
        }
        let x = fit(center.x + drag.width / image.width, (visible.minX-image.minX)/image.width,
                    (visible.maxX-image.minX)/image.width, box.width/2 + 0.04)
        let y = fit(center.y - drag.height / image.height, (image.maxY-visible.maxY)/image.height,
                    (image.maxY-visible.minY)/image.height, box.height/2 + 0.04)
        return CGPoint(x: x, y: y)
    }

    static func selection(at tap: CGPoint, sourceAspect: CGFloat, canvas: CGSize, fill: Bool) -> CGRect? {
        guard canvas.width > 0, canvas.height > 0, sourceAspect > 0 else { return nil }
        let image = overlay(CGRect(x: 0, y: 0, width: 1, height: 1), sourceAspect: sourceAspect, canvas: canvas, fill: fill)
        guard image.contains(tap) else { return nil }
        let x = (tap.x - image.minX) / image.width, y = 1 - (tap.y - image.minY) / image.height
        let side = min(image.width, image.height) * 0.20
        let w = side / image.width, h = side / image.height
        return CGRect(x: min(1 - w, max(0, x - w / 2)), y: min(1 - h, max(0, y - h / 2)), width: w, height: h)
    }

    static func overlay(_ box: CGRect, sourceAspect: CGFloat, canvas: CGSize, fill: Bool) -> CGRect {
        let width = fill ? max(canvas.width, canvas.height * sourceAspect) : min(canvas.width, canvas.height * sourceAspect)
        let height = width / sourceAspect
        return CGRect(x: (canvas.width - width) / 2 + width * box.minX,
                      y: (canvas.height - height) / 2 + height * (1 - box.maxY),
                      width: width * box.width, height: height * box.height)
    }
}

// One actor per follow command aligns the selection with the latest preview
// before handing its rectangle to the camera.
actor FollowSequence {
    typealias Step = (CGImage) throws -> (box: CGRect, confidence: Float)?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pending: [CGImage] = []
    private var sequence: Step?
    private let makeTracker: (CGRect) -> Step
    private var lastBox: CGRect?
    enum Observation { case first(Data), waiting, tracked(CGRect) }

    init(makeTracker: @escaping (CGRect) -> Step = { bounds in
        let tracker = CameraTargetTracker.TrackingSequence(id: UUID(), bounds: bounds)
        tracker.request.trackingLevel = .accurate
        return { frame in try tracker.track(frame).map { ($0.boundingBox, $0.confidence) } }
    }) {
        self.makeTracker = makeTracker
    }

    private func image(_ pixels: CVPixelBuffer) throws -> CGImage {
        let input = CIImage(cvPixelBuffer: pixels)
        let scale = min(1, 640 / max(input.extent.width, input.extent.height))
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let frame = context.createCGImage(scaled, from: scaled.extent) else { throw FollowFailure.lost }
        return frame
    }

    func startLocal(_ pixels: CVPixelBuffer, box: CGRect, tap: Bool = false) throws {
        let frame = try image(pixels)
        var seed = box
        if tap {
            let request = VNGenerateObjectnessBasedSaliencyImageRequest()
            try? VNImageRequestHandler(cgImage: frame, options: [:]).perform([request])
            let point = CGPoint(x:box.midX, y:box.midY)
            var smallestArea: CGFloat = .infinity
            for observation in request.results?.first?.salientObjects ?? [] {
                let candidate: CGRect = observation.boundingBox
                let area = candidate.width * candidate.height
                if candidate.contains(point), area <= 0.65, area < smallestArea {
                    smallestArea = area
                    seed = candidate
                }
            }
        }
        let tracker = makeTracker(seed)
        lastBox = seed
        _ = try track(tracker, frame)
        sequence = tracker
    }

    func frame(_ pixels: CVPixelBuffer) throws -> Observation {
        let frame = try image(pixels)
        if let sequence { return .tracked(try track(sequence, frame)) }
        guard pending.count < 80 else { throw FollowFailure.stale }
        pending.append(frame)
        if pending.count == 1 {
            guard let data = CameraTargetTracker.jpeg(from: frame) else { throw TravelError.photo }
            return .first(data)
        }
        return .waiting
    }

    func seed(_ box: CGRect) throws {
        let tracker = makeTracker(box)
        lastBox = box
        for image in pending {
            try Task.checkCancellation()
            _ = try track(tracker, image)
        }
        pending.removeAll()
        sequence = tracker
    }
    private func track(_ tracker: Step, _ frame: CGImage) throws -> CGRect {
        guard let obs = try tracker(frame), obs.confidence >= 0.60 else { throw FollowFailure.lost }
        let box = obs.box
        guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(CGPoint(x: box.midX, y: box.midY)),
              box.width > 0.01, box.height > 0.01 else { throw FollowFailure.lost }
        if let previous = lastBox {
            guard hypot(box.midX - previous.midX, box.midY - previous.midY) < 0.20 else { throw FollowFailure.lost }
        }
        lastBox = box
        return box
    }
}

@MainActor
final class LunaSubjectFollower: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var lastSeenBox: CGRect?
    @Published private(set) var box: CGRect? {
        didSet {
            if box != nil, lastSeenBox != nil { lastSeenBox = nil }
            if (oldValue == nil) != (box == nil) {
                ValidationTrace.shared.record(.tracking_state, stage: box == nil ? "box_lost" : "box_available")
            }
        }
    }
    @Published private(set) var status = ""
    @Published private(set) var placementReading = ""
    private var placementErrors: [(CGFloat, CGFloat)] = []
    private var placementReportAt = 0.0

    private func measurePlacement(_ box: CGRect) {
        guard style != .relaxed, placementSession == nil else { return }
        let goal = compositionPoint(for: box)
        let dx = abs(box.midX - min(1-box.width/2, max(box.width/2,goal.x)))
        let dy = abs(box.midY - min(1-box.height/2, max(box.height/2,goal.y)))
        placementErrors.append((dx,dy))
        if placementErrors.count > 120 { placementErrors.removeFirst() }
        let now = ProcessInfo.processInfo.systemUptime
        guard placementErrors.count >= 10, now-placementReportAt > 1 else { return }
        placementReportAt = now
        let index = Int(ceil(Double(placementErrors.count)*0.9))-1
        let px = placementErrors.map { $0.0 }.sorted()[index], py = placementErrors.map { $0.1 }.sorted()[index]
        placementReading = String(format:"90%% of observed boxes within %.1f%% horizontally · %.1f%% vertically",Double(px)*100,Double(py)*100)
    }

    @Published private(set) var style = FollowStyle.centered
    private var thirds = AdaptiveThirds()
    private var lastMotionSample = -Double.infinity
    private var effectiveStyle: FollowStyle {
        guard style == .adaptive else { return style }
        switch thirds.rail { case .left: return .leftThird; case .right: return .rightThird; case .initial: return .custom }
    }
    private var compositionRequest: UUID?
    private var nextCompositionAttempt = 0.0
    private var compositionAttempts = 0
    private var appliedStyle: FollowStyle?
    @Published private(set) var framingFeedback: String?
    private var reportFramingChange = false
    var canRetryFraming: Bool { active && box != nil && compositionRequest == nil && compositionAttempts >= 3 && appliedStyle != effectiveStyle }

    func retryFraming() {
        guard canRetryFraming else { return }
        invalidateComposition()
        reportFramingChange = true
        framingFeedback = LP.text("正在重试构图。", "Retrying framing.")
        applyComposition()
    }
    private func invalidateComposition() {
        appliedStyle = nil; compositionAttempts = 0; nextCompositionAttempt = 0
        placementErrors.removeAll(); placementReading = ""
    }
    @Published private(set) var anchor: CGPoint?
    private(set) var placementSession: UUID?
    var session: UUID? { id }

    func beginPlacement(session: UUID) -> Bool {
        guard id == session, active, box != nil else { return false }
        placementSession = session
        return true
    }

    func finishPlacement(session: UUID, at point: CGPoint?) {
        guard placementSession == session, id == session else { return }
        placementSession = nil
        if let point {
            ValidationTrace.shared.record(.framing_requested, stage: "drag_commit",
                                          values: ["x": Double(point.x), "y": Double(point.y)])
            anchor = point; style = .custom; invalidateComposition(); applyComposition()
        }
    }

    func setFraming(_ next: FollowStyle, forNewSubject: Bool = false) {
        guard next != .relaxed else {
            framingFeedback = LP.text("原生跟拍暂未提供仅在边缘纠偏的模式。", "Native edge-only framing is unavailable.")
            return
        }
        if next != style { thirds = AdaptiveThirds(); lastMotionSample = -.infinity }
        if forNewSubject { style = next; anchor = nil; return }
        placementSession = nil
        if next == .custom && active && box == nil {
            framingFeedback = LP.text("主体回来后才能锁定当前位置。", "Wait for the subject to return before holding its position.")
            return
        }
        if next == style, active, next != .custom, compositionAttempts < 3 {
            framingFeedback = appliedStyle == effectiveStyle
                ? LP.text("相机已确认：\(style.label)", "Camera accepted: \(style.label)")
                : LP.text("构图目标：\(style.label)", "Framing target: \(style.label)")
            return
        }
        if next == .custom { holdPosition() } else {
            if next == .adaptive { anchor = box.map { CGPoint(x: $0.midX, y: $0.midY) } }
            style = next
        }
        invalidateComposition()
        reportFramingChange = active
        if active {
            framingFeedback = box == nil ? LP.text("主体回来后应用构图。", "Framing will apply when the subject returns.") : LP.text("已选 \(style.label)，等待相机确认。", "Selected \(style.label). Waiting for camera.")
        }
        applyComposition()
    }

    private func holdPosition() {
        anchor = box.map { CGPoint(x: $0.midX, y: $0.midY) }
        style = .custom
    }
    @Published var exitSeconds: Double? {
        didSet { if oldValue != exitSeconds, hasLocked { scheduleEnd() } }
    }
    private var hasLocked = false
    private var deadline: Task<Void, Never>?
    private var id: UUID?
    private var targetName = ""
    @Published private(set) var searching = false
    @Published private(set) var selectionFeedback = ""
    private var candidate: UUID?
    private var onSearchEnded: (() -> Void)?
    private var candidateFeed: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private weak var drive: TrackingViewModel?

    private func scheduleEnd() {
        deadline?.cancel(); deadline = nil
        guard let token = id, let seconds = exitSeconds, seconds.isFinite, seconds > 0 else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.id == token else { return }
            self?.stop(LP.text("跟拍结束。", "Timed follow complete."))
        }
    }
    func cancelSearch() {
        guard candidate != nil || searching else { return }
        candidate = nil; searching = false
        onSearchEnded?(); onSearchEnded = nil
        candidateFeed?.cancel(); candidateFeed = nil
        lookup?.cancel(); lookup = nil
    }

    private func endCurrent() {
        deadline?.cancel(); deadline = nil
        if let id { drive?.stopSubject(id) }
        id = nil; active = false; hasLocked = false
        box = nil; lastSeenBox = nil; placementSession = nil
        compositionRequest = nil; invalidateComposition()
        framingFeedback = nil; reportFramingChange = false
        thirds = AdaptiveThirds(); lastMotionSample = -.infinity
    }

    func stop(_ reason: String = "") { cancelSearch(); endCurrent(); status = reason }

    func startNative(box: CGRect, time: UInt64, stream: UUID, target: String, model: TrackingViewModel) {
        cancelSearch()
        endCurrent()
        let token = UUID()
        drive = model; id = token; active = true; targetName = target
        anchor = style == .adaptive ? CGPoint(x: box.midX, y: box.midY) : nil
        status = LP.text("相机正在锁定主体…", "Acquiring subject…")
        model.startSubject(id: token, stream: stream, time: time, box: box)
    }

    func previewInterrupted() {
        guard active, box != nil || lastSeenBox != nil else { return }
        box = nil
        lastSeenBox = nil
        placementSession = nil
        thirds.interrupt()
        if compositionRequest != nil {
            compositionRequest = nil
            invalidateComposition()
        }
        status = LP.text("等待同步的主体位置…", "Waiting for a current subject position…")
    }

    func observe(_ token: UUID, _ event: LunaDeepTrack.Event) {
        guard id == token else { return }
        switch event {
        case .locked(let rect):
            if !hasLocked { hasLocked = true; scheduleEnd() }
            if lastSeenBox != nil { ValidationTrace.shared.record(.tracking_state, stage: "firmware_resumed") }
            if (style == .custom || style == .adaptive) && anchor == nil { anchor = CGPoint(x: rect.midX, y: rect.midY) }
            box = rect
            if style == .adaptive, placementSession == nil, ValidationTrace.now - lastMotionSample >= 0.17,
               let sample = drive?.framingThumbnail(after: lastMotionSample) {
                lastMotionSample = sample.time
                if thirds.observe(box: rect, time: sample.time, image: sample.image) { invalidateComposition() }
            }
            measurePlacement(rect)
            ValidationTrace.shared.record(.tracking_decision, stage: "camera_box",
                values: ["x": Double(rect.midX), "y": Double(rect.midY), "width": Double(rect.width), "height": Double(rect.height)], period: 0.18)
            status = LP.text("正在跟拍「" + targetName + "」", "Tracking ‘" + targetName + "’")
            applyComposition()
        case .lost:
            if let last = box {
                lastSeenBox = last; box = nil; placementSession = nil
                thirds.interrupt()
                compositionRequest = nil; invalidateComposition()
                ValidationTrace.shared.record(.tracking_state, stage: "camera_lost")
            }
            status = LP.text("相机正在寻找原主体。", "Deep Track is looking for the subject.")
        case .previewUnavailable:
            previewInterrupted()
        case .idle:
            stop(LP.text("相机已结束跟拍。", "The camera ended tracking."))
        case .failed(let reason):
            stop(reason)
        }
    }
    private func applyComposition() {
        guard active, appliedStyle != effectiveStyle, compositionRequest == nil, compositionAttempts < 3,
              ProcessInfo.processInfo.systemUptime >= nextCompositionAttempt, let id, let box, let drive, let time = drive.preview.freshCameraTime else { return }
        guard style != .relaxed else { return }
        let target = compositionPoint(for: box)
        let rect = CGRect(x: max(0, min(1 - box.width, target.x - box.width / 2)),
                          y: max(0, min(1 - box.height, target.y - box.height / 2)), width: box.width, height: box.height)
        let sentStyle = effectiveStyle, sentAnchor = anchor, request = UUID()
        compositionRequest = request
        compositionAttempts += 1
        let sentAt = ValidationTrace.now
        ValidationTrace.shared.record(.framing_requested, at: sentAt, stage: "composition_send",
                                      values: ["x": Double(target.x), "y": Double(target.y)])
        drive.composeSubject(id: id, rect: rect, time: time) { [weak self] accepted in
            ValidationTrace.shared.record(.tracking_reply, stage: accepted ? "composition_ack" : "composition_unconfirmed",
                                          values: ["durationMs": (ValidationTrace.now-sentAt)*1000])
            guard let self, self.id == id, self.compositionRequest == request else { return }
            self.compositionRequest = nil
            guard self.effectiveStyle == sentStyle, self.anchor == sentAnchor else { self.applyComposition(); return }
            if accepted {
                self.appliedStyle = sentStyle
                if self.reportFramingChange {
                    self.framingFeedback = LP.text("相机已确认：\(sentStyle.label)", "Camera accepted: \(sentStyle.label)")
                    self.reportFramingChange = false
                }
            } else {
                self.nextCompositionAttempt = ProcessInfo.processInfo.systemUptime + 0.25
                if self.compositionAttempts >= 3 {
                    self.framingFeedback = LP.text("相机未确认构图，点一下可重试。", "Camera didn't confirm framing. Tap to retry.")
                }
            }
        }
    }

    private func compositionPoint(for box: CGRect) -> CGPoint {
        if style == .adaptive, let anchor {
            let x: CGFloat
            switch thirds.rail { case .initial: x = anchor.x; case .left: x = 1.0/3; case .right: x = 2.0/3 }
            return CGPoint(x: x, y: anchor.y)
        }
        switch effectiveStyle {
        case .adaptive, .centered: return CGPoint(x: 0.5, y: 0.5)
        case .leftThird: return CGPoint(x: 1.0/3, y: 0.5)
        case .rightThird: return CGPoint(x: 2.0/3, y: 0.5)
        case .custom, .relaxed: return anchor ?? CGPoint(x: box.midX, y: box.midY)
        }
    }

    private func failed(_ token: UUID, _ message: String) {
        if candidate == token {
            cancelSearch()
            if active { status = message + LP.text(" 仍在跟拍原主体。", " Still following the previous subject.") }
            else if drive?.trackingArmed == true { status = message + LP.text(" 头追仍开启。", " Head tracking is still on.") }
            else { status = message }
            selectionFeedback = status
        }
        else if id == token { endCurrent(); status = message }
    }

    // Speech identifies a target once. Vision aligns its box while the answer is in
    // flight. After handoff, every tracking box and recovery decision comes from Luna.
    func start(target: String, model: TrackingViewModel, prepare: @escaping () async throws -> Void = {}, locate: @escaping (Data) async throws -> CGRect,
               searchEnded: @escaping () -> Void, takeControl: @escaping () -> Bool) {
        cancelSearch()
        selectionFeedback = ""
        guard #available(iOS 17.4, *) else { searchEnded(); status = FollowFailure.unavailable.localizedDescription; return }
        let preview = model.preview
        guard let stream = preview.id, preview.live, model.controlTarget == .lunaDirect, model.lunaState == .connected,
              !model.calibrationPending, model.manualCenterID == nil,
              !model.lunaMetrics.panLimitActive, !model.lunaMetrics.tiltLimitActive else {
            searchEnded(); status = FollowFailure.inactive.localizedDescription; return
        }
        drive = model
        let token = UUID(), vision = FollowSequence()
        onSearchEnded = searchEnded
        candidate = token; searching = true
        status = LP.text("正在寻找「" + target + "」…", "Finding ‘" + target + "’…")
        candidateFeed = Task { [weak self] in
            guard let self else { return }
            do {
                try await prepare()
                try Task.checkCancellation()
                var lastFrame = ValidationTrace.now - 0.45
                var lastProgress = ValidationTrace.now
                let started = ValidationTrace.now
                while self.candidate == token && !Task.isCancelled {
                    guard preview.id == stream, preview.live, model.lunaState == .connected,
                          !model.calibrationPending, model.manualCenterID == nil, !model.shot.running,
                          !model.lunaMetrics.panLimitActive, !model.lunaMetrics.tiltLimitActive else { throw FollowFailure.inactive }
                    guard ValidationTrace.now - lastProgress < 0.85, ValidationTrace.now - started < 10 else { throw FollowFailure.stale }
                    if let frame = preview.trackingFrame(after: lastFrame) {
                        lastFrame = frame.time
                        lastProgress = ValidationTrace.now
                        let cameraTime = preview.freshCameraTime ?? preview.cameraTime
                        let observation = try await vision.frame(frame.pixels)
                        guard !Task.isCancelled, self.candidate == token, preview.id == stream else { return }
                        switch observation {
                        case .first(let jpeg):
                            self.lookup = Task {
                                do {
                                    let bounds = try await locate(jpeg)
                                    try Task.checkCancellation()
                                    try await vision.seed(bounds)
                                } catch {
                                    if self.candidate == token { self.failed(token, error.localizedDescription) }
                                }
                            }
                        case .waiting: break
                        case .tracked(let box):
                            if let cameraTime, preview.live, ValidationTrace.now - frame.time < 0.65 {
                                guard takeControl() else { throw FollowFailure.inactive }
                                self.onSearchEnded = nil
                                self.startNative(box: box, time: cameraTime, stream: stream, target: target, model: model)
                                return
                            }
                        }
                    }
                    try await Task.sleep(nanoseconds: 125_000_000)
                }
            } catch {
                if self.candidate == token { self.failed(token, error.localizedDescription) }
            }
        }
    }
}
