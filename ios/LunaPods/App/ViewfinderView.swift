import AVFoundation
import CoreVideo
import PhotosUI
import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct ViewfinderView: View {
    @ObservedObject var model: TrackingViewModel
    @ObservedObject var preview: LunaPreviewRenderer
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = false
    @State private var acousticMap = false
    @StateObject private var travel = TravelStudio()
    @StateObject private var follower = LunaSubjectFollower()
    @StateObject private var cameraFilters = LunaInCameraFilters()
    @StateObject private var coach = CompositionCoach()
    @StateObject private var lens = ViewfinderLens()
    @StateObject private var myLook = MyLookPreview()
    @StateObject private var visualAssistant = LiveVisualAssistant()
    @StateObject private var validation = ValidationCapture()
    @State private var previewingDemo: PendingDemo?
    @State private var previewingLunaTrack = false
    @AppStorage("validation.workstationLAN") private var validationLAN = ""
    private struct CloudPreviewTurn {
        let words: String
        let language: ConversationLanguage
        let endedAt: TimeInterval?
        let stream: UUID
        let selection: UUID?
        let expiresAt: TimeInterval
    }
    private struct NamedFollow {
        let style: FollowStyle?
        let duration: Double?
    }

    private struct DirectorClarification {
        let stream: UUID
        let request: String
        let until: TimeInterval
        let follow: NamedFollow?
    }

    @State private var pendingDirector: DirectorClarification?
    @State private var directorExecution = UUID()
    @AppStorage(LiveVisualProtocol.cloudConsentKey) private var cloudPreviewAllowed = false
    @State private var discloseCloudPreview = false
    @State private var pendingCloudPreview: CloudPreviewTurn?
    @State private var focusModeBusy = false
    @StateObject private var library = PhoneLibrary()
    @StateObject private var station = PocketStation()
    @State private var focusOpen = false
    @State private var referenceMoveOpen = false
    @State private var moveReference: ReferenceMovie?
    @State private var referenceSourceOpen = false
    @State private var referencePhotosOpen = false
    @State private var referenceCardOpen = false
    @State private var referenceItem: PhotosPickerItem?
    @State private var referenceMedia: ReferenceMedia?
    @State private var referenceHint = ""
    @State private var referenceBrief = ""
    @State private var referencePrevious: String?
    @State private var referenceAwaiting = false
    @State private var referenceLoading = false
    @State private var referenceTask: Task<Void, Never>?
    @State private var referenceToken = UUID()
    @State private var referenceGuide: (stream: UUID, anchor: CGRect)?
    @State private var workspaceOpen = false
    @State private var cardOpen = false
    @State private var targetEntry = false
    @State private var subject = ""
    @State private var travelSettings = false
    @State private var framingChoicesOpen = false
    @State private var chosenPhoto: PhotosPickerItem?
    @AppStorage("viewfinder.fill") private var fill = false
    @AppStorage("viewfinder.grid") private var grid = false
    @State private var toolsOpen = false
    @State private var afterTools: (() -> Void)?
    @State private var photoMode = false
    @State private var photoShutterPending = false
    @State private var moveMode = false
    @State private var handoff = GimbalHandoff()
    @State private var inputEpoch = UUID()
    @State private var headRequest: Task<Void, Never>?
    @AppStorage("viewfinder.usedDirectTouch") private var usedDirectTouch = false
    @AppStorage("viewfinder.placedSubject") private var placedSubject = false
    @State private var hidden = false
    @State private var focusMark: CGPoint?
    @State private var focusID = UUID()
    @State private var flipping = false
    @State private var guided = false
    @State private var shutterTeaching = false
    @State private var replaySeconds = 5.0
    @State private var waitingSince = ProcessInfo.processInfo.systemUptime
    @State private var showRetry = false
    private let clock = Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()
    private let cameraAccent = Color(red: 1, green: 0.81, blue: 0.28)

    private var connected: Bool { model.controlTarget == .lunaDirect && model.lunaState == .connected }
    private var visualContextReady: Bool {
        model.controlTarget == .lunaDirect && UIApplication.shared.applicationState == .active && travel.photo == nil && !toolsOpen && !settings &&
        !travelSettings && !acousticMap && !workspaceOpen && !cardOpen && !focusOpen && !referenceMoveOpen &&
        !referenceCardOpen && !referencePhotosOpen && !referenceSourceOpen
    }
    private var visualReady: Bool { visualContextReady && connected && preview.live }
    private func viewUnavailable(_ language: ConversationLanguage) -> String {
        if !visualContextReady {
            return language.line("Return to the viewfinder to use the current frame.", "回到取景页即可使用当前画面。")
        }
        if !connected {
            return language.line("Luna is disconnected. Reconnect to its Wi-Fi.", "相机连接已断开。请重新连接 Luna Wi-Fi。")
        }
        return language.line("Luna is connected. Waiting for a fresh frame.", "相机已连接，正在等待新的取景帧。")
    }

    private var framingHint: String {
        if follower.box != nil { return "Drag the outline to reframe. Tap outside it to stop following." }
        if follower.active || follower.searching { return "Waiting for the subject outline. Use Stop to end follow." }
        return "Tap to focus. Double-tap to follow."
    }

    private var headOwnsGimbal: Bool { model.trackingArmed || model.calibrationPending }
    private var owner: GimbalHandoff.Owner {
        if model.shot.running || model.pendingPlayback != nil { return .playback }
        if model.manualCenterID != nil { return .centering }
        if model.calibrationPending { return .calibrating }
        if model.shot.marking { return .marking }
        if model.trackingArmed { return .head }
        if follower.active { return .subject }
        return .manual
    }

    private var appActive: Bool { UIApplication.shared.applicationState == .active }

    private var cameraControlReady: Bool {
        !flipping && connected && appActive && travel.photo == nil && !cardOpen &&
        !settings && !acousticMap && !focusOpen && !travelSettings &&
        !model.lunaMetrics.panLimitActive && !model.lunaMetrics.tiltLimitActive && model.shot.shutter == .off
    }

    private func ready(for target: GimbalHandoff.Target) -> Bool {
        GimbalHandoff.inputReady(target, cameraReady: cameraControlReady, previewLive: preview.live)
    }
    private var motionReady: Bool { ready(for: .subject) }

    private func cancelPendingControl() {
        headRequest?.cancel(); headRequest = nil; model.cancelHeadProbe()
        follower.cancelSearch(); handoff.cancel()
    }

    private func requestControl(_ target: GimbalHandoff.Target) -> GimbalHandoff.Ticket? {
        guard GimbalHandoff.allows(target, from: owner, ready: ready(for: target)) else {
            if owner == .playback {
                travel.message = LP.text("请先停止当前运镜再切换控制。", "Stop the current move before switching control.")
            } else if owner == .calibrating {
                travel.message = LP.text("请先完成或取消头部校准。", "Finish or cancel head calibration first.")
            } else if owner == .centering {
                travel.message = LP.text("云台正在回中，请稍候。", "Gimbal is recentering.")
            } else if model.lunaMetrics.panLimitActive || model.lunaMetrics.tiltLimitActive {
                travel.message = LP.text("云台已到限位，请点回中。", "Gimbal hit a limit. Tap Recenter.")
            } else if !preview.live {
                travel.message = LP.text("等待实时预览恢复。", "Wait for live preview.")
            } else {
                travel.message = LP.text("请等待相机就绪。", "Wait for the camera to be ready.")
            }
            return nil
        }
        cancelPendingControl()
        return handoff.request(target, from: owner, ready: ready(for: target))
    }

    private func commitControl(_ ticket: GimbalHandoff.Ticket) -> Bool {
        guard handoff.commit(ticket, from: owner, ready: ready(for: ticket.target)) else { return false }
        inputEpoch = UUID()
        if ticket.target != .head && headOwnsGimbal { model.stopTracking() }
        if ticket.target != .subject && follower.active { follower.stop() }
        model.releaseStick()
        return true
    }

    private func startHead() {
        if headOwnsGimbal {
            if handoff.pending?.target == .subject { cancelPendingControl() }
            return
        }
        guard handoff.pending?.target != .head, let ticket = requestControl(.head) else { return }
        travel.message = "Checking AirPods motion…"
        headRequest = Task {
            let ready = await model.hasFreshHeadInput(for: ticket.id)
            guard !Task.isCancelled, handoff.pending == ticket else { return }
            guard ready else {
                handoff.cancel(.head); model.cancelHeadProbe()
                travel.message = model.headProbeMessage
                return
            }
            guard commitControl(ticket) else {
                model.cancelHeadProbe()
                travel.message = "Camera control changed while checking AirPods. Tap Head track again."
                return
            }
            follower.stop()
            travel.message = ""
            model.calibrateAndStart()
        }
    }

    private func startPlayback(_ run: () -> Void) {
        guard let ticket = requestControl(.playback), commitControl(ticket) else { return }
        run()
    }

    private var canPlayMove: Bool { GimbalHandoff.allows(.playback, from: owner, ready: motionReady) }
    private var canMove: Bool {
        !photoShutterPending && !flipping && !referenceCardOpen && !referencePhotosOpen && !referenceSourceOpen &&
        GimbalHandoff.allows(.manual, from: owner, ready: connected && preview.live) && !toolsOpen && !focusOpen && !referenceMoveOpen && !workspaceOpen && !settings && !acousticMap && !travelSettings && travel.photo == nil && scenePhase == .active
    }
    private var canRecord: Bool {
        !photoShutterPending && connected && model.shot.shutter == .off &&
            (model.recording == .recording || (model.recording == .idle && preview.live))
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            ZStack {
                picture.overlay {
                    GeometryReader { geo in
                        if grid && preview.live && travel.photo == nil {
                            let rect = AVMakeRect(aspectRatio: CGSize(width: preview.aspect, height: 1), insideRect: CGRect(origin: .zero, size: geo.size))
                            let area = fill ? CGRect(origin: .zero, size: geo.size) : rect
                            Path { path in
                                for ratio in [CGFloat(1) / 3, CGFloat(2) / 3] {
                                    let x = area.minX + area.width * ratio, y = area.minY + area.height * ratio
                                    path.move(to: CGPoint(x: x, y: area.minY))
                                    path.addLine(to: CGPoint(x: x, y: area.maxY))
                                    path.move(to: CGPoint(x: area.minX, y: y))
                                    path.addLine(to: CGPoint(x: area.maxX, y: y))
                                }
                            }.stroke(.white.opacity(0.52), lineWidth: 0.6).shadow(radius: 1)
                        }
                        if let p = focusMark, preview.live, !follower.active {
                            let mark = SubjectFraming.overlay(CGRect(origin: p, size: .zero), sourceAspect: preview.aspect, canvas: geo.size, fill: fill)
                            RoundedRectangle(cornerRadius: 3).strokeBorder(cameraAccent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])).frame(width: 34, height: 34)
                                .position(x: mark.midX, y: mark.midY)
                        }
                        if let box = follower.box ?? follower.lastSeenBox, preview.live, travel.photo == nil {
                            let rect = SubjectFraming.overlay(box, sourceAspect: preview.aspect, canvas: geo.size, fill: fill)
                            let waiting = follower.box == nil
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(waiting ? Color.yellow : Color.green, style: StrokeStyle(lineWidth: 2, dash: waiting ? [6, 3] : []))
                                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                                .allowsHitTesting(false)
                        }
                        if let guide = referenceGuide, preview.id == guide.stream, preview.live, travel.photo == nil {
                            let rect = SubjectFraming.overlay(guide.anchor, sourceAspect: preview.aspect, canvas: geo.size, fill: fill)
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        }
                    }.allowsHitTesting(false)
                }.overlay {
                    if preview.live && connected && travel.photo == nil && scenePhase == .active {
                        ViewfinderTouchSurface(stream: preview.id, aspect: preview.aspect, fill: fill,
                            manual: canMove, session: follower.session, box: follower.box,
                            tap: tapViewfinder, cameraTime: { preview.freshCameraTime },
                            select: { usedDirectTouch = true; follow(at: $0, canvas: $1, time: $2) }, pinch: { state, scale, stream in
                                guard !flipping, !model.shot.running, model.pendingPlayback == nil else { return }
                                lens.pinch(state, scale: scale, camera: model, stream: stream)
                            }, flip: flipViewfinder,
                            move: { id, command, began, stream in
                                if began { usedDirectTouch = true; cancelPendingControl() }
                                model.moveStick(id: id, command: command, began: began, stream: stream)
                            }, release: { model.releaseStick(id: $0) },
                            pickUp: { follower.beginPlacement(session: $0) },
                            place: { id, point in
                                follower.finishPlacement(session: id, at: point)
                                if point != nil { placedSubject = true }
                            }).id(inputEpoch)
                    }
                }.overlay {
                    if preview.live && connected && travel.photo == nil && myLook.splitPosition != nil {
                        MyLookSplitHandle(look: myLook, aspect: preview.aspect, fill: fill)
                    }
                }.ignoresSafeArea()
                if travel.photo == nil, !coach.choices.isEmpty, coach.subject == follower.session, follower.box != nil {
                    VStack {
                        Spacer()
                        HStack {
                            ForEach(Array(coach.choices.enumerated()), id: \.offset) { index, choice in
                                Button("\(index+1) · \(choice.label)") { execute(.chooseComposition(index)) }
                                    .buttonStyle(.borderedProminent).tint(.black.opacity(0.8))
                                    .accessibilityHint(choice.reason)
                            }
                        }.padding(.bottom, wide ? 96 : 166)
                    }
                }
                if travel.photo == nil, !lens.feedback.isEmpty {
                    Text(lens.feedback).font(.subheadline.monospacedDigit()).padding(8)
                        .background(.black.opacity(0.75), in: Capsule()).offset(y: 52).allowsHitTesting(false)
                }
                if connected, travel.photo == nil, let warning = limitWarning {
                    VStack {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(10).background(.black.opacity(0.85), in: Capsule())
                        Spacer()
                    }.padding(.top, 70).allowsHitTesting(false)
                }
                if let photo = travel.displayedPhoto {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: photo).resizable().scaledToFit().ignoresSafeArea()
                }
                if let photo = travel.displayedPhoto, travel.rawNeedsSubject || travel.pendingPortrait != nil {
                    GeometryReader { picker in
                        Color.clear.contentShape(Rectangle()).onTapGesture { point in
                            let image = AVMakeRect(aspectRatio:photo.size,insideRect:CGRect(origin:.zero,size:picker.size))
                            guard image.contains(point) else { return }
                            let target = CGPoint(x: (point.x - image.minX) / image.width,
                                                 y: 1 - (point.y - image.minY) / image.height)
                            if travel.rawEditing { travel.selectRawSubject(target) }
                            else { travel.pickPortraitFace(target) }
                        }
                    }.ignoresSafeArea()
                } else if travel.photo != nil {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        model.releaseStick(); hidden.toggle()
                    }.accessibilityHidden(true)
                }
                if hidden && travel.photo == nil {
                    VStack { HStack { Spacer(); Button { hidden = false } label: { Image(systemName: "rectangle.inset.filled").padding() }.accessibilityLabel("Show controls") }; Spacer() }
                }
                if hidden && (owner != .manual || handoff.pending != nil) {
                    VStack { Spacer(); Button { execute(.stopMotion); hidden = false } label: {
                        Label("Stop movement", systemImage: "stop.fill")
                    }.buttonStyle(.borderedProminent).tint(.black.opacity(0.76)).padding() }
                }
                if !hidden {
                    VStack(spacing: 0) {
                        header
                            .padding(.horizontal, wide ? 18 : 16)
                            .background(LinearGradient(colors: [.black.opacity(0.78), .black.opacity(0.05)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top))
                        if validation.recording { validationControls }
                        if referenceMedia != nil || !referenceHint.isEmpty || referenceLoading {
                            HStack { referencePanel; Spacer(minLength: 0) }.padding(.horizontal, 12)
                        } else if connected && preview.live && travel.photo == nil {
                            HStack(alignment: .top) {
                                MyLookControls(look: myLook, takePhoto: { execute(.capture) })
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 12)
                        }
                        Spacer(minLength: 0)
                        if travel.photo != nil {
                            photoTray(wide: wide, height: geometry.size.height)
                        } else if photoShutterPending {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(travel.message).font(.caption)
                                if owner != .manual || follower.searching || handoff.pending != nil {
                                    Button("Stop movement") { execute(.stopMotion) }
                                }
                            }
                            .padding(12).background(.black.opacity(0.76), in: Capsule())
                        } else if !connected || !preview.live {
                            if travel.listening {
                                voiceFeedback
                                    .padding(12)
                                    .background(.black.opacity(0.76))
                            }
                        } else if wide {
                            HStack {
                                Spacer()
                                VStack(spacing: 8) { shutter; if !moveMode { centerButton } }
                                    .padding(10).background(.ultraThinMaterial, in: Capsule())
                                    .padding(.trailing, 12)
                            }
                            Spacer(minLength: 0)
                            HStack { feedback; Spacer(); modeSwitch; Spacer(); if moveMode { designButton } }
                                .padding(.horizontal, 20).background(.black.opacity(0.76))
                        } else {
                            VStack(spacing: 6) {
                                HStack { feedback; Spacer(minLength: 8); if moveMode { designButton } }
                                modeSwitch
                                HStack(alignment: .center) {
                                    Color.clear.frame(width: 48, height: 44).frame(maxWidth: .infinity)
                                    shutter.frame(maxWidth: .infinity)
                                    if !moveMode { centerButton.frame(maxWidth: .infinity) } else { Color.clear.frame(width: 48, height: 44).frame(maxWidth: .infinity) }
                                }
                            }
                            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 7)
                            .background(LinearGradient(colors: [.black.opacity(0.68), .black.opacity(0.94)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .bottom))
                        }
                    }
                }
            }
        }
        .confirmationDialog(LP.text("跟拍构图", "Framing"), isPresented: $framingChoicesOpen, titleVisibility: .visible) {
            ForEach(FollowStyle.available, id: \.self) { style in
                Button(style.label) { setSubjectFraming(style) }
            }
            Button(LP.text("取消", "Cancel"), role: .cancel) {}
        }
        .statusBarHidden(true)
        .background(Color(white: 0.068).ignoresSafeArea())
        .foregroundStyle(.white)
        .fullScreenCover(isPresented: $acousticMap, onDismiss: resumeFinder) {
            AcousticMapView(studio: travel)
        }
        .sheet(isPresented: $toolsOpen, onDismiss: {
            if !follower.active { model.releaseStick() }
            let action = afterTools; afterTools = nil; action?()
        }) { cameraTools }
        .sheet(isPresented: $focusOpen) {
            FocusCueView(model: model, preview: preview, studio: travel)
        }
        .confirmationDialog("Use reference", isPresented: $referenceSourceOpen, titleVisibility: .visible) {
            Button("iPhone Photos") { referencePhotosOpen = true }
            Button("Luna SD card") {
                cancelPendingControl()
                model.setViewfinderOpen(false)
                referenceCardOpen = true
            }.disabled(!canReadCardReference)
            Button("Cancel", role: .cancel) {}
        } message: {
            if !canReadCardReference { Text("The Luna SD card is available when the camera is connected and idle.") }
        }
        .photosPicker(isPresented: $referencePhotosOpen, selection: $referenceItem,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, photoLibrary: .shared())
        .onChange(of: referenceItem) { item in
            if let item { referenceItem = nil; loadReference(item) }
        }
        .sheet(isPresented: $referenceCardOpen, onDismiss: {
            model.setViewfinderOpen(true)
            startVoiceOnEntry()
        }) { CardReferencePicker(model: model, onSelect: selectReference) }
        .sheet(isPresented: $referenceMoveOpen, onDismiss: { moveReference = nil }) {
            ClipMotionView(studio: travel, camera: model, canPlay: canPlayMove, play: { frames in
                guard FilmMoveDirector.valid(frames) else { return }
                startPlayback {
                    referenceMoveOpen = false; hidden = false
                    model.playReference(frames)
                }
            }, reference: moveReference)
        }
        .sheet(isPresented: $settings, onDismiss: resumeFinder) {
            NavigationStack {
                ContentView(model: model)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("返回取景", "Back to viewfinder")) { settings = false } } }
            }.preferredColorScheme(.dark)
        }
        .sheet(item: $previewingDemo) { item in
            NavigationStack {
                VStack(spacing: 12) {
                    if item.screenVideo != nil && item.lunaVideo != nil {
                        Picker("Track", selection: $previewingLunaTrack) {
                            Text("iPhone Screen").tag(false)
                            Text("Luna Ultra").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                    }
                    if let url = (previewingLunaTrack ? item.lunaVideo : item.screenVideo) ?? item.previewVideo {
                        VideoPlayer(player: AVPlayer(url: url))
                            .id(url)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal)
                    }
                    HStack(spacing: 16) {
                        Button(role: .destructive) {
                            previewingDemo = nil
                            validation.deleteDemo(item)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        Button {
                            previewingDemo = nil
                            validation.sendSingleDemo(item, to: captureDestination)
                        } label: {
                            Label("Send to Windows", systemImage: "arrow.up.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(validation.uploading || captureDestination == nil)
                    }
                    .padding(.bottom)
                }
                .navigationTitle("Demo \(item.shortTag)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { previewingDemo = nil }
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .onAppear {
            validation.workstation(captureDestination, active: scenePhase == .active)
            travel.onCommand = { execute($0) }
            travel.cameraStream = { preview.id }
            travel.cameraSubject = { follower.session }
            myLook.onVoiceResult = { travel.cameraFeedback($0) }
            myLook.subjectForFrame = { [weak follower] in
                guard let follower, follower.active else { return nil }
                return follower.box ?? .null
            }
            travel.onLiveLook = { action, end in
                guard travel.photo == nil else { return false }
                guard preview.live, connected, appActive, !workspaceOpen, !settings, !acousticMap else {
                    switch action {
                    case .freshBright, .globalTone:
                        travel.cameraFeedback(LP.feedback("实时取景恢复后，可再次调整画面。", "Adjust the look again once the live preview is back."))
                        return true
                    default: return false
                    }
                }
                let turn = travel.currentVoiceTurn
                myLook.voice(action, since: end) { line in
                    if travel.currentVoiceTurn == turn { travel.cameraFeedback(line) }
                }
                return true
            }
            travel.onVoiceTurn = { keep in
                cancelVisualAnalysis(keepClarification: keep)
                if referenceTask != nil && !referenceLoading {
                    cancelReferenceWork()
                    referenceHint = ""
                }
            }
            travel.onReferenceDirection = interpretReference
            travel.onViewfinderAssistant = routeVoiceAnalysis
            travel.cameraContext = {
                return (preview.live ? "live" : "no frames") +
                    ", recording " + String(describing: model.recording) + ", subject " + (follower.box == nil ? "unselected" : "selected")
            }
            openRequestedCamera()
            station.handle = { request in await handleStation(request) }
            model.handleAppActive(scenePhase == .active)
            model.setViewfinderOpen(!settings && !acousticMap)
            startVoiceOnEntry()
        }
        .sheet(isPresented: $workspaceOpen, onDismiss: resumeFinder) {
            PocketWorkspace(library: library, station: station, myLook: myLook,
                            edit: { try travel.importWorkspacePhoto($0) },
                            editRaw: { travel.reviewLibraryRaw($0, library: library) },
                            card: { model.setViewfinderOpen(false); cardOpen = true })
                .sheet(isPresented: $cardOpen, onDismiss: { model.setViewfinderOpen(station.enabled) }) { CameraCardBrowser(model: model, library: library) }
        }
        .onChange(of: station.code) { _ in
            if workspaceOpen && !cardOpen { model.setViewfinderOpen(station.enabled) }
        }
        .sheet(isPresented: $travelSettings, onDismiss: resumeFinder) {
            TravelSettingsView(studio: travel, location: travel.location)
        }
        .alert(LP.text("跟拍哪个主体？", "Which subject should the camera track?"), isPresented: $targetEntry) {
            TextField(LP.text("例如：左边的红色巴士", "For example, the red bus on the left"), text: $subject)
            Button(LP.text("开始跟拍", "Track subject")) { execute(.follow(subject)); subject = "" }
                .disabled(subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(LP.text("取消", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog("Allow cloud preview analysis?", isPresented: $discloseCloudPreview, titleVisibility: .visible) {
            Button("Allow") { allowCloudPreview() }
            Button("Cancel", role: .cancel) {
                let language = pendingCloudPreview?.language ?? travel.replyLanguage
                pendingCloudPreview = nil
                travel.cameraFeedback(language.line("Cloud preview analysis cancelled.", "已取消云端画面分析。"))
            }
        } message: {
            Text("Alibaba Cloud can receive one preview image, your words, the reply language, advice and tracking flags, and current look settings. Clarification can include the previous request. Reset permission in Assistant voice settings.")
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraLaunch.notification)) { _ in openRequestedCamera() }
        .onReceive(model.subjectEvents) { follower.observe($0.0, $0.1) }
        .onReceive(model.recordingCues) { cue in travel.announceRecording(cue) }
        .onChange(of: model.shot) { shot in
            if !shot.message.isEmpty {
                travel.message = shot.message
                if shot.message == LP.text("已记起点", "Start marked") || shot.message == LP.text("已记终点", "End marked") {
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                if travel.listening {
                    // In shutter teaching, let recording confirmation finish without interruption.
                    if !shutterTeaching { travel.speak(shot.message) }
                }
                if shot.shutter == .off && !shot.marking { shutterTeaching = false }
            }
        }
        .onDisappear {
            validation.stop(using: travel.localVisionTarget)
            cancelVisualAnalysis()
            clearReference()
            travel.onReferenceDirection = nil
            coach.clear(); lens.reset(); myLook.detach(); travel.onLiveLook = nil
            travel.onViewfinderAssistant = nil; travel.onVoiceTurn = nil
            myLook.onVoiceResult = nil; myLook.subjectForFrame = nil
            cancelPendingControl(); station.stop(); station.handle = nil
            model.cancelShot()
            if headOwnsGimbal { model.stopTracking() }
            follower.stop(); travel.suspend(); travel.onCommand = nil; travel.cameraContext = nil
            travel.cameraStream = nil; travel.cameraSubject = nil
        }
        .onChange(of: chosenPhoto) { item in
            if let item { toolsOpen = false; model.cancelShot(); follower.stop(); model.releaseStick(); travel.importPhoto(item); chosenPhoto = nil }
        }
        .onChange(of: travel.shareLocation) { travel.location.configure($0) }
        .onChange(of: visualContextReady) { ready in
            if !ready { cancelVisualAnalysis() }
        }
        .onChange(of: travel.listening) { listening in
            if !listening { cancelVisualAnalysis() }
        }
        .onChange(of: cloudPreviewAllowed) { allowed in
            if !allowed { cancelVisualAnalysis() }
        }
        .onChange(of: follower.session) { session in
            if coach.subject != session { coach.clear() }
            if visualAssistant.phase != .idle || pendingCloudPreview != nil {
                cancelVisualAnalysis()
                travel.cameraFeedback(travel.replyLanguage.line("The subject changed. Try again with the current view.",
                                                               "主体已变化，请对当前画面再说一次。"))
            }
        }
        .onChange(of: follower.box != nil) { selected in
            guard selected, let pendingDirector, pendingDirector.stream == preview.id,
                  pendingDirector.until > ProcessInfo.processInfo.systemUptime,
                  visualAssistant.phase == .idle, let target = travel.localVisionTarget else { return }
            self.pendingDirector = nil
            guard pendingDirector.follow == nil else { return }
            submitPairedLook(pendingDirector.request, language: travel.replyLanguage, since: nil, target: target, selection: follower.session)
        }
        .onChange(of: follower.selectionFeedback) { message in
            if !message.isEmpty { travel.cameraFeedback(message) }
        }
        .onChange(of: model.recenterReadyForConfirmation) { ready in
            if ready && travel.listening {
                travel.cameraFeedback(travel.replyLanguage.line(
                    "Face the direction you want to use as straight ahead. Hold still and say “Luna, confirm center”, or tap Confirm center.",
                    "面向你希望作为正前方的方向，保持头部不动，说「Luna，确认回中」，也可以点屏幕上的「确认回中」。"))
            }
        }
        .onChange(of: scenePhase) { phase in
            validation.workstation(captureDestination, active: phase == .active)
            if phase == .background { validation.stop(using: travel.localVisionTarget) }
            model.handleAppActive(phase == .active, background: phase == .background)
            if phase != .active {
                coach.clear(); lens.reset()
                if phase == .background || handoff.pending?.target != .head { cancelPendingControl() }
            }
            if phase != .active && follower.active { follower.stop(LP.text("应用离开前台，跟拍已停止", "App inactive. Subject tracking stopped.")) }
            if phase == .background { cancelReferenceWork(); travel.suspend(); station.stop() }
            else if phase == .active { openRequestedCamera(); travel.location.configure(travel.shareLocation); startVoiceOnEntry() }
            else { model.releaseStick() }
        }
        .onChange(of: travel.localVisionKey) { _ in
            validation.workstation(captureDestination, active: scenePhase == .active)
        }
        .onChange(of: validationLAN) { _ in
            validation.workstation(captureDestination, active: scenePhase == .active)
        }
        .onChange(of: preview.live) { live in
            ValidationTrace.shared.record(.camera_connection, stage: live ? "preview_live" : "preview_interrupted")
            if !live {
                coach.clear(); referenceGuide = nil; lens.reset(); focusID = UUID(); focusMark = nil; hidden = false
                if handoff.pending?.target != .head { cancelPendingControl() }
                follower.previewInterrupted()
                if model.shot.running { model.cancelShot() }
                model.releaseStick()
                restartPreviewWait()
            }
        }
        .onChange(of: model.lunaState) { state in
            switch state {
            case .connecting: ValidationTrace.shared.record(.camera_connection, stage: "connecting")
            case .connected: ValidationTrace.shared.record(.camera_connection, stage: "connected")
            case .disconnected: ValidationTrace.shared.record(.camera_connection, stage: "disconnected")
            case .failed: ValidationTrace.shared.record(.camera_connection, stage: "failed")
            }
            if state == .connected {
                restartPreviewWait()
            } else {
                cancelPendingControl()
                inputEpoch = UUID()
                if follower.active {
                    follower.stop("Connection interrupted. Choose the subject again.")
                }
            }
        }
        .onChange(of: model.cameraMessage) { msg in
            if let msg, msg.contains("原片") || msg.contains("相机已应答快门") || msg.localizedCaseInsensitiveContains("shutter") || msg.localizedCaseInsensitiveContains("original photo") {
                travel.message = msg
                if travel.listening && !msg.contains("已发送") && !msg.localizedCaseInsensitiveContains("sent") { travel.speak(msg) }
            }
        }
        .onReceive(clock) { _ in
            preview.refresh(at: ProcessInfo.processInfo.systemUptime)
            if !model.shot.running && !model.shot.marking && !headOwnsGimbal && !follower.active && !cardOpen && model.recording == .idle {
                Task { await cameraFilters.refreshIfNeeded(connected: connected, live: preview.live, idle: true, using: filterRequest) }
            }
            let retry = connected && !preview.live && ProcessInfo.processInfo.systemUptime - waitingSince > 5
            if retry != showRetry { showRetry = retry }
        }
    }

    private func restartPreviewWait() {
        waitingSince = ProcessInfo.processInfo.systemUptime
        showRetry = false
    }

    private func photoTray(wide: Bool, height: CGFloat) -> some View {
        TravelPhotoControls(studio: travel, wide: wide, settings: openTravelSettings, useReference: showReferenceSources, keepInLibrary: {
            guard let data = travel.workspaceJPEG else { return }
            do { try library.keep(data); travel.message = "Saved in Library" }
            catch { travel.message = error.localizedDescription }
        }).frame(maxHeight: wide ? height * 0.60 : height * 0.43)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Luna Ultra").font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(connected ? Color.green : .gray).frame(width: 5, height: 5)
                    Text(linkLabel).font(.caption)
                }.foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 2)
            if myLook.enabled && connected && preview.live && travel.photo == nil {
                MyLookCompareButton(look: myLook)
            }
            if (connected && travel.photo == nil) || headOwnsGimbal {
            Button { execute(headOwnsGimbal || handoff.pending?.target == .head ? .stop : .start) } label: {
                VStack(spacing: 1) {
                    Image(systemName: "airpodspro")
                    Text(headOwnsGimbal || handoff.pending?.target == .head ? "Stop" : "Head track").font(.caption2)
                }.frame(minWidth: 48, minHeight: 44)
            }.accessibilityLabel(headOwnsGimbal || handoff.pending?.target == .head ? "Stop head tracking" : "Start head tracking")
                .disabled(!connected && !headOwnsGimbal)
                .foregroundStyle(headOwnsGimbal ? cameraAccent : .white)
            }
            Button(action: openWorkspace) { Image(systemName: "photo.on.rectangle").frame(width: 44, height: 44) }
                .disabled(photoShutterPending)
                .accessibilityLabel("Library").accessibilityIdentifier("studio.open")
            Button {
                if travel.listening { cancelVisualAnalysis() }
                travel.toggleVoice()
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: travel.isActivelyListening ? "waveform" : (travel.listening ? "mic" : "mic.slash"))
                    if travel.listening {
                        Text(travel.isActivelyListening ? LP.text("正在听", "Listening") : LP.text("暂停", "Paused"))
                            .font(.caption2)
                    }
                }.frame(minWidth: 44, minHeight: 44)
                 .foregroundStyle(travel.isActivelyListening ? .black : .white)
                 .background(travel.isActivelyListening ? cameraAccent : .clear, in: Capsule())
            }.accessibilityLabel(travel.listening ? LP.text("关闭语音收听", "Turn off voice listening") : LP.text("开启语音收听", "Turn on voice listening"))
                .accessibilityIdentifier("viewfinder.microphone")
            Button { cancelPendingControl(); if !follower.active { model.releaseStick() }; toolsOpen = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.accessibilityLabel("Camera controls").accessibilityIdentifier("shot.menu")
        }.font(.system(size: 18, weight: .medium)).frame(minHeight: 52)
    }

    private func fromTools(_ action: @escaping () -> Void) { afterTools = action; toolsOpen = false }

    private var captureDestination: LocalVisionClient.Target? {
        travel.localVisionTarget?.captureLAN(validationLAN)
    }

    private var validationControls: some View {
        HStack(spacing: 13) {
            Image(systemName: "record.circle.fill").foregroundStyle(.red)
            Text("TEST \(validation.tag) · \(validation.markNumber)").monospacedDigit()
            Button("Mark") { validation.mark() }.accessibilityLabel("Mark timing sync")
            Button("Stop") { validation.stop(using: travel.localVisionTarget) }
                .accessibilityLabel("Stop validation recording")
        }.font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 5)
            .background(.black.opacity(0.84), in: Capsule()).foregroundStyle(.white)
    }

    private var cameraTools: some View {
        NavigationStack {
            List {
                Section("Validation recording") {
                    if validation.recording {
                        Button("Stop recording") { fromTools { validation.stop(using: travel.localVisionTarget) } }
                    } else {
                        Button {
                            fromTools { validation.startDemo(preview: preview, destination: captureDestination) }
                        } label: {
                            Label("Record demo", systemImage: "record.circle")
                        }.disabled(!preview.live || validation.preparing || validation.uploading)
                        Text("Records the iPhone screen and Luna viewfinder. Preview and delete bad takes on iPhone, then send good takes to Windows.").font(.footnote)
                        if !validation.pendingDemos.isEmpty {
                            ForEach(validation.pendingDemos) { item in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Demo \(item.shortTag)").font(.subheadline.weight(.medium))
                                        Text(String(format: "%.1f MB · %@", item.sizeMB,
                                                    item.createdAt.formatted(date: .omitted, time: .shortened)))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if item.previewVideo != nil {
                                        Button {
                                            previewingLunaTrack = item.screenVideo == nil
                                            previewingDemo = item
                                        } label: {
                                            Image(systemName: "play.circle.fill").font(.title3)
                                        }.buttonStyle(.borderless)
                                    }
                                    Button {
                                        validation.sendSingleDemo(item, to: captureDestination)
                                    } label: {
                                        Image(systemName: "arrow.up.circle.fill").font(.title3)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(validation.uploading || captureDestination == nil)
                                    Button(role: .destructive) {
                                        validation.deleteDemo(item)
                                    } label: {
                                        Image(systemName: "trash").font(.body)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(validation.uploading)
                                }
                            }
                            Button("Send all \(validation.pendingDemos.count) demo(s) to Windows") { validation.sendDemos() }
                                .disabled(validation.uploading || captureDestination == nil)
                        }
                        if !validation.demoFiles.isEmpty {
                            ShareLink(items: validation.demoFiles) {
                                Label("Share demo files", systemImage: "square.and.arrow.up")
                            }
                        }
                        DisclosureGroup("Recording settings") {
                            TextField("Windows LAN or Tailscale IPv4", text: $validationLAN).keyboardType(.numbersAndPunctuation)
                                .autocorrectionDisabled()
                            Button("Test workstation connection") { validation.testWorkstationConnection(captureDestination) }
                                .disabled(validation.preparing || validation.uploading)
                            Button("Record timing only") { fromTools { validation.start() } }
                                .disabled(validation.preparing || validation.uploading)
                        }
                    }
                    if !validation.message.isEmpty { Text(validation.message).font(.footnote) }
                    if let file = validation.file, !validation.recording {
                        ShareLink("Share timing log", item: file)
                        Button("Send to Windows") { validation.retry(using: travel.localVisionTarget) }
                            .disabled(validation.uploading || travel.localVisionTarget == nil)
                    }
                }
                Section("Framing") {
                    Text(framingHint).font(.footnote)
                    Text("Drag to steer, pinch to zoom, or triple-tap to flip.").font(.footnote)
                    Button("Hide controls") { fromTools { hidden = true } }
                    if !model.previewTraffic.isEmpty { LabeledContent("Preview traffic", value: model.previewTraffic).font(.footnote) }
                    Toggle("Composition grid", isOn: $grid)
                    Toggle("Fill screen", isOn: $fill).disabled(travel.photo != nil)
                    Button {
                        fromTools { if follower.active { execute(.stopSubject) } else { targetEntry = true } }
                    } label: { Label(follower.active ? "Stop tracking subject" : "Track a subject", systemImage: "viewfinder") }
                    Picker(LP.text("跟拍构图", "Framing"), selection: Binding(
                        get: { follower.style }, set: { setSubjectFraming($0) })) {
                        ForEach(FollowStyle.available, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    if let receipt = follower.framingFeedback { Text(receipt).font(.footnote) }
                    if follower.canRetryFraming { Button(LP.text("重试构图", "Retry framing")) { follower.retryFraming() } }
                    Menu("Autofocus mode") {
                        Button("Continuous · moving subject") { setFocusMode(3, label: "Continuous AF") }
                        Button("Single · still subject") { setFocusMode(1, label: "Single AF") }
                        Button("Product showcase") { setFocusMode(6, label: "Product Showcase AF") }
                    }.disabled(!connected || focusModeBusy || model.shot.running)
                    if !afModeStatus.isEmpty { Text(afModeStatus).font(.footnote) }
                    cameraFilterControls
                    DisclosureGroup("Manual joystick") {
                        CameraStick(enabled: canUseFallbackStick, move: { model.moveStick(id: $0, command: $1, began: $2) }, release: { model.releaseStick(id: $0) })
                            .frame(width: 108, height: 108).frame(maxWidth: .infinity)
                    }
                }
                Button {
                    fromTools { showReferenceSources() }
                } label: {
                    Label("Use reference", systemImage: "photo.on.rectangle")
                }.disabled(referenceLoading || travel.busy)
                DisclosureGroup("More move controls") {
                    Picker(LP.text("跟拍时长", "Follow duration"), selection: $follower.exitSeconds) {
                        Text(LP.text("持续跟拍", "Continuous")).tag(nil as Double?)
                        Text(LP.text("跟五秒后出画", "Hold after 5 seconds")).tag(Optional(5.0))
                        Text(LP.text("跟十秒后出画", "Hold after 10 seconds")).tag(Optional(10.0))
                    }
                    Button { fromTools { execute(.designMove("")) } } label: { Label("Design a move", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    Button { fromTools { focusOpen = true } } label: { Label("A/B focus cues", systemImage: "scope") }
                        .disabled(!canMark || headOwnsGimbal)
                    Button("Mark start") { fromTools { execute(.markStart) } }.disabled(!canMark)
                    Button("Mark end") { fromTools { execute(.markEnd) } }.disabled(!canMark)
                    Button("Replay in five seconds") { fromTools { execute(.playMove(5)) } }
                        .disabled(!canMark || model.shot.start == nil || model.shot.end == nil)
                    Button("Teach with AirPods") { fromTools { startGuided() } }.disabled(!connected || !preview.live || model.shot.running)
                    Button("Teach with shutter (saves a rehearsal)") { fromTools { armShutter() } }.disabled(!canMark || model.recording != .idle)
                }
                DisclosureGroup("Photo options") {
                    Button("Ask about the scene") { fromTools { execute(.ask(.scene, "")) } }.disabled(!preview.live || travel.busy)
                    Button("Save a preview frame to iPhone Photos") { fromTools { execute(.previewPhoto) } }
                        .disabled(!preview.live || travel.busy || photoShutterPending)
                    Button("Review a preview frame") {
                        fromTools {
                            guard visualReady, owner == .manual, !follower.searching else { return }
                            model.releaseStick()
                            hidden = false
                            travel.capture(preview)
                        }
                    }.disabled(!preview.live || travel.busy || owner != .manual || follower.searching)
                    PhotosPicker(selection: $chosenPhoto, matching: .images) { Label("Open a photo", systemImage: "photo") }
                    Button("Travel assistant") { fromTools { openTravelSettings() } }
                }
                Section {
                    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "?"
                    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "?"
                    LabeledContent("LunaPods version",value:"\(version) (\(build))")
                DisclosureGroup("Connection details") {
                    Text([preview.formatLabel, model.previewTraffic].filter { !$0.isEmpty }.joined(separator: " · ").isEmpty
                         ? linkLabel : [preview.formatLabel, model.previewTraffic].filter { !$0.isEmpty }.joined(separator: " · "))
                    if model.lunaMetrics.roundTripMilliseconds > 0 {
                        Text("Control reply \(Int(model.lunaMetrics.roundTripMilliseconds.rounded())) ms · \(model.lunaMetrics.gimbalAckTimeouts) timeouts")
                    }
                    Text(model.lunaMetrics.previewLink)
                    if !model.lunaMetrics.previewAges.isEmpty {
                        Text(model.lunaMetrics.previewAges)
                    }
                    if model.lunaMetrics.statusReplyTimeouts > 0 {
                        Text("Camera status replies missed · \(model.lunaMetrics.statusReplyTimeouts)")
                    }
                    if !preview.lastStallReason.isEmpty { Text("Last video stall · " + preview.lastStallReason) }
                    if !model.lastLinkFailure.isEmpty { Text("Last failure · " + model.lastLinkFailure) }
                }
                    Button("Connection and head tracking") {
                        fromTools { follower.stop(); travel.suspend(); model.setViewfinderOpen(false); settings = true }
                    }
                    Button("Acoustic map") {
                        fromTools {
                            follower.stop(); travel.suspend(); model.releaseStick()
                            if headOwnsGimbal { model.stopTracking() }
                            model.setViewfinderOpen(false); acousticMap = true
                        }
                    }.accessibilityIdentifier("map.open")
                }
            }.navigationTitle("Camera controls")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { toolsOpen = false } } }
        }.presentationDetents([.large]).presentationDragIndicator(.visible)
    }

    @ViewBuilder private var voiceFeedback: some View {
        if travel.listening && travel.heardCorrected && !travel.heard.isEmpty {
            HStack(spacing: 5) {
                Text(LP.text("已校对", "Refined"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.teal)
                Text(verbatim: "“" + travel.heard + "”")
                    .font(.caption)
                    .lineLimit(2)
            }
            .transition(.opacity)
            .accessibilityIdentifier("voice.transcript.refined")
        }
        if let result = travel.voiceResult, !result.isEmpty {
            Label(result, systemImage: "text.bubble")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("voice.lastResult")
        } else if travel.listening && !travel.message.isEmpty {
            HStack(alignment: .top, spacing: 5) {
                if visualAssistant.phase == .thinking { ViewfinderWaitDots() }
                Text(travel.message).font(.caption).lineLimit(3)
            }
        } else if travel.listening && !travel.heard.isEmpty && !travel.heardCorrected {
            Text(verbatim: "“" + travel.heard + "”").font(.caption).lineLimit(2)
                .accessibilityIdentifier("voice.transcript")
        }
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 4) {
            voiceFeedback
            if !travel.message.isEmpty && (!travel.listening || (travel.voiceResult != nil && travel.message != travel.voiceResult)) {
                Text(travel.message).font(.caption).lineLimit(2)
            }
            status
        }
    }

    private var videoInProgress: Bool { [.recording, .starting, .stopping].contains(model.recording) }

    private var modeSwitch: some View {
        Picker("Camera mode", selection: Binding(get: { videoInProgress ? 0 : moveMode ? 2 : photoMode ? 1 : 0 }, set: { value in
            moveMode = value == 2
            photoMode = value == 1
        })) {
            Text("Video").tag(0); Text("Photo").tag(1); Text("Move").tag(2)
        }.pickerStyle(.segmented).frame(maxWidth: 225)
            .disabled(videoInProgress || photoShutterPending).accessibilityIdentifier("capture.mode")
    }

    private var designButton: some View {
        Button("Design a move") { execute(.designMove("")) }
            .disabled(model.shot.running).frame(minHeight: 44)
    }

    private var canReadCardReference: Bool {
        model.canBrowseReferences && !follower.active && !follower.searching
    }

    private func showReferenceSources() {
        guard !referenceLoading, !travel.busy, scenePhase == .active else { return }
        model.releaseStick()
        referenceSourceOpen = true
    }

    private var referencePanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(referenceMedia?.kind == "video" ? "Reference video" : "Reference", systemImage: "photo.on.rectangle")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Button(action: clearReference) {
                    Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(LP.text("清除参考", "Clear reference"))
            }
            if referenceLoading { ProgressView("Opening reference…").controlSize(.small) }
            if !referenceBrief.isEmpty { Text(referenceBrief).font(.caption.weight(.medium)).lineLimit(3) }
            if !referenceHint.isEmpty { Text(referenceHint).font(.caption).lineLimit(3) }
            if let media = referenceMedia {
                HStack(spacing: 7) {
                    Button("Tone") { runReference(.tone) }
                    Button("Framing") { runReference(.composition) }
                    if media.kind == "video" { Button("Movement") { runReference(.motion) } }
                    Button("Change", action: showReferenceSources)
                }.font(.caption).buttonStyle(.bordered)
                    .disabled(referenceLoading || travel.busy)
            } else if !referenceLoading {
                Button("Choose reference", action: showReferenceSources).font(.caption)
            }
            if let guide = referenceGuide, guide.stream == preview.id, preview.live, travel.photo == nil {
                Button("Apply framing to subject") {
                    guard motionReady, preview.id == guide.stream, let id = follower.session,
                          follower.beginPlacement(session: id) else { return }
                    follower.finishPlacement(session: id, at: CGPoint(x: guide.anchor.midX, y: guide.anchor.midY))
                    referenceHint = "Framing target set."
                }.font(.caption).disabled(follower.box == nil || !follower.active || !motionReady)
            }
        }.padding(.horizontal, 10).padding(.bottom, 9)
            .frame(maxWidth: 338)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("reference.panel")
    }

    private func cancelReferenceWork() {
        referenceToken = UUID()
        referenceTask?.cancel()
        referenceTask = nil
        referenceLoading = false
    }

    private func clearReference() {
        cancelReferenceWork()
        referenceMedia = nil
        referenceGuide = nil
        referenceBrief = ""
        referenceHint = ""
        referencePrevious = nil
        referenceAwaiting = false
    }

    private func selectReference(_ media: ReferenceMedia) {
        clearReference()
        referenceMedia = media
        referenceAwaiting = true
        hidden = false
        referenceHint = travel.listening ? "Say what you want to borrow, or choose below." :
            "Choose below, or turn on the microphone and describe what to borrow."
    }

    private func loadReference(_ item: PhotosPickerItem) {
        cancelReferenceWork()
        let token = referenceToken
        referenceLoading = true
        referenceTask = Task { @MainActor in
            defer { if referenceToken == token { referenceLoading = false; referenceTask = nil } }
            do {
                let media: ReferenceMedia
                let types = item.supportedContentTypes
                let isMovie = types.first?.conforms(to: .movie) == true ||
                    (types.contains { $0.conforms(to: .movie) } && !types.contains { $0.conforms(to: .image) })
                if isMovie {
                    guard let movie = try await item.loadTransferable(type: ReferenceMovie.self) else { throw ClipMotionError.unreadable }
                    media = .video(movie)
                } else {
                    guard let data = try await item.loadTransferable(type: Data.self), data.count <= 40_000_000 else {
                        throw TravelError.photo
                    }
                    let still = try await Task.detached { try TravelImage.prepare(data, maxSize: 1280) }.value
                    media = .photo(still)
                }
                guard !Task.isCancelled, referenceToken == token else { return }
                selectReference(media)
            } catch {
                guard !Task.isCancelled, referenceToken == token else { return }
                referenceHint = "Could not open the selected reference. Try another photo or video."
            }
        }
    }

    private func interpretReference(_ words: String, _ language: ConversationLanguage) -> Bool {
        let direct = ReferenceIntent.explicit(words)
        guard let media = referenceMedia,
              referenceAwaiting || direct != nil || ReferenceIntent.mentionsSelection(words),
              !travel.editingRecipe,
              !travel.busy, !referenceLoading, !referenceSourceOpen, !referencePhotosOpen, !referenceCardOpen,
              !referenceMoveOpen, !focusOpen, !toolsOpen, !settings, !travelSettings, !workspaceOpen,
              appActive else { return false }
        if let direct { runReference(direct); return true }
        guard !LiveVisualProtocol.avoidsPreview(words) else { return false }
        let workstation = travel.localVisionTarget
        guard workstation != nil || (travel.onlineLooks && travel.creativeReady) else {
            referenceHint = "Choose Tone, Framing, or Movement. Free-form directions use the configured assistant."
            return true
        }
        cancelReferenceWork()
        let token = referenceToken
        let turn = ReferenceTurn(words: words, language: language == .mandarin ? "zh" : "en",
                                 media: media.kind, previous: referencePrevious)
        let provider = travel.creativeProvider, key = travel.creativeKey
        referenceHint = "Interpreting your direction…"
        travel.receipt()
        referenceTask = Task { @MainActor in
            defer { if referenceToken == token { referenceTask = nil } }
            do {
                let intent: ReferenceIntent
                if let workstation { intent = try await workstation.reference(turn) }
                else { intent = try await CameraAssistant.reference(turn, key: key, provider: provider) }
                guard !Task.isCancelled, referenceToken == token else { return }
                switch intent.route {
                case .clarify:
                    referencePrevious = String(((referencePrevious.map { $0 + " " } ?? "") + words).suffix(320))
                    referenceAwaiting = true
                    let prompt = media.kind == "video"
                        ? LP.feedback("你想借鉴色调、主体在画面里的位置，还是镜头怎么移动？",
                                      "Do you want the tone, the subject’s placement, or the camera movement?")
                        : LP.feedback("你想借鉴色调，还是主体在画面里的位置？",
                                      "Do you want the tone or the subject’s placement?")
                    referenceHint = intent.brief.isEmpty ? prompt : intent.brief
                    travel.cameraFeedback(referenceHint)
                case .unrelated:
                    referenceHint = "Tell me what to borrow from the reference, or close it to return to camera commands."
                default:
                    switch intent.focus {
                    case .all: referenceBrief = intent.brief
                    case .shadows: referenceBrief = "Match the reference in the shadows."
                    case .highlights: referenceBrief = "Match the reference in the highlights."
                    }
                    await executeReference(intent, media: media, token: token)
                }
            } catch {
                guard !Task.isCancelled, referenceToken == token else { return }
                referenceHint = "The assistant could not interpret that. You can choose a reference action below."
            }
        }
        return true
    }

    private func runReference(_ route: ReferenceIntent.Route) {
        guard let media = referenceMedia, !referenceLoading, !travel.busy else { return }
        cancelReferenceWork()
        let token = referenceToken
        referenceBrief = ""
        let intent = ReferenceIntent(route: route, brief: "", focus: .all)
        referenceTask = Task { @MainActor in
            defer { if referenceToken == token { referenceTask = nil } }
            await executeReference(intent, media: media, token: token)
        }
    }

    private func executeReference(_ intent: ReferenceIntent, media: ReferenceMedia, token: UUID) async {
        guard referenceToken == token, !Task.isCancelled, appActive else { return }
        referencePrevious = nil
        referenceGuide = nil
        switch intent.route {
        case .motion:
            guard case .video(let movie) = media else {
                referenceHint = "Choose a video to copy a camera move."
                return
            }
            guard travel.photo == nil, !model.shot.running else {
                referenceHint = "Return to live view and finish the current move first."
                return
            }
            referenceAwaiting = false
            referenceHint = "Review the estimated movement before playing it on Luna."
            openMoveEditor("", reference: movie)
        case .tone, .composition:
            referenceHint = intent.route == .tone ? "Reading reference tones…" : "Measuring reference framing…"
            do {
                let still = try await media.still()
                try Task.checkCancellation()
                guard referenceToken == token else { return }
                if intent.route == .tone {
                    guard !travel.busy, travel.photo != nil || visualReady else {
                        referenceHint = "Open live view or a photo to apply this tone. Your reference is still selected."
                        return
                    }
                    let band: ReferenceGrade.Band = intent.focus == .shadows ? .shadows :
                        intent.focus == .highlights ? .highlights : .all
                    referenceAwaiting = false
                    referenceHint = ""
                    travel.matchReference(still, band: band, preview: preview, stillCurrent: {
                        referenceToken == token && appActive
                    }, applied: {
                        if follower.active { follower.stop() }
                        if headOwnsGimbal { model.stopTracking() }
                        model.releaseStick()
                        switch band {
                        case .all: referenceHint = "Tone matched. Open Edit look to compare the original."
                        case .shadows: referenceHint = "Reference tone applied to shadows. Open Edit look to compare."
                        case .highlights: referenceHint = "Reference tone applied to highlights. Open Edit look to compare."
                        }
                    })
                } else {
                    let framing = try await Task.detached { try ReferenceFraming.measure(still) }.value
                    try Task.checkCancellation()
                    guard referenceToken == token else { return }
                    guard let framing else {
                        referenceHint = "I couldn’t isolate one clear subject. Choose a reference with a distinct subject."
                        return
                    }
                    guard visualReady, let stream = preview.id else {
                        referenceHint = "Return to live view to place the framing guide. Your reference is still selected."
                        return
                    }
                    referenceGuide = (stream, framing.box)
                    referenceAwaiting = false
                    referenceHint = follower.box == nil ?
                        "Use the guide to frame your subject, or double-tap it to apply the position." :
                        "The guide shows the reference placement and size. Apply it to the locked subject to match its position."
                }
            } catch {
                guard !Task.isCancelled, referenceToken == token else { return }
                referenceHint = "Could not read this reference. Try another photo or a continuous video."
            }
        case .clarify, .unrelated:
            return
        }
    }

    private func openMoveEditor(_ words: String, reference: ReferenceMovie? = nil) {
        guard !model.shot.running else {
            travel.cameraFeedback(LP.feedback("请先停下正在运行的运镜。", "Stop the current move before designing the next one."))
            return
        }
        cancelPendingControl()
        moveReference = reference
        travel.pendingMoveDirection = words
        if !follower.active { model.releaseStick() }
        referenceMoveOpen = true
    }

    @ViewBuilder private var shutter: some View {
        if moveMode && !videoInProgress { teachControl.tint(cameraAccent).buttonStyle(.borderedProminent) }
        else if !photoMode || videoInProgress { recordButton }
        else {
            VStack(spacing: 2) {
                Text("DNG + JPG · Luna SD").font(.caption.weight(.semibold))
                Button { execute(.capture) } label: {
                    ZStack { Circle().strokeBorder(.white, lineWidth: 2.5); Circle().fill(.white).padding(5) }
                        .frame(width: 60, height: 60)
                }.buttonStyle(.plain)
                    .accessibilityLabel("Take DNG and JPG on Luna")
                    .accessibilityIdentifier("travel.capture")
                    .disabled(photoShutterPending || !preview.live || travel.busy || model.recording != .idle)
            }
        }
    }

    private var linkLabel: String {
        if model.retryDelay != nil { return "Reconnecting" }
        switch model.lunaState {
        case .connecting: return "Connecting"
        case .connected: return connected ? "Connected" : "Offline"
        case .failed: return "Failed"
        case .disconnected: return "Offline"
        }
    }

    private var picture: some View {
        ZStack {
            Color.black
            PreviewSurface(renderer: preview, fill: fill, look: myLook, active: connected && preview.live && travel.photo == nil && scenePhase == .active && !settings && !workspaceOpen && !acousticMap && !cardOpen)
            if !preview.live || !connected {
                VStack(spacing: 10) {
                    Image(systemName: connected ? "video" : "wifi.slash").font(.title2).foregroundStyle(.secondary)
                    Text(connected ? "Opening viewfinder…" : model.retryDelay != nil ? "Reconnecting to Luna…" : model.lunaState == .connecting ? "Connecting to Luna…" : "Connect your camera")
                        .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                    if connected && !model.previewHint.isEmpty {
                        Text(model.previewHint).font(.footnote).multilineTextAlignment(.center)
                    } else if !connected && !model.lastLinkFailure.isEmpty {
                        Text(model.lastLinkFailure).font(.footnote).multilineTextAlignment(.center)
                    }
                    if !connected {
                        Text("Join Luna’s Wi-Fi on your iPhone, then return here.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if model.retryDelay == nil && model.lunaState != .connecting {
                            Button("Connect camera") {
                                if model.controlTarget != .lunaDirect { model.controlTarget = .lunaDirect }
                                else { model.connectSelectedTarget() }
                            }.buttonStyle(.borderedProminent)
                        }
                    } else if model.recording == .recording {
                        recordButton
                    } else if showRetry {
                        Button(LP.text("重试取景", "Retry preview")) {
                            restartPreviewWait()
                            model.retryViewfinder()
                        }.buttonStyle(.borderedProminent)
                    }
                    PhotosPicker(selection: $chosenPhoto, matching: .images) {
                        Label("Open a photo", systemImage: "photo")
                    }.frame(minHeight: 44)
                }
                .padding(14).tint(cameraAccent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityLabel(LP.text("Luna 相机实时画面", "Luna camera live view"))
    }

    @MainActor private func openRequestedCamera() {
        guard scenePhase == .active, CameraLaunch.consume() else { return }
        // Keep a transfer, an edit, or a recording already in progress intact.
        guard !workspaceOpen, !cardOpen, !toolsOpen, !focusOpen, !referenceMoveOpen, !settings, !travelSettings, !acousticMap, travel.photo == nil else { return }
        hidden = false
        if model.controlTarget != .lunaDirect { model.controlTarget = .lunaDirect }
        else if model.lunaState != .connecting && !connected && model.retryDelay == nil { model.connectSelectedTarget() }
    }

    private func openWorkspace() {
        cancelPendingControl()
        follower.stop()
        if headOwnsGimbal { model.stopTracking() }
        model.cancelShot(); model.releaseStick()
        travel.leaveViewfinderVoice()
        model.setViewfinderOpen(station.enabled)
        workspaceOpen = true
    }

    private func openTravelSettings() {
        cancelPendingControl()
        model.cancelShot()
        follower.stop()
        model.releaseStick()
        travel.leaveViewfinderVoice()
        travelSettings = true
    }

    private func startVoiceOnEntry() {
        guard visualAssistant.phase == .idle, scenePhase == .active, !settings, !acousticMap, !travelSettings, !workspaceOpen, !cardOpen else { return }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { travel.openVoiceIfPreferred() }
    }

    private func cancelVisualAnalysis(keepClarification: Bool = false) {
        directorExecution = UUID()
        visualAssistant.cancel()
        pendingCloudPreview = nil
        discloseCloudPreview = false
        if !keepClarification { pendingDirector = nil }
    }

    private func routeVoiceAnalysis(_ words: String, _ language: ConversationLanguage, _ end: TimeInterval?,
                                    _ visualHint: Bool) -> Bool {
        guard visualContextReady else {
            guard travel.localVisionTarget != nil else { return false }
            let line = preview.live
                ? language.line("Return to the viewfinder to apply this request.", "返回取景页后就能应用这条请求。")
                : language.line("No Luna frame is available on this screen.", "当前页面没有可用的 Luna 取景画面。")
            travel.cameraFeedback(line)
            return true
        }
        if let target = travel.localVisionTarget {
            ValidationTrace.shared.record(.voice_route, stage: "paired_workstation")
            travel.receipt()
            submitPairedLook(words, language: language, since: end, target: target, selection: follower.session)
            return true
        }
        let clarification = currentClarification().flatMap { $0.follow == nil ? $0 : nil }
        guard visualHint || LiveVisualProtocol.refersToPreview(words) || clarification != nil,
              let endpoint = travel.cloudPreviewRequest() else { return false }
        guard visualReady, let stream = preview.id else {
            travel.cameraFeedback(viewUnavailable(language))
            return true
        }
        let turn = CloudPreviewTurn(words: String(words.prefix(320)), language: language, endedAt: end,
                                   stream: stream, selection: follower.session,
                                   expiresAt: ProcessInfo.processInfo.systemUptime + 30)
        if cloudPreviewAllowed {
            submitCloudPreview(turn, endpoint: endpoint)
        } else {
            pendingCloudPreview = turn
            discloseCloudPreview = true
        }
        return true
    }

    private func currentClarification() -> DirectorClarification? {
        guard let pendingDirector, pendingDirector.stream == preview.id,
              pendingDirector.until > ProcessInfo.processInfo.systemUptime else { return nil }
        return pendingDirector
    }

    private func allowCloudPreview() {
        guard let turn = pendingCloudPreview else { return }
        pendingCloudPreview = nil
        guard ProcessInfo.processInfo.systemUptime < turn.expiresAt, cloudTurnIsCurrent(turn),
              let endpoint = travel.cloudPreviewRequest() else {
            travel.cameraFeedback(turn.language.line("The view changed. Say the request again.",
                                                     "画面已变化，请再说一次。"))
            return
        }
        cloudPreviewAllowed = true
        submitCloudPreview(turn, endpoint: endpoint)
    }

    private func cloudTurnIsCurrent(_ turn: CloudPreviewTurn) -> Bool {
        travel.listening && visualReady && preview.id == turn.stream && follower.session == turn.selection
    }

    private func submitCloudPreview(_ turn: CloudPreviewTurn, endpoint: URLRequest) {
        guard cloudPreviewAllowed, cloudTurnIsCurrent(turn) else { return }
        let previous = currentClarification().flatMap { $0.follow == nil ? $0.request : nil }
        let execution = UUID()
        directorExecution = execution
        travel.receipt()
        travel.message = turn.language.line("Looking at this frame…", "正在分析当前画面…")
        visualAssistant.submit(source: .cloud, language: turn.language, {
            let jpeg = try await visualFrame(stream: turn.stream, selection: turn.selection)
            try Task.checkCancellation()
            guard cloudPreviewAllowed, directorExecution == execution, cloudTurnIsCurrent(turn) else {
                throw TravelError.noFrame
            }
            return try await visualAssistant.cloud(endpoint, words: turn.words, previous: previous,
                                                   language: turn.language, jpeg: jpeg, subjectLocked: follower.box != nil,
                                                   look: myLook.values)
        }, completion: { result in
            guard directorExecution == execution, cloudTurnIsCurrent(turn) else { return }
            if case .clarify = result {
                pendingDirector = .init(stream: turn.stream, request: previous ?? turn.words,
                                        until: ProcessInfo.processInfo.systemUptime + 30, follow: nil)
            } else { pendingDirector = nil }
            finishVisualResult(result, since: turn.endedAt, stream: turn.stream, selection: turn.selection)
        })
    }

    private func visualFrame(stream: UUID, selection: UUID?) async throws -> Data {
        guard visualReady, preview.id == stream, follower.session == selection else { throw TravelError.noFrame }
        return try await preview.capture(maxDimension: 848, wholeFrame: true)
    }

    private func waitForVisualFrame(selection: UUID?, tracking: Bool) async throws -> (UUID, Data, CVPixelBuffer?) {
        let deadline = ProcessInfo.processInfo.systemUptime + 3.5
        while visualContextReady && follower.session == selection && ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            if visualReady, let id = preview.id {
                if tracking {
                    if #available(iOS 17.4, *), let frame = preview.trackingFrame(after: -.infinity),
                       let jpeg = try? await Task.detached(priority: .userInitiated, operation: {
                           try TravelImage.jpeg(pixels: frame.pixels, aspect: nil, maxDimension: 848)
                       }).value,
                       visualReady, preview.id == id, follower.session == selection {
                        return (id, jpeg, frame.pixels)
                    }
                } else if let jpeg = try? await visualFrame(stream: id, selection: selection),
                          visualReady, preview.id == id, follower.session == selection {
                    return (id, jpeg, nil)
                }
            }
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        throw TravelError.noFrame
    }

    private func finishVisualResult(_ result: LiveVisualAssistant.Result, since: Double? = nil, stream: UUID, selection: UUID?) {
        guard visualContextReady, follower.session == selection else {
            travel.message = "The view or selected subject changed. Try again with the current view."
            return
        }
        switch result {
        case .plan(let plan):
            guard visualReady, preview.id == stream else {
                travel.message = "The view changed before the edit could be shown. Try again after it reconnects."
                return
            }
            travel.prepareVisualReply(language: plan.language)
            travel.message = "Applying the preview edit…"
            myLook.voice(.adjust(plan.edits), since: since, visualSubjectOnly: true)
        case .cameraPlan:
            return
        case .advice(let line), .clarify(let line):
            travel.cameraFeedback(line)
        case .failed(let line):
            travel.cameraFeedback(line)
        }
    }

    private func submitPairedLook(_ words: String, language: ConversationLanguage, since end: Double?,
                                  target: LocalVisionClient.Target, selection: UUID?, namedFollow: NamedFollow? = nil) {
        let execution = UUID()
        directorExecution = execution
        travel.message = visualReady ? language.line("Looking at this frame…", "正在分析当前画面…") :
            language.line("Request received. Waiting for a fresh frame…", "已收到，正在等一帧新画面…")
        var analyzedStream: UUID?
        var analyzedFrame: Data?
        var analyzedPixels: CVPixelBuffer?
        var analyzedAt: TimeInterval = 0
        let pending = namedFollow == nil ? currentClarification() : nil
        let previous = pending?.request
        let follow = namedFollow ?? pending?.follow
        let epoch = inputEpoch
        let originalOwner = owner
        visualAssistant.submit(source: .workstation, language: language, {
            @MainActor
            func plan(_ id: UUID, _ jpeg: Data, _ pixels: CVPixelBuffer?) async throws -> LiveVisualAssistant.Result {
                try Task.checkCancellation()
                analyzedFrame = jpeg; analyzedStream = id; analyzedPixels = pixels
                analyzedAt = ProcessInfo.processInfo.systemUptime
                let box = follower.box.map { [Double($0.minX), Double(1 - $0.maxY), Double($0.width), Double($0.height)] }
                ValidationTrace.shared.record(.camera_plan_request, at: analyzedAt)
                return try await target.direct(.init(words: String(words.prefix(240)), language: language == .mandarin ? "zh" : "en",
                                                     image: jpeg, subjectLocked: box != nil, look: .init(myLook.values), selection: box,
                                                     previousRequest: id == pending?.stream ? previous : nil,
                                                     recentOutcome: pending == nil && follow == nil ? travel.liveOutcomeContext : nil,
                                                     allowFollow: follow == nil ? nil : true,
                                                     allowSemanticAssist: travel.onlineLooks && follow == nil ? true : nil))
            }
            let (stream, jpeg, pixels) = try await waitForVisualFrame(selection: selection, tracking: follow != nil)
            let result = try await plan(stream, jpeg, pixels)
            if follow == nil && (!visualReady || preview.id != stream) {
                let (newStream, refreshed, _) = try await waitForVisualFrame(selection: selection, tracking: false)
                if newStream != stream { return try await plan(newStream, refreshed, nil) }
            }
            return result
        }, completion: { result in
            guard directorExecution == execution else { return }
            let outcome: String
            switch result {
            case .cameraPlan: outcome = "camera_plan"
            case .plan: outcome = "look_plan"
            case .advice: outcome = "advice"
            case .clarify: outcome = "clarification"
            case .failed: outcome = "failed"
            }
            ValidationTrace.shared.record(.camera_plan_result, stage: outcome,
                values: analyzedAt > 0 ? ["durationMs": (ValidationTrace.now-analyzedAt)*1000] : nil)
            if case .failed = result, analyzedStream == nil {
                travel.prepareVisualReply(language: language)
                if !connected {
                    travel.cameraFeedback(language.line("Luna camera control is reconnecting. The request wasn't applied.",
                                                        "Luna 正在恢复相机控制，这次没有应用。"))
                } else if !preview.live {
                    travel.cameraFeedback(language.line("Luna is connected. The assistant didn't receive a fresh video frame.",
                                                        "Luna 已连接，助手暂时没拿到新画面。"))
                } else {
                    travel.cameraFeedback(language.line("The live view is on. I couldn't capture a fresh frame for this request.",
                                                        "取景已开启。这次助手没能抓取新画面。"))
                }
                return
            }
            guard let stream = analyzedStream, let frame = analyzedFrame, case .cameraPlan(let plan) = result else {
                finishVisualResult(result, since: end, stream: analyzedStream ?? UUID(), selection: selection)
                return
            }
            guard visualReady, preview.id == stream, follower.session == selection else {
                travel.prepareVisualReply(language: language)
                travel.cameraFeedback(language.line("The view changed before I could apply that request.", "画面在执行前已变化，这条请求未应用。"))
                return
            }
            travel.prepareVisualReply(language: language)
            let effectiveWords = plan.correctedTranscript ?? words
            if let corrected = plan.correctedTranscript {
                withAnimation(.easeInOut(duration: 0.18)) { travel.refineHeard(corrected) }
            }
            if plan.mode == .clarify {
                pendingDirector = .init(stream: stream, request: previous ?? effectiveWords,
                                        until: ProcessInfo.processInfo.systemUptime + 30, follow: follow)
            } else { pendingDirector = nil }
            if let follow, plan.mode == .apply {
                guard plan.value(.follow) != nil, let subject = plan.subject, let pixels = analyzedPixels else {
                    travel.cameraFeedback(language.line("The workstation did not return a tracking target. Update it or double-tap the subject.",
                                                       "工作站没有返回跟拍目标。请更新工作站，或双击主体。"))
                    return
                }
                acquireSpokenSubject(subject, pixels: pixels, follow: follow, stream: stream, language: language) {
                    directorExecution == execution && inputEpoch == epoch && owner == originalOwner &&
                        visualReady && preview.id == stream && follower.session == selection && !lens.busy
                }
            } else if plan.mode == .apply {
                applyDirectorPlan(plan, words: (previous ?? "") + " " + effectiveWords, stream: stream, frame: frame,
                                  frameTime: analyzedAt, selection: selection, language: language, since: end, execution: execution)
            } else {
                let reply = plan.mode == .clarify ? plan.reply + language.line(" You can describe it or double-tap it.", " 你可以继续描述，或双击选中。") : plan.reply
                travel.cameraFeedback(reply)
            }
        })
    }

    private func acquireSpokenSubject(_ subject: LiveVisualProtocol.CameraPlan.Target, pixels: CVPixelBuffer,
                                      follow: NamedFollow, stream: UUID, language: ConversationLanguage,
                                      stillCurrent: @escaping @MainActor () -> Bool) {
        guard #available(iOS 17.4, *), let bounds = subject.bounds, stillCurrent() else { return }
        travel.message = language.line("Locking subject…", "正在锁定目标…")
        Task { @MainActor in
            let tracker = FollowSequence()
            do {
                var targetBox = bounds
                if (try? await tracker.startLocal(pixels, box: bounds)) != nil,
                   let fresh = preview.trackingFrame(after: -.infinity),
                   ProcessInfo.processInfo.systemUptime - fresh.time < 0.50,
                   case .tracked(let refined) = try? await tracker.frame(fresh.pixels) {
                    targetBox = refined
                }
                guard stillCurrent(), let cameraTime = preview.freshCameraTime ?? preview.cameraTime ?? preview.lastValidCameraTime else {
                    throw FollowFailure.stale
                }
                guard let ticket = requestControl(.subject), commitControl(ticket) else { return }
                hidden = false
                if let style = follow.style { follower.setFraming(style, forNewSubject: true) }
                follower.exitSeconds = follow.duration
                follower.startNative(box: targetBox, time: cameraTime, stream: stream, target: subject.label, model: model)
                travel.message = ""
            } catch {
                if stillCurrent() {
                    travel.cameraFeedback(language.line("Preview is resyncing. Try again or double-tap the subject.",
                                                       "画面正在同步，请重试或双击主体。"))
                }
            }
        }
    }

    private func applyDirectorPlan(_ plan: LiveVisualProtocol.CameraPlan, words: String, stream: UUID, frame: Data,
                                   frameTime: TimeInterval, selection: UUID?, language: ConversationLanguage, since end: Double?, execution: UUID) {
        let bounds = plan.subject?.bounds
        let blur = plan.value(.blur), contrast = plan.value(.contrast)
        let subjectEV = plan.value(.subjectEV), backgroundEV = plan.value(.backgroundEV)
        let explicit = words.lowercased()
        let asksFocus = ["focus on", "autofocus", "对焦", "合焦"].contains { explicit.contains($0) }
        let asksMotion = ["reframe", "move", "pan", "tilt", "构图", "移到", "转到"].contains { explicit.contains($0) }
        let live = { directorExecution == execution && visualReady && preview.id == stream && follower.session == selection }
        let hardware = { live() && model.recording == .idle && !model.shot.running && !model.calibrationPending && !model.trackingArmed && !flipping }
        let names = plan.actions.map { action in
            switch action.tool {
            case .exposure: return language.line("camera exposure", "相机曝光")
            case .subjectEV: return language.line("subject brightness", "主体亮度")
            case .backgroundEV: return language.line("background brightness", "背景亮度")
            case .blur: return language.line("background blur", "背景虚化")
            case .contrast: return language.line("contrast", "对比度")
            case .focus: return language.line("focus", "对焦")
            case .frame: return language.line("framing", "构图")
            case .follow: return language.line("subject tracking", "主体跟拍")
            }
        }
        travel.message = language.line("Adjusting \(names.joined(separator: ", "))…", "正在调整\(names.joined(separator: "、"))…")
        Task { @MainActor in
            var receipts: [String] = []
            @MainActor
            func localizedReceipt(_ parts: [String]) -> String {
                let localized = language == .mandarin ? parts.map { LP.mandarinFeedback($0) ?? $0 } : parts
                return localized.joined(separator: " ")
            }
            @MainActor
            func finish(_ previewResult: String? = nil) {
                guard directorExecution == execution else { return }
                let actual = localizedReceipt(receipts + [previewResult].compactMap { $0 })
                travel.cameraFeedback(localizedReceipt([actual, plan.note].compactMap { $0 }),
                                      spoken: actual.isEmpty ? nil : actual)
            }
            if let ev = plan.value(.exposure) {
                if hardware() {
                    let tenths = max(1, Int((abs(ev) * 10).rounded())) * (ev < 0 ? -1 : 1)
                    let setting: CameraAdjustment = .bias(tenths, relative: true)
                    let result = await cameraFilters.changeExposure(setting, stillCurrent: hardware, using: filterRequest)
                    receipts.append(result.message)
                } else { receipts.append(language.line("Camera EV is unavailable in the current mode.", "当前模式无法调整相机曝光。")) }
            }
            guard live() else { finish(language.line("The view changed before the remaining edits ran.", "画面已切换，其余调整没有执行。")); return }
            if plan.value(.focus) != nil {
                if asksFocus, let bounds, hardware(), ProcessInfo.processInfo.systemUptime - frameTime < 2.5 {
                    let focus = follower.box ?? bounds
                    var accepted = false
                    do {
                        let modes = try await model.cardRequest(8, LunaFilterProtocol.getModeAndResolutionRequest())
                        if hardware(), let bank = LunaFilterProtocol.functionMode(from: modes),
                           let body = FocusCue.trigger(x: focus.midX, y: 1 - focus.midY, bank: bank) {
                            accepted = LunaFilterProtocol.successfulTypes(from: try await model.cardRequest(9, body)).contains(94)
                        }
                    } catch { accepted = false }
                    receipts.append(accepted ? language.line("Camera accepted the autofocus request.", "相机已接收自动对焦请求。") :
                        language.line("Camera didn't confirm autofocus.", "相机没有确认自动对焦。"))
                } else {
                    receipts.append(language.line("Autofocus needs a fresh view and an explicit focus request.", "对焦需要当前新画面和明确的对焦要求。"))
                }
            }
            guard live() else { finish(language.line("The view changed before the remaining edits ran.", "画面已切换，其余调整没有执行。")); return }
            if let anchor = plan.value(.frame) {
                if asksMotion, hardware(), let locked = follower.box, let bounds,
                   locked.intersection(bounds).width * locked.intersection(bounds).height >= bounds.width * bounds.height * 0.45,
                   !model.lunaMetrics.panLimitActive, !model.lunaMetrics.tiltLimitActive {
                    follower.setFraming(anchor < 0.42 ? .leftThird : anchor > 0.58 ? .rightThird : .centered)
                    receipts.append(language.line("Requested the new framing for the tracked subject.", "已为当前跟拍主体提交构图调整。"))
                } else { receipts.append(language.line("Framing didn't move. An explicit request and a tracked subject in a free gimbal mode are required.", "构图未移动。需要明确的构图要求、跟拍锁定，并且云台可接管。")) }
            }
            guard live() else { finish(language.line("The view changed before the remaining edits ran.", "画面已切换，其余调整没有执行。")); return }
            var edits: [LiveLookAdjustment] = []
            if blur != nil || subjectEV != nil || backgroundEV != nil, let bounds, follower.box == nil {
                myLook.guideSubject(in: stream, box: bounds, from: frame)
            }
            if let blur {
                edits.append(blur > (myLook.values.detail?.blur ?? 0) ? .shallowerFocus : .deeperFocus)
            }
            if let contrast { edits.append(contrast > 0 ? .moreContrast : .lessContrast) }
            if let subjectEV { edits.append(subjectEV > 0 ? .brighterSubject : .darkerSubject) }
            if let backgroundEV { edits.append(backgroundEV > 0 ? .lighterBackground : .darkerBackground) }
            guard !edits.isEmpty else { finish(); return }
            travel.message = localizedReceipt(receipts + [language.line("Waiting for the updated preview…", "正在等预览显示调整结果…")])
            myLook.voice(.adjust(edits), since: end, visualSubjectOnly: true,
                         amounts: .init(blur: blur, contrast: contrast, subject: subjectEV, background: backgroundEV, toneShape: plan.toneShape)) { finish($0) }
        }
    }

    private func resumeFinder() {
        startVoiceOnEntry()
        model.setViewfinderOpen(true)
        travel.location.configure(travel.shareLocation && scenePhase == .active)
    }

    @ViewBuilder private var teachControl: some View {
        if model.shot.shutter != .off {
            Button(LP.text("退出记点", "Cancel marks")) { model.cancelShot(); shutterTeaching = false }
                .accessibilityIdentifier("shot.disarm")
        } else if !model.shot.running {
            if model.shot.start != nil && model.shot.end != nil {
                Button(LP.text("再走一遍", "Replay")) { execute(.playMove(replaySeconds)) }
                    .disabled(!canPlayMove)
                    .accessibilityIdentifier("shot.replay")
            } else {
                Button(model.shot.start == nil ? LP.text("记起点", "Mark start") : LP.text("记终点", "Mark end")) {
                    execute(model.shot.start == nil ? .markStart : .markEnd)
                }.frame(minHeight: 44).disabled(!canMark)
                    .accessibilityIdentifier(model.shot.start == nil ? "shot.markStart" : "shot.markEnd")
            }
        }
    }

    private func startGuided() {
        guard connected, preview.live else { return }
        guided = true; shutterTeaching = false; hidden = false; moveMode = true
        if !travel.listening { travel.toggleVoice() }
        if !headOwnsGimbal { execute(.start) }
    }

    private func armShutter() {
        guard canMark, model.recording == .idle else { return }
        cancelPendingControl()
        guided = false; shutterTeaching = true; hidden = false; moveMode = true
        model.armShutterMarks()
    }

    private var canMark: Bool {
        model.pendingPlayback == nil && connected && preview.live && model.shot.shutter == .off && travel.photo == nil && !model.calibrationPending && !model.shot.running &&
        !model.shot.marking && model.manualCenterID == nil && !follower.active &&
        !model.lunaMetrics.panLimitActive && !model.lunaMetrics.tiltLimitActive
    }

    private var limitWarning: String? {
        let m = model.lunaMetrics
        if m.panLimitActive && m.tiltLimitActive { return "Pan and tilt limits reached · Reposition the handle" }
        if m.panLimitActive { return "Pan limit reached · Reposition the handle" }
        if m.tiltLimitActive { return "Tilt limit reached · Reposition the handle" }
        return nil
    }

    @State private var afModeStatus = ""

    private func setFocusMode(_ mode: UInt64, label: String) {
        guard !focusModeBusy, let stream = preview.id, preview.live else { return }
        focusModeBusy = true; afModeStatus = "Checking autofocus mode…"
        Task {
            defer { focusModeBusy = false }
            do {
                let modes = try await model.cardRequest(8, LunaFilterProtocol.getModeAndResolutionRequest())
                guard let bank = LunaFilterProtocol.functionMode(from: modes), preview.id == stream else { throw URLError(.unsupportedURL) }
                let get = LunaFilterProtocol.getAFMode(bank)
                let current = try await model.cardRequest(10, get)
                guard preview.id == stream, !model.shot.running, LunaFilterProtocol.afMode(current) != nil else { throw URLError(.unsupportedURL) }
                if LunaFilterProtocol.afMode(current) != mode {
                    let reply = try await model.cardRequest(9, LunaFilterProtocol.setAFMode(mode, bank: bank))
                    guard preview.id == stream, LunaFilterProtocol.successfulTypes(from: reply).contains(93) else { throw URLError(.badServerResponse) }
                    let readback = try await model.cardRequest(10, get)
                    guard preview.id == stream, LunaFilterProtocol.afMode(readback) == mode else { throw URLError(.badServerResponse) }
                }
                afModeStatus = label + " selected"
            } catch { afModeStatus = "Autofocus mode unavailable or unconfirmed for this shooting mode." }
        }
    }

    private func tapViewfinder(_ point: CGPoint, _ canvas: CGSize) {
        guard connected, preview.live, let stream = preview.id, !flipping else { return }
        let area = SubjectFraming.overlay(CGRect(x: 0, y: 0, width: 1, height: 1), sourceAspect: preview.aspect, canvas: canvas, fill: fill)
        guard area.contains(point) else { return }
        if follower.active || follower.searching {
            guard let box = follower.box else { return }
            if !SubjectFraming.overlay(box, sourceAspect: preview.aspect, canvas: canvas, fill: fill).contains(point) {
                execute(.stopSubject)
                return
            }
        }
        let x = Double((point.x - area.minX) / area.width), y = Double((point.y - area.minY) / area.height)
        let token = UUID()
        focusID = token
        focusMark = CGPoint(x: x, y: 1 - y)
        Task {
            do {
                let modes = try await model.cardRequest(8, LunaFilterProtocol.getModeAndResolutionRequest())
                guard focusID == token, preview.live, preview.id == stream, scenePhase == .active else { return }
                guard let bank = LunaFilterProtocol.functionMode(from: modes), let body = FocusCue.trigger(x: x, y: y, bank: bank) else {
                    throw URLError(.unsupportedURL)
                }
                let reply = try await model.cardRequest(9, body)
                guard LunaFilterProtocol.successfulTypes(from: reply).contains(94) else { throw URLError(.badServerResponse) }
                if focusID == token { travel.message = travel.replyLanguage.line("Luna accepted the focus point.", "Luna 已接受对焦点。") }
            } catch {
                if focusID == token { travel.message = travel.replyLanguage.line("Luna could not confirm the focus point.", "Luna 未确认对焦点。") }
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if focusID == token { focusMark = nil }
        }
    }

    private func flipViewfinder() {
        guard !flipping, connected, preview.live, scenePhase == .active, let stream = preview.id else { return }
        execute(.stopMotion)
        lens.reset()
        flipping = true
        travel.message = "Flipping camera…"
        Task {
            defer { flipping = false }
            do { try await model.flip(stream: stream); travel.message = "Camera accepted flip" }
            catch { travel.message = "Camera did not confirm the flip." }
        }
    }

    private func follow(at point: CGPoint, canvas: CGSize, time: UInt64?) {
        ValidationTrace.shared.record(.tracking_selection, stage: "double_tap")
        guard connected, preview.live, scenePhase == .active, !model.shot.running, !model.calibrationPending, model.manualCenterID == nil,
              !model.lunaMetrics.panLimitActive, !model.lunaMetrics.tiltLimitActive,
              let bounds = SubjectFraming.selection(at: point, sourceAspect: preview.aspect, canvas: canvas, fill: fill),
              let stream = preview.id, let ticket = requestControl(.subject) else { return }
        hidden = false
        focusID = UUID(); focusMark = nil; travel.message = ""
        let cameraTime = time ?? preview.freshCameraTime
        guard let cameraTime else {
            handoff.cancel(.subject)
            travel.message = LP.text("等待新的取景画面，请再双击主体。", "Waiting for a fresh preview. Double-tap the subject again.")
            return
        }
        guard commitControl(ticket) else { return }
        ValidationTrace.shared.record(.tracking_selection, stage: "camera_engine")
        follower.startNative(box: bounds, time: cameraTime, stream: stream, target: LP.text("所选主体", "selected subject"), model: model)
    }

    private func execute(_ command: TravelCommand) {
        guard UIApplication.shared.applicationState == .active else { return }
        if photoShutterPending && !command.interruptsShooting { return }
        if travel.rawEditing && !command.interruptsShooting {
            switch command {
            case .save, .live, .mute, .stopMotion: break
            default: return
            }
        }
        if !command.interruptsShooting && (referenceMoveOpen || referenceCardOpen || referencePhotosOpen ||
            cardOpen || (workspaceOpen && !station.enabled) || toolsOpen || focusOpen || settings || acousticMap || travelSettings) {
            if case .adjustCamera = command {
                travel.cameraFeedback(travel.replyLanguage.line("Return to the viewfinder to change exposure.",
                                                                "回到取景页就能调整曝光。"))
            }
            return
        }
        switch command {
        case .portrait(let goal):
            if goal == "muted", travel.photo == nil, preview.live, connected {
                myLook.voice(.muted,since:travel.voice.lastSpeechEnd); return
            }
            let editing = travel.photo != nil, session = follower.session
            guard editing || (cameraControlReady && preview.live && (owner == .manual || owner == .subject) && model.recording == .idle) else {
                travel.cameraFeedback(LP.feedback("请在相机待机时打开实时取景，或打开一张照片。","Open a photo or use live view with the camera idle."))
                return
            }
            let stream = preview.id
            travel.editPortrait(goal,preview:preview,selection:follower.box,valid:{
                UIApplication.shared.applicationState == .active &&
                (editing || (model.lunaState == .connected && preview.id == stream && follower.session == session &&
                    !model.shot.running && !model.trackingArmed && !model.calibrationPending && model.recording == .idle))
            },controls:{ frame, terms, active in
                let plan = PortraitEdit.cameraPlan(terms,frame:frame)
                var focus: Bool?, exposure: Bool?
                if plan.focus, active() {
                    do {
                        let modes = try await model.cardRequest(8,LunaFilterProtocol.getModeAndResolutionRequest())
                        guard active() else { return (nil,nil) }
                        if let bank = LunaFilterProtocol.functionMode(from:modes), let body = FocusCue.trigger(x:frame.face.midX,y:1-frame.face.midY,bank:bank) {
                            let reply = try await model.cardRequest(9,body)
                            focus = LunaFilterProtocol.successfulTypes(from:reply).contains(94)
                        } else { focus = false }
                    } catch { focus = false }
                }
                if plan.exposure, active() {
                    exposure = await cameraFilters.changeExposure(.bias(3,relative:true),stillCurrent:active,using:filterRequest).confirmed
                }
                return (focus,exposure)
            },frozen:{ if follower.active { follower.stop() }; model.releaseStick() })
        case .suggestComposition:
            guard let id = follower.session, let box = follower.box, preview.live, travel.photo == nil else {
                travel.message = LP.feedback("先双击选择主体，再问我怎么构图。", "Double-tap the subject, then ask for composition options.")
                if travel.listening { travel.speak(travel.message) }
                return
            }
            coach.suggest(subject: id, box: box, preview: preview, studio: travel,
                          stillSelected: { follower.session == id && follower.box != nil && travel.photo == nil })
        case .chooseComposition(let index):
            guard coach.subject == follower.session, follower.active, follower.box != nil,
                  coach.choices.indices.contains(index), motionReady else { return }
            let choice = coach.choices[index]
            coach.clear()
            setSubjectFraming(choice.style)
        case .designMove(let words):
            openMoveEditor(words)
        case .markStart, .markEnd:
            guard canMark else {
                travel.message = LP.feedback("请在相机实时取景中稳住镜头后记点。", "Hold the camera steady in live view to mark a position.")
                if travel.listening { travel.speak(travel.message) }
                return
            }
            cancelPendingControl()
            model.markShot(start: command == .markStart)
        case .repeatMove: execute(.playMove(replaySeconds))
        case .playMove(let seconds):
            guard let a = model.shot.start, let b = model.shot.end else {
                travel.message = LP.feedback("请在实时取景中先记起点和终点。", "Mark a start and an end in live view first.")
                if travel.listening { travel.speak(travel.message) }
                return
            }
            guard ShotMotion.acceptsReplay(from: a, to: b, seconds: seconds) else { travel.message = "Choose a longer duration or adjust the marks."; return }
            startPlayback {
                hidden = false; replaySeconds = seconds
                model.playShot(seconds: seconds)
            }
        case .cancelMove:
            model.cancelShot()
        case .originalPhoto, .capture:
            takeViewfinderPhoto()
        case .previewPhoto:
            saveViewfinderSnapshot()
        case .timedFollow(let target, let seconds): startNamedFollow(target, duration: seconds)
        case .followLimit(let seconds):
            follower.exitSeconds = seconds
        case .framing(let style):
            setSubjectFraming(style)
        case .startVideo:
            if connected && preview.live && model.recording == .idle { travel.recordingLanguage = travel.replyLanguage; model.setRecording(true) }
        case .stopVideo:
            if connected && model.recording == .recording { travel.recordingLanguage = travel.replyLanguage; model.setRecording(false) }
        case .follow(let target): startNamedFollow(target)
        case .stopSubject:
            cancelVisualAnalysis()
            handoff.cancel(.subject)
            follower.stop(LP.text("跟拍已停止。", "Subject follow stopped."))
        case .stopMotion:
            cancelVisualAnalysis()
            inputEpoch = UUID()
            cancelPendingControl()
            follower.stop()
            model.stopAllMotion()
            travel.message = LP.feedback("已请求停止运动。", "Stop requested.")
        case .start: startHead()
        case .stop:
            if handoff.pending?.target == .head { cancelPendingControl() }
            if headOwnsGimbal { model.stopTracking() }
            travel.message = LP.feedback("头追已关闭。", "Head tracking off")
            if travel.listening { travel.speak(travel.message) }
        case .confirm:
            if model.recenterReadyForConfirmation { model.confirmRecenter() }
            else if model.calibrationPending {
                travel.cameraFeedback(travel.replyLanguage.line("Wait for the centering prompt.", "请等云台回中后的语音提示。"))
            } else {
                travel.cameraFeedback(travel.replyLanguage.line("Start head tracking before confirming center.", "请先开启头追，再确认回中。"))
            }
        case .save:
            if travel.photo == nil { takeViewfinderPhoto() } else { travel.save() }
        case .live: travel.backToLive(); hidden = false
        case .mute: travel.muteVoice()
        case .recipe(let intent):
            if case .describe = intent, travel.photo == nil, preview.live { travel.editLive(preview, intent: intent) }
            else { travel.handleRecipe(intent) }
        case .adjustCamera(let setting):
            if travel.photo != nil { travel.adjustPhotoLight(setting) }
            else { adjustExposure(setting) }
        case .exposureAndLook(let setting, let edits):
            if travel.photo != nil {
                travel.cameraFeedback(LP.feedback("请回到实时取景，再同时调整相机曝光和预览效果。", "Return to live view to adjust camera exposure and preview effects together."))
            } else {
                adjustExposure(setting, thenLook: edits)
            }
        case .exposureFilter(let amount, let filter):
            adjustExposure(.bias(amount, relative: true), then: filter)
        case .look(let look): travel.apply(look)
        case .cameraFilter(let filter): applyCameraFilter(filter)
        case .cameraFilterStrength(let strength): applyCameraFilterStrength(strength)
        case .ask(.photo, _) where follower.box != nil && travel.photo == nil: execute(.suggestComposition)
        case .ask(let kind, let words):
            if owner != .manual || follower.searching { travel.ask(kind, words: words, live: preview); return }
            cancelPendingControl()
            model.releaseStick(); hidden = false
            if travel.photo != nil { travel.ask(kind, words: words) }
            else { travel.capture(preview, question: kind, words: words) }
        }
    }

    private func saveViewfinderSnapshot() {
        guard !photoShutterPending, !travel.busy, travel.photo == nil else { return }
        guard visualReady else { travel.cameraFeedback(viewUnavailable(travel.replyLanguage)); return }
        if myLook.enabled && myLook.supportedSnapshot { saveMyLookPair() }
        else { travel.savePreviewFrame(preview) }
    }

    private func takeViewfinderPhoto() {
        guard !photoShutterPending, !travel.busy, travel.photo == nil else { return }
        guard visualReady, let stream = preview.id else {
            travel.cameraFeedback(viewUnavailable(travel.replyLanguage))
            return
        }
        guard model.shot.shutter == .off else {
            travel.cameraFeedback(travel.replyLanguage.line("Finish the current camera move before taking a photo.", "请先结束当前相机运镜，再拍照。"))
            return
        }
        let source = RawPhotoCardHandoff.Source(stream: stream, host: model.lunaHost)
        photoShutterPending = true
        travel.message = LP.feedback("正在确认相机 RAW 格式…", "Preparing RAW capture…")
        Task { @MainActor in
            defer { photoShutterPending = false }
            guard visualReady, source.matches(model), travel.photo == nil else { return }
            let allowRawDraft = myLook.allowsAutomaticRawDraft
            let shotDate = Date()
            let (scope, values, gradedSubject, gradedPixels) = myLook.shutterGrade(stream: stream)
            let subject = gradedSubject ?? follower.box
            var pixels = gradedPixels
            if pixels == nil, subject != nil, gradedSubject == nil, #available(iOS 17.4, *) {
                pixels = preview.trackingFrame(after: ProcessInfo.processInfo.systemUptime - 0.5)?.pixels
            }
            let result = await model.takePhoto(stream: stream, directoryRequest: CameraCardWire.listRequestBody())
            switch result {
            case .originalAcknowledged(let directory):
                myLook.finishShot()
                travel.cameraFeedback(LP.feedback("Luna 已确认快门。", "Luna confirmed the shutter."))
                guard #available(iOS 17.0, *) else { return }
                guard appActive, source.matches(model), travel.photo == nil else { return }
                guard let directory, let before = try? CameraCardWire.parseList(directory, includingRAW: true) else {
                    travel.message = LP.feedback("Luna 已确认快门。请在 SD 卡查看原片，尚未匹配 DNG。", "Luna confirmed the shutter. Check the SD card for the original. No DNG was matched.")
                    return
                }
                travel.message = LP.feedback("正在查找刚拍的 DNG…", "Finding the DNG for this shot…")
                guard let pair = try? await RawPhotoCardHandoff.resolve(model, before: before, source: source) else {
                    if appActive, source.matches(model), travel.photo == nil {
                        travel.message = LP.feedback("Luna 已确认快门。尚未在 SD 卡匹配到这张照片的 DNG。",
                                                     "Luna confirmed the shutter. This shot's DNG could not be matched on the SD card.")
                    }
                    return
                }
                guard appActive, source.matches(model), travel.photo == nil, !travel.busy, !cardOpen,
                      model.recording == .idle else { return }
                let showEditor = !toolsOpen && !workspaceOpen
                if showEditor { execute(.stopMotion); hidden = false }
                await travel.reviewRawCapture(pair, model: model, source: source, library: library, scope: scope,
                                              values: values, subject: subject, pixels: pixels, showEditor: showEditor,
                                              allowRawDraft: allowRawDraft, captureDate: shotDate)
            case .originalUnconfirmed:
                travel.cameraFeedback(LP.feedback("原片未获确认，请先检查相机 SD 卡再重拍。",
                                                 "Original photo unconfirmed. Check the Luna SD card before retaking."))
            case .unknownPhotoMode:
                travel.cameraFeedback(travel.replyLanguage.line("Luna did not confirm its shooting mode. No shutter was sent.", "Luna 未确认拍摄模式，本次没有触发快门。"))
            case .rawFormatUnconfirmed:
                travel.cameraFeedback(travel.replyLanguage.line("No photo taken. Select JPG + RAW on Luna and try again.", "本次未拍摄。请在 Luna 上选择 JPG + RAW 后重试。"))
            case .requiresPhotoMode:
                travel.cameraFeedback(LP.feedback("请在 Luna 上切到普通拍照模式再拍摄。",
                                                 "Choose standard Photo mode on Luna to take a RAW photo."))
            case .unavailable:
                travel.cameraFeedback(LP.feedback("未拍摄，请等相机就绪后再试。",
                                                 "Photo wasn't taken. Wait for the camera to be ready and try again."))
            }
        }
    }

    private func saveMyLookPair() {
        guard !travel.busy, myLook.supportedSnapshot, let shot = myLook.presented else {
            travel.cameraFeedback(LP.feedback("请等实时滤镜画面就绪后再拍。", "Wait for a fresh My Look frame before saving."))
            return
        }
        travel.saveLookPair(pixels:shot.pixels, scope:shot.scope, values:shot.values, subject:shot.subject, singlePerson:shot.singlePerson) { training in
            if let training { myLook.recordPair(training, pixels: shot.pixels) }
            if myLook.scope == shot.scope { myLook.finishShot() }
        }
    }

    private func startNamedFollow(_ words: String, duration: Double? = nil, since end: Double? = nil) {
        var target = words
        let style = FollowStyle.allCases.first { target.hasSuffix($0.rawValue) }
        if let style { target.removeLast(style.rawValue.count) }
        guard !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard #available(iOS 17.4, *) else { travel.message = FollowFailure.unavailable.localizedDescription; return }
        if let workstation = travel.localVisionTarget, SpokenSubjectQuery(target) == nil {
            submitPairedLook("Follow " + target, language: travel.replyLanguage,
                             since: end ?? travel.voice.lastSpeechEnd, target: workstation,
                             selection: follower.session, namedFollow: .init(style: style, duration: duration))
            return
        }
        guard let ticket = requestControl(.subject) else { return }
        hidden = false
        let language = travel.replyLanguage, subject = target
        travel.receipt()
        follower.start(target: subject, model: model, prepare: {
            try await NativeSubjectLocator.shared.prepare(subject)
        }, locate: { jpeg in
            do { return try await NativeSubjectLocator.shared.locate(jpeg, words: subject) }
            catch let issue as SpokenSubjectQuery.Issue {
                let message: String
                switch issue {
                case .ambiguous: message = language.line("Several subjects match. Say left or right, or double-tap one.", "有多个符合描述的主体，可以说左边、右边，或双击选择。")
                case .missing: message = language.line("I couldn't match that subject in this frame. You can double-tap it.", "当前画面里没找到符合描述的主体，可以双击选择。")
                case .model: message = language.line("The on-device model is unavailable. Double-tap the subject.", "手机上的选主体模型暂不可用，可以双击选择。")
                }
                throw NSError(domain: "Luna.SubjectSelection", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }, searchEnded: { if handoff.pending == ticket { handoff.cancel(.subject) } }) {
            guard commitControl(ticket) else { return false }
            if let style { follower.setFraming(style, forNewSubject: true) }
            follower.exitSeconds = duration
            return true
        }
    }

    @MainActor private var filterRequest: LunaInCameraFilters.Request {
        { code, body in try await model.cardRequest(code, body) }
    }

    @ViewBuilder private var cameraFilterControls: some View {
        Menu(LP.text("相机机内滤镜", "Luna in-camera filter")) {
            if cameraFilters.supportsFilter {
                ForEach(InCameraFilter.allCases) { filter in
                    Button {
                        applyCameraFilter(filter)
                    } label: {
                        if cameraFilters.currentFilter == filter {
                            Label(filter.label, systemImage: "checkmark")
                        } else { Text(filter.label) }
                    }.disabled(!canChangeCameraFilter)
                }
                if cameraFilters.showsStrength {
                    Divider()
                    ForEach(InCameraFilterStrength.allCases) { strength in
                        Button {
                            applyCameraFilterStrength(strength)
                        } label: {
                            if cameraFilters.cameraState?.strength == strength {
                                Label(LP.text("强度：\(strength.label)", "Filter strength: \(strength.label)"), systemImage: "checkmark")
                            } else { Text(LP.text("强度：\(strength.label)", "Filter strength: \(strength.label)")) }
                        }.disabled(!canChangeCameraFilter)
                    }
                }
                Text(cameraFilters.message).font(.caption)
            } else {
                Text(cameraFilters.message).font(.caption)
            }
        }
    }

    private var canChangeCameraFilter: Bool {
        connected && preview.live && model.recording == .idle && !model.shot.running && !model.shot.marking && !cameraFilters.isBusy
    }

    private func adjustExposure(_ setting: CameraAdjustment, then filter: InCameraFilter? = nil, thenLook edits: [LiveLookAdjustment]? = nil) {
        let language = travel.replyLanguage
        guard connected else {
            travel.cameraFeedback(language.line("Luna camera control is disconnected. Exposure wasn't changed.",
                                                "Luna 相机控制已断开，曝光未更改。"))
            return
        }
        guard model.recording == .idle else {
            travel.cameraFeedback(language.line("Change exposure once the camera is idle.",
                                                "请等相机待机后再调整曝光。"))
            return
        }
        guard preview.live, let stream = preview.id else {
            travel.cameraFeedback(language.line("The camera is connected. Wait for a fresh preview frame to change exposure.",
                                                "相机已连接，请等取景恢复后再调整曝光。"))
            return
        }
        travel.message = language.line("Reading camera exposure…", "正在读取相机曝光…")
        let end = travel.voice.lastSpeechEnd
        let selection = follower.session
        let turn = travel.currentVoiceTurn
        Task { @MainActor in
            let result = await cameraFilters.changeExposure(setting, stillCurrent: {
                travel.currentVoiceTurn == turn && preview.id == stream && preview.live && model.lunaState == .connected && model.recording == .idle && travel.photo == nil && UIApplication.shared.applicationState == .active
            }, using: filterRequest)
            guard travel.currentVoiceTurn == turn, preview.id == stream, travel.photo == nil else { return }
            travel.cameraFeedback(result.message, speakAloud: !result.confirmed || (filter == nil && edits == nil))
            if result.confirmed, let filter { applyCameraFilter(filter, preceding: result.message) }
            if result.confirmed, let edits {
                guard follower.session == selection else {
                    travel.cameraFeedback(result.message + " " + LP.feedback("主体已更换，请对当前画面再说一次预览调整。", "The subject changed. Ask for the preview edits again."))
                    return
                }
                myLook.voice(.adjust(edits), since: end, visualSubjectOnly: true)
            }
        }
    }

    private func applyCameraFilter(_ filter: InCameraFilter, preceding: String? = nil) {
        Task {
            let applied = await cameraFilters.apply(filter, connected: connected, live: preview.live,
                idle: model.recording == .idle, using: filterRequest)
            let line = applied ? LP.feedback("相机已确认滤镜 " + filter.label + "。", cameraFilters.message)
                : LP.feedback("相机未确认滤镜更改，请检查当前拍摄模式。", cameraFilters.message)
            travel.cameraFeedback([preceding, line].compactMap { $0 }.joined(separator: " "))
        }
    }

    private func applyCameraFilterStrength(_ strength: InCameraFilterStrength) {
        Task {
            let applied = await cameraFilters.apply(strength, connected: connected, live: preview.live,
                idle: model.recording == .idle, using: filterRequest)
            let line = applied ? LP.feedback("相机已确认滤镜强度。", cameraFilters.message)
                : LP.feedback("相机未确认滤镜强度，请查看相机模式。", cameraFilters.message)
            travel.cameraFeedback(line)
        }
    }

    @MainActor private func handleStation(_ request: StationRequest) async -> StationResponse {
        guard station.enabled else { return .init(status: 503) }
        let path = request.path.components(separatedBy: "?")[0]
        let available = !toolsOpen && !focusOpen && !referenceMoveOpen && !cardOpen && !settings && !travelSettings && !acousticMap && !targetEntry && travel.photo == nil
        let mark = available && canMark
        let play = available && canPlayMove && model.shot.start != nil && model.shot.end != nil
        let startRecording = available && canRecord && model.recording == .idle
        let stopRecording = available && canRecord && model.recording == .recording
        if request.method == "POST" && path == "/api/setup/deepseek" {
            struct Provision: Decodable { let key: String }
            guard let input = try? JSONDecoder().decode(Provision.self, from: request.body), !input.key.isEmpty else { return .init(status: 400) }
            guard travel.storeDeepSeekKey(input.key) else { return .init(status: 400) }
            travel.creativeProvider = .deepseek
            return .init(status: 204)
        }
        if request.method == "GET" && path == "/api/state" {
            func point(_ angle: GimbalAngle?) -> Any {
                if let angle { return ["pitch": angle.pitch, "yaw": angle.yaw] }
                return NSNull()
            }
            let revision = library.revision.uuidString
            var state: [String: Any] = [
                "live": connected && preview.live && !cardOpen, "recording": String(describing: model.recording),
                "start": point(model.shot.start), "end": point(model.shot.end), "running": model.shot.running,
                "canMark": mark, "canPlay": play, "canStop": model.shot.running, "canStartRecording": startRecording,
                "canStopRecording": stopRecording, "shutterArmed": model.shot.shutter != .off,
                "message": model.shot.message, "libraryRevision": revision, "transferring": station.transferring
            ]
            if request.path != "/api/state?library=" + revision {
                let dates = ISO8601DateFormatter()
                state["items"] = library.items.map { item -> [String: Any] in
                    ["id": item.id.uuidString, "date": dates.string(from: item.date), "favorite": item.favorite,
                     "kind": item.kind.rawValue, "extension": item.fileExtension, "tags": item.tags]
                }
                state["albums"] = library.albums.map { album -> [String: Any] in
                    ["id": album.id.uuidString, "name": album.name, "itemIDs": library.items.filter { album.matches(item: $0) }.map { $0.id.uuidString }]
                }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: state) else { return .init(status: 503) }
            return .init(status: 200, type: "application/json", data: data)
        }
        if request.method == "GET" && path == "/api/frame" {
            // Leave camera transport and decoding budget to capture/control during a card transfer.
            guard !cardOpen, let bytes = await station.previews.frame(preview) else { return .init(status: 503) }
            return .init(status: 200, type: "image/jpeg", data: bytes)
        }
        let parts = path.split(separator: "/")
        if request.method == "GET", parts.count == 3, parts[0] == "api", let id = UUID(uuidString: String(parts[2])),
           let item = library.items.first(where: { $0.id == id }) {
            let file = library.url(id)
            switch parts[1] {
            case "download": return station.ticket(for: file)
            case "photos": return .init(status: 200, type: "application/octet-stream", file: file)
            case "thumbs":
                guard let bytes = await station.previews.thumbnail(url: file, isVideo: item.kind.rawValue == "video") else { return .init(status: 503) }
                return .init(status: 200, type: "image/jpeg", data: bytes)
            default: return .init(status: 404)
            }
        }
        struct Action: Decodable { let action: String; let seconds: Double? }
        if request.method == "POST" && path == "/api/action",
           let input = try? JSONDecoder().decode(Action.self, from: request.body) {
            let action = input.action
            let duration = input.seconds ?? 5
            guard (1...60).contains(duration) else { return .init(status: 400) }
            switch action {
            case "markStart" where mark: execute(.markStart)
            case "markEnd" where mark: execute(.markEnd)
            case "play" where play: execute(.playMove(duration))
            case "stop" where model.shot.running: model.cancelShot()
            case "startRecording" where startRecording: model.setRecording(true)
            case "stopRecording" where stopRecording: model.setRecording(false)
            default: return .init(status: 409)
            }
            return .init(status: 202)
        }
        return .init(status: 404)
    }

    private func setSubjectFraming(_ style: FollowStyle) {
        if style == .relaxed {
            travel.cameraFeedback(travel.replyLanguage.line("Native edge-only framing is unavailable. Moving thirds holds the last side when you stop.",
                                                          "原生跟拍暂时不能只在边缘纠偏。可以选移动三分构图，停下后保留刚才的位置。"))
            return
        }
        ValidationTrace.shared.record(.framing_requested, stage: "preset_selected")
        follower.setFraming(style)
        if !follower.active && !follower.searching {
            travel.message = LP.text("下次跟拍：\(follower.style.label)", "Next follow: \(follower.style.label)")
        }
    }

    private var followSettings: some View {
        Button { framingChoicesOpen = true } label: {
            Label(follower.style.label, systemImage: "viewfinder")
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(LP.text("跟拍构图", "Framing"))
        .accessibilityValue(follower.style.label)
        .accessibilityIdentifier("follow.framing")
        .fixedSize(horizontal: true, vertical: false)
    }

    private var status: some View {
        HStack(spacing: 8) {
            if model.shot.running || model.pendingPlayback != nil {
                Button(LP.text("停止运镜", "Stop move")) { model.cancelShot() }
                    .foregroundStyle(.red).accessibilityIdentifier("shot.stop")
            } else if handoff.pending?.target == .head {
                ProgressView().controlSize(.small)
                Text("Waiting for AirPods head motion…")
            } else if !model.headProbeMessage.isEmpty && !headOwnsGimbal && !follower.active && !follower.searching {
                Text(model.headProbeMessage).accessibilityIdentifier("head.inputStatus")
            } else if !follower.status.isEmpty && (follower.active || follower.searching || (!headOwnsGimbal && model.trackingStopReason == nil)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(follower.box != nil && !placedSubject && !follower.searching ? framingHint : follower.status)
                        .lineLimit(2)
                    if let update = follower.framingFeedback { Text(update).lineLimit(2) }
                }
                if follower.active || follower.searching {
                    Spacer(minLength: 4)
                    if follower.canRetryFraming { Button(LP.text("重试", "Retry")) { follower.retryFraming() } }
                    if follower.active { followSettings }
                    Button(LP.text("停止", "Stop")) { execute(.stopSubject) }
                        .frame(minWidth: 44, minHeight: 44)
                        .fixedSize()
                        .accessibilityLabel(LP.text("停止跟拍", "Stop tracking subject"))
                }
            } else if model.recenterReadyForConfirmation {
                Button(LP.text("确认回中", "Confirm center")) { model.confirmRecenter() }
                Button(LP.text("取消校准", "Cancel calibration")) { model.stopTracking() }
            } else if model.calibrationPending {
                Button("Cancel calibration") { model.stopTracking() }
                Text(model.waitingForConfirmedPose ? "Waiting for fresh motion" : "Calibrating")
            } else if headOwnsGimbal {
                Button(LP.text("切回手动", "Manual control")) { model.stopTracking() }.tint(cameraAccent)
                Text(LP.text("AirPods 控制中", "AirPods control active"))
            } else if model.manualCenterID != nil {
                ProgressView().controlSize(.small)
                Text(LP.text("云台正在回中", "Centering gimbal"))
            } else if let reason = model.trackingStopReason {
                Text(reason)
            } else if let message = model.cameraMessage {
                Text(message)
            } else {
                Text(preview.live && !usedDirectTouch && model.recording == .idle ? framingHint : model.recording.label)
            }
        }
        .font(.footnote).foregroundStyle(Color(white: 0.78))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canUseFallbackStick: Bool {
        connected && preview.live && toolsOpen && !headOwnsGimbal && !model.shot.running && !follower.active &&
            model.manualCenterID == nil && travel.photo == nil && scenePhase == .active
    }
    private var recordButton: some View {
        let recording = model.recording == .recording
        return Button(action: model.recordFromViewfinder) {
            VStack(spacing: 5) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 2.5).frame(width: 58, height: 58)
                    if recording {
                        RoundedRectangle(cornerRadius: 4).fill(.red).frame(width: 24, height: 24)
                    } else {
                        Circle().fill(.red).frame(width: 46, height: 46)
                    }
                }
            }
        }.accessibilityLabel(recording ? "Stop recording" : "Record").buttonStyle(.plain).disabled(!canRecord).opacity(canRecord ? 1 : 0.45)
    }
    private var centerButton: some View {
        Button { cancelPendingControl(); inputEpoch = UUID(); model.releaseStick(); model.centerFromViewfinder() } label: {
            VStack(spacing: 4) {
                Image(systemName: "scope").font(.title2).frame(width: 48, height: 44)
                Text(LP.text("回中", "Recenter")).font(.caption)
            }
        }.buttonStyle(.plain).disabled(!canMove).opacity(canMove ? 1 : 0.45)
    }
}

private struct PreviewSurface: UIViewRepresentable {
    let renderer: LunaPreviewRenderer
    let fill: Bool
    let look: MyLookPreview
    let active: Bool
    final class Screen: UIView {
        let gradeLayer = CALayer()
        let originalLayer = CALayer()
        let splitMask = CALayer()
        var fraction: CGFloat?
        weak var look: MyLookPreview?
        var videoLayer: AVSampleBufferDisplayLayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer?.frame = bounds
            gradeLayer.frame = bounds
            originalLayer.frame = bounds
            splitMask.frame = CGRect(x: 0, y: 0, width: bounds.width * (fraction ?? 0), height: bounds.height)
            CATransaction.commit()
        }
    }
    func makeUIView(context: Context) -> Screen {
        let screen = Screen()
        screen.videoLayer = renderer.layer
        screen.layer.addSublayer(renderer.layer)
        screen.layer.addSublayer(screen.gradeLayer)
        screen.splitMask.backgroundColor = UIColor.black.cgColor
        screen.originalLayer.mask = screen.splitMask
        screen.layer.addSublayer(screen.originalLayer)
        screen.look = look
        return screen
    }
    func updateUIView(_ view: Screen, context: Context) {
        renderer.layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.gradeLayer.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        view.originalLayer.contentsGravity = view.gradeLayer.contentsGravity
        if view.fraction != look.splitPosition {
            view.fraction = look.splitPosition
            view.setNeedsLayout()
        }
        if active { look.attach(to: renderer, target: view.gradeLayer, original: view.originalLayer) }
        else if look.target === view.gradeLayer { look.detach() }
    }
    static func dismantleUIView(_ view: Screen, coordinator: ()) {
        if view.look?.target === view.gradeLayer { view.look?.detach() }
    }
}

