import AVFoundation
import Combine
import CoreImage
import CryptoKit
import Photos
import PhotosUI
import SwiftUI

enum TravelCommand: Equatable {
    case start, stop, confirm, capture, save, live, mute
    case markStart, markEnd, playMove(Double), repeatMove, cancelMove
    case suggestComposition, chooseComposition(Int)
    case designMove(String)
    case follow(String), stopSubject, stopMotion
    case framing(FollowStyle), timedFollow(String, Double), followLimit(Double?)
    case adjustCamera(CameraAdjustment), exposureFilter(Int, InCameraFilter)
    case exposureAndLook(CameraAdjustment, [LiveLookAdjustment])
    case portrait(String)
    case startVideo, stopVideo, originalPhoto, previewPhoto
    case look(TravelLook), ask(TravelQuestion, String), recipe(RecipeIntent)
    case cameraFilter(InCameraFilter), cameraFilterStrength(InCameraFilterStrength)

    var interruptsShooting: Bool {
        switch self {
        case .stopMotion, .stopSubject, .stop, .stopVideo, .cancelMove, .mute: return true
        default: return false
        }
    }

    static func parse(_ spoken: String) -> Self? {
        var t = compact(spoken)
        for prefix in ["嘿luna", "luna", "露娜", "路纳", "hey luna", "luna"] where t.hasPrefix(compact(prefix)) {
            t.removeFirst(compact(prefix).count)
            break
        }
        for prefix in ["请帮我", "帮我", "请", "please", "could you", "can you"] where t.hasPrefix(compact(prefix)) {
            t.removeFirst(compact(prefix).count)
            break
        }
        t = t.replacingOccurrences(of: "头锥", with: "头追").replacingOccurrences(of: "头追踪", with: "头部跟踪")
        let phrase = spoken.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = phrase.lowercased()
        for prefix in ["设计一个运镜","设计一段运镜","设计运镜","自定义运镜","创建运镜","帮我设计运镜","复刻运镜","design a camera move","create a camera move","plan a camera move"] where lower.hasPrefix(prefix) {
            let words = String(phrase.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return .designMove(String(words.prefix(360)))
        }
        let timedPatterns = [
            #"^(?:请)?(?:跟随|跟拍|跟踪)(.+?)(五|十|5|10)秒(?:然后|后)?(?:让.+?出画|自然出画|停下|停止跟随)?$"#,
            #"^(?:please\s+)?(?:follow|track)\s+(.+?)\s+for\s+(five|ten|5|10)\s+seconds(?:\s+then\s+(?:hold|let\s+.*?\s+leave(?:\s+the\s+frame)?))?[.?!]?$"#
        ]
        for pattern in timedPatterns {
            let phrase = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = re.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)),
                  let subject = Range(m.range(at: 1), in: phrase), let count = Range(m.range(at: 2), in: phrase) else { continue }
            return .timedFollow(String(phrase[subject]), ["五", "five", "5"].contains(phrase[count].lowercased()) ? 5 : 10)
        }
        if ["stop", "stopmotion", "stopmovement", "stopallmovement", "停", "停下", "停止运动", "别动"].contains(t) { return .stopMotion }
        switch t {
        case "optionone", "chooseone", "thefirstone", "firstone", "first", "one", "第一种", "选一", "选第一个", "第一个": return .chooseComposition(0)
        case "optiontwo", "choosetwo", "thesecondone", "secondone", "second", "two", "第二种", "选二", "选第二个", "第二个": return .chooseComposition(1)
        case "composeashot", "composeaphoto", "helpmecomposethis", "suggestcompositions", "helpmeframeashot", "iwanttotakeaphoto", "帮我构图", "推荐几个构图", "我想拍张照片", "我想拍一张照片": return .suggestComposition
        default: break
        }
        if let intent = RecipeIntent.parse(spoken) { return .recipe(intent) }
        switch t {
        case "原片机内滤镜", "关闭机内滤镜", "取消机内滤镜", "originalcamerafilter", "turnoffcamerafilter", "disablecamerafilter": return .cameraFilter(.original)
        case "leicanatural", "leicanaturalincamera", "camerafilterleicanatural", "机内徕卡自然", "机内leicanatural", "徕卡自然机内": return .cameraFilter(.leicaNatural)
        case "leicavivid", "leicavividincamera", "camerafilterleicavivid", "机内徕卡鲜艳", "机内leicavivid", "徕卡鲜艳机内": return .cameraFilter(.leicaVivid)
        case "leicachrome", "leicachromeincamera", "camerafilterleicachrome", "机内徕卡经典", "机内leicachrome", "徕卡经典机内": return .cameraFilter(.leicaChrome)
        case "posfilm", "positivefilm", "positivefilmincamera", "camerafilterposfilm", "机内正片", "机内posfilm", "机内正片滤镜": return .cameraFilter(.posFilm)
        case "negfilm", "negativefilm", "negativefilmincamera", "camerafilternegfilm", "机内负片", "机内negfilm", "机内负片滤镜": return .cameraFilter(.negFilm)
        case "ccfilm", "ccfilmincamera", "camerafilterccfilm", "机内cc胶片", "机内ccfilm": return .cameraFilter(.ccFilm)
        case "ncfilm", "ncfilmincamera", "camerafilterncfilm", "机内nc胶片", "机内ncfilm": return .cameraFilter(.ncFilm)
        case "fresh", "freshincamera", "camerafilterfresh", "机内清新", "机内fresh": return .cameraFilter(.fresh)
        case "cinematic", "cinematicincamera", "camerafiltercinematic", "机内电影感", "机内cinematic": return .cameraFilter(.cinematic)
        case "滤镜强度弱", "机内滤镜弱", "filterstrengthlow", "camerafilterstrengthlow": return .cameraFilterStrength(.low)
        case "滤镜强度中", "机内滤镜中", "filterstrengthmedium", "camerafilterstrengthmedium": return .cameraFilterStrength(.medium)
        case "滤镜强度强", "机内滤镜强", "filterstrengthhigh", "camerafilterstrengthhigh": return .cameraFilterStrength(.high)
        case "移动三分构图", "自动三分构图", "movingthirds", "adaptivethirds": return .framing(.adaptive)
        case "主体靠左", "左三分线", "subjectonleftthird", "frameleft": return .framing(.leftThird)
        case "主体靠右", "右三分线", "subjectonrightthird", "frameright": return .framing(.rightThird)
        case "五秒后出画", "5秒后出画", "holdafterfiveseconds": return .followLimit(5)
        case "持续跟拍", "keepfollowing", "continuousfollow": return .followLimit(nil)
        case "记起点", "记录起点", "记起始点", "设置起点", "markstart", "markthestart", "markstartpoint", "markthestartpoint", "setstart", "setthestart", "setstartpoint", "rememberstart", "startpoint": return .markStart
        case "记终点", "记录终点", "记结束点", "设置终点", "markend", "marktheend", "markendpoint", "marktheendpoint", "setend", "settheend", "setendpoint", "rememberend", "endpoint": return .markEnd
        case "再来一遍", "再走一遍", "再回放一次", "replayagain", "doitagain", "runitagain", "playitagain", "repeatmove", "repeatmotion": return .repeatMove
        case "取消运镜", "停止运镜", "取消路径", "cancelmove", "stopmove", "cancelmotion", "stopmotion", "cancelreplay": return .cancelMove
        case "五秒走一遍", "5秒走一遍", "五秒播放", "五秒运镜", "replayin5seconds", "playin5seconds", "replaymovein5seconds", "playmovein5seconds", "replayin5s", "playin5s": return .playMove(5)
        case "拍原片", "拍摄原片", "拍相机原片", "takeoriginalphoto", "takeanoriginalphoto", "shootoriginalphoto": return .originalPhoto
        case "保存取景帧", "保存预览帧", "保存当前取景画面", "saveapreviewframe", "savepreviewframe", "savethepreviewframe": return .previewPhoto
        case "holdthisposition", "keepithere", "holdithere", "保持当前位置", "保持在这里": return .framing(.custom)
        case "keepthesubjectintheframe", "keepthesubjectinframe", "keepitintheframe", "保持入镜", "别追太紧", "宽松跟随", "别总居中", "keepinframe", "keepmeinframe", "loosertracking", "trackloosely": return .framing(.relaxed)
        case "主体居中", "保持居中", "居中跟拍", "keepcentered", "centresubject", "centersubject", "trackcentered": return .framing(.centered)
        case "开始录像", "开始录制", "开启录像", "startrecording", "startvideo", "recordvideo": return .startVideo
        case "停止录像", "结束录像", "停止录制", "stoprecording", "stopvideo", "endrecording": return .stopVideo
        case "停止跟随", "停止跟拍", "停止跟踪", "停止追踪", "取消跟拍", "取消跟踪", "关闭跟拍", "取消跟随", "stoptracking", "stopfollowing", "stoptrackingthesubject": return .stopSubject
        case "开启头追", "打开头追", "打开头对", "开启头对", "开始头追", "开启头部跟踪", "打开头部跟踪", "startheadtracking", "enableheadtracking", "turnonheadtracking": return .start
        case "关闭头追", "停止头追", "关掉头追", "取消校准", "关闭头部跟踪", "stopheadtracking", "disableheadtracking", "turnoffheadtracking", "cancelcalibration": return .stop
        case "确认回中", "确认已回中", "确认中心", "确认居中", "confirmcenter", "confirmcentre", "confirmrecenter", "confirmcentering": return .confirm
        case "拍照", "拍一张", "拍张照片", "takeaphoto", "takephoto", "takeapicture", "capturephoto": return .capture
        case "保存照片", "保存这张照片", "savephoto", "savepicture": return .save
        case "返回取景", "继续取景", "backtolive", "returntoliveview", "showliveview": return .live
        case "关闭语音", "退出语音", "stoplistening", "turnoffvoicecontrol": return .mute
        case "换成黑白", "黑白滤镜", "blackandwhite", "blackandwhitefilter": return .look(.mono)
        case "换成暖调", "暖色滤镜", "warmfilter", "warmtone": return .look(.warm)
        case "换成胶片", "胶片滤镜", "filmlook", "filmfilter": return .look(.film)
        case "恢复原图", "restoreoriginal", "originalphoto": return .look(.original)
        default:
            if ["头追", "头部跟踪", "回中"].contains(where: { t.contains($0) }) || ["headtracking", "recenter", "calibration"].contains(where: { t.contains($0) }) { return nil }
            if let duration = replayDuration(in: spoken) { return .playMove(duration) }
            if let target = followTarget(in: spoken), !target.isEmpty { return .follow(target) }
            if ["机位", "哪里拍", "viewpoint", "cameraangle", "wheretoshoot", "whereshouldishoot"].contains(where: { t.contains($0) }) { return .ask(.viewpoint, spoken) }
            if ["构图", "色调", "滤镜", "质感", "怎么拍", "composition", "color", "filter", "look", "howtoshoot", "howtoframe", "howshouldiframe", "takebetterphoto"].contains(where: { t.contains($0) }) { return .ask(.photo, spoken) }
            if ["介绍", "景点", "是什么", "是哪里", "在哪", "为什么", "什么现象", "什么地方", "讲讲", "tellmeabout", "whatamilookingat", "whatisthis", "whatisthat", "whatsthat", "whatsthis", "whatplaceisthis", "whereisthis", "describe"].contains(where: { t.contains($0) }) { return .ask(.scene, spoken) }
            return nil
        }
    }

    private static func compact(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).joined()
    }

    private static func followTarget(in spoken: String) -> String? {
        let patterns = [
            #"(?i)^\s*(?:(?:hey\s+)?luna[,\s]+)?(?:(?:please|could you|can you|i want you to)\s+)?(?:follow|track)(?:\s+the)?\s+(.+?)\s*[.!?]*$"#,
            #"^\s*(?:(?:露娜|路纳|Luna)[，,\s]*)?(?:(?:请帮我|帮我|请|我想让你|我想让镜头|我想要|我想|让镜头|镜头)\s*)?(?:自动跟拍|跟随|跟拍|跟踪|追踪|跟住|跟着)\s*(.+?)\s*[。！？.!?]*$"#,
            #"^\s*(?:请|帮我)?跟\s*((?:(?:这|那)(?:一?[只个台])?|(?:黑|白|红|灰|蓝|棕|黄|绿)色?\s*)*(?:鼠标|猫咪?|小猫|人|手柄|充电盒|耳机盒))\s*[。！!]*$"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: spoken, range: NSRange(spoken.startIndex..., in: spoken)),
                  let range = Range(match.range(at: 1), in: spoken) else { continue }
            let target = String(spoken[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty { return String(target.prefix(100)) }
        }
        return nil
    }

    private static func replayDuration(in spoken: String) -> Double? {
        let normalized = spoken.lowercased().replacingOccurrences(of: "-", with: " ")
        let chineseIntent = ["走一遍", "播放", "回放", "运镜"].contains(where: { compact(spoken).contains(compact($0)) })
        let englishIntent = (try? NSRegularExpression(pattern: "(?i)\\b(replay|play|move|motion|pan)\\b"))?.firstMatch(
            in: normalized, range: NSRange(normalized.startIndex..., in: normalized)
        ) != nil
        guard chineseIntent || englishIntent else { return nil }
        if normalized.contains("五秒") || normalized.contains("5秒") || normalized.contains("five second") || normalized.contains("5 second") || normalized.contains("5s") { return 5 }
        let patterns = ["(?i)([0-9]+(?:\\.[0-9]+)?)\\s*(?:seconds?|secs?|s)\\s*(?:replay|move|pan)?",
                        "(?i)(?:replay|play|move|pan)(?:\\s+(?:the|move|path))?\\s*(?:in|for)?\\s*([0-9]+(?:\\.[0-9]+)?)\\s*(?:seconds?|secs?|s)"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
                  let range = Range(match.range(at: 1), in: normalized),
                  let duration = Double(normalized[range]), (0.5...30).contains(duration) else { continue }
            return duration
        }
        if ["走一遍", "播放运镜", "回放路径", "replaymove", "replaythemove", "playthemove", "replaypath"].contains(compact(spoken)) { return 5 }
        return nil
    }
}

@MainActor
final class TravelStudio: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var photo: UIImage?
    @Published private(set) var rawEditing = false
    @Published private(set) var rawNeedsSubject = false
    @Published var rawCompare = false
    private var rawPhoto: RawPhotoEdit?
    private var rawLibraryID: UUID?
    private weak var rawLibrary: PhoneLibrary?
    private var rawOriginalPreview: UIImage?
    private var rawMask: CIImage?
    private var rawValues: MyLookValues?
    private var rawHistory: [(grade: MyLookValues, brightness: SavedBrightnessDraft?)] = []
    private var rawBrightnessDraft: SavedBrightnessDraft?
    private var rawPending: (MyLookValues, String)?
    var displayedPhoto: UIImage? { rawCompare ? rawOriginalPreview ?? photo : photo }
    @Published var opensReferenceLook = false
    @Published private(set) var look = TravelLook.original
    @Published private(set) var busy = false
    @Published private(set) var listening = false
    @Published private(set) var wakeGate = LunaWakeGate()
    private var wakeTimeout: Task<Void, Never>?
    @Published private(set) var addressHeard = false
    private var addressIndicator: Task<Void, Never>?
    var voiceEngaged: Bool { listening }
    var isActivelyListening: Bool { listening && !awaitingMicrophone && !speechBusy }

    private func showAddress() {
        addressHeard = true
        addressIndicator?.cancel()
        addressIndicator = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.addressHeard = false
        }
    }
    @Published private(set) var preparingWakeResponse = false
    private var standbyHint: String { replyLanguage.line("Listening… speak a command.", "正在聆听，请直接说指令。") }
    private func isPlaybackEcho(_ words: String, audible: Bool) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - lastSpokenAt
        if LunaWakeGate.request(afterAddressIn: words) == "", audible || elapsed < 1.2 {
            let name = words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if !name.isEmpty && lastSpoken.localizedCaseInsensitiveContains(name) { return true }
        }
        return VoiceDialoguePolicy.likelyEcho(words, of: lastSpoken, secondsSincePlayback: elapsed,
            speaking: audible, confirmationCommand: voice.needsVoiceConfirmation?(words) == true)
    }
    @Published var message = ""
    @Published private(set) var replyLanguage = LP.preferMandarin ? ConversationLanguage.mandarin : .english {
        didSet { LP.setSpokenLanguage(replyLanguage) }
    }
    private(set) var answerLanguage = ConversationLanguage.english
    var recordingLanguage: ConversationLanguage?
    @Published var answer = ""
    @Published private(set) var deepSeekKey = PhoneServiceKey.official.load()
    @discardableResult
    func storeDeepSeekKey(_ value: String) -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PhoneServiceKey.official.store(clean) else { return false }
        deepSeekKey = clean
        return true
    }
    @Published var creativeProvider: CreativeProvider = .deepseek
    var creativeKey: String { creativeProvider == .deepseek ? deepSeekKey.trimmingCharacters(in: .whitespacesAndNewlines) : "" }
    var creativeReady: Bool { creativeProvider == .codex ? StationDirector.shared.available : !creativeKey.isEmpty }
    @Published var city = ""
    @Published var shareLocation = false
    @Published var readAloud = true
    @Published var useQwenSpeech = UserDefaults.standard.bool(forKey: "voice.qwen.enabled") {
        didSet {
            UserDefaults.standard.set(useQwenSpeech, forKey: "voice.qwen.enabled")
            if !useQwenSpeech { cloudSpeech?.stop(); rearm() }
        }
    }
    @Published private(set) var qwenWorkspace = UserDefaults.standard.string(forKey: "voice.qwen.workspace") ?? ""
    @Published private(set) var qwenRegion = QwenSpeechRegion(rawValue: UserDefaults.standard.string(forKey: "voice.qwen.region") ?? "") ?? .singapore
    @Published private(set) var qwenVoiceStatus = ""
    var qwenConfigured: Bool { !qwenWorkspace.isEmpty && !qwenKey.isEmpty }
    private var qwenKey = PhoneServiceKey.qwenSpeech.load()
    @Published private(set) var localVisionAddress = UserDefaults.standard.string(forKey: "assistant.localVisionAddress") ?? ""
    @Published private(set) var localVisionKey = PhoneServiceKey.localVision.load()
    var localVisionTarget: LocalVisionClient.Target? {
        if localVisionKey.hasPrefix("LP1.") { return LocalVisionClient.publicTarget(localVisionKey) }
        guard let url = LocalVisionClient.origin(localVisionAddress), !localVisionKey.isEmpty else { return nil }
        return .init(url: url, token: localVisionKey)
    }

    func storeLocalVision(address: String, token: String) -> Bool {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = LocalVisionClient.origin(address), !token.isEmpty,
              PhoneServiceKey.localVision.store(token) else { return false }
        localVisionAddress = url.absoluteString
        localVisionKey = token
        UserDefaults.standard.set(localVisionAddress, forKey: "assistant.localVisionAddress")
        useQwenSpeech = false
        return true
    }

    func removeLocalVision() -> Bool {
        guard PhoneServiceKey.localVision.store("") else { return false }
        localVisionKey = ""
        return true
    }

    func storePublicVision(_ code: String) -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("LP1."), PhoneServiceKey.localVision.store(code) else { return false }
        localVisionKey = code
        useQwenSpeech = false
        return true
    }

    func cloudPreviewRequest() -> URLRequest? {
        qwenRegion.previewRequest(workspace: qwenWorkspace, key: qwenKey)
    }

    func prepareVisualReply(language: ConversationLanguage) {
        replyLanguage = language
    }

    func configureQwenSpeech(workspace: String, key: String, region: QwenSpeechRegion) -> Bool {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let workspace = QwenSpeechRegion.workspace(workspace), !cleanKey.isEmpty,
              PhoneServiceKey.qwenSpeech.store(cleanKey) else { return false }
        cloudSpeech?.stop()
        qwenWorkspace = workspace; qwenKey = cleanKey; qwenRegion = region; qwenVoiceStatus = ""
        UserDefaults.standard.set(workspace, forKey: "voice.qwen.workspace")
        UserDefaults.standard.set(region.rawValue, forKey: "voice.qwen.region")
        useQwenSpeech = true
        return true
    }

    func removeQwenSpeechKey() -> Bool {
        guard PhoneServiceKey.qwenSpeech.store("") else { return false }
        useQwenSpeech = false
        qwenKey = ""; qwenVoiceStatus = ""
        return true
    }
    @Published private(set) var recipe = ColorRecipe()
    @Published private(set) var savedLooks: [SavedLook] = []
    @Published var onlineLooks = UserDefaults.standard.object(forKey: "allowLookDirections") as? Bool ?? true {
        didSet { UserDefaults.standard.set(onlineLooks, forKey: "allowLookDirections") }
    }
    @Published private(set) var lookHistory: [String] = []
    var editingRecipe = false
    private var awaitingLookStyle = false
    var pendingMoveDirection: String?
    private var directorUpdates: AnyCancellable?
    var focusDirection: ((String) -> Void)?
    private var gradeTask: UUID?
    private var queuedDirections: [String] = []
    private var previousLooks: [ColorRecipe] = []
    var originalPreview: UIImage? { original.flatMap { UIImage(data: $0) } }

    private func remember(_ words: String) {
        previousLooks.append(recipe)
        lookHistory.append(String(words.prefix(240)))
        if previousLooks.count > 8 { previousLooks.removeFirst(); lookHistory.removeFirst() }
    }

    func matchReference(_ reference: Data, band: ReferenceGrade.Band, preview: LunaPreviewRenderer,
                        stillCurrent: @escaping () -> Bool, applied: @escaping () -> Void) {
        let existing = original
        let stream = preview.id
        start(LP.feedback("正在匹配参考色调…", "Matching reference tones…")) { token in
            let source: Data
            if let existing { source = existing }
            else { source = try await preview.capture() }
            let (next, bytes) = try await Task.detached {
                var recipe = ColorRecipe()
                recipe.reference = try ReferenceGrade.match(photo: source, reference: reference, band: band)
                return (recipe, try TravelImage.render(source, recipe: recipe))
            }.value
            guard self.generation == token, stillCurrent() else { return }
            if existing == nil {
                guard preview.live, preview.id == stream else { throw TravelError.noFrame }
                try self.setPhoto(source, place: "")
            }
            guard let image = UIImage(data: bytes) else { throw TravelError.photo }
            self.remember("Reference tone")
            self.recipe = next; self.current = bytes; self.photo = image; self.look = .original
            self.cameraFeedback(LP.feedback("参考色调已应用到照片，可调强度或对比原画。",
                                            "Reference tone applied. Open Edit look to adjust strength or compare the original."))
            applied()
        }
    }
    private let looksKey = "customColorLooks.v1"

    let location = TravelLocation()
    let voice = AcousticMapVoice()
    private let speech = AVSpeechSynthesizer()
    private var cloudSpeech: QwenSpeechOutput?
    private var workstationSpeechTask: Task<Void, Never>?
    private var workstationPlayer: AVAudioPlayer?
    private var speechBusy: Bool { speech.isSpeaking || cloudSpeech?.isBusy == true || workstationSpeechTask != nil }
    private var cueRouteObserver: NSObjectProtocol?
    private var resumeVoiceAfterCue = false
    private var recordingCueUtterance: AVSpeechUtterance?
    private var portraitSession: PortraitSession?
    @Published var pendingPortrait: String?
    private var portraitHint: CGRect?
    private var original: Data?
    private var current: Data?
    private var captureLocation = ""
    private var operation: Task<Void, Never>?
    private var resumeListening: Task<Void, Never>?
    private var generation = UUID()
    var cameraStream: (() -> UUID?)?
    var cameraContext: (() -> String)?
    private var conversation = CameraDialogue()
    private var routing: Task<Void, Never>?
    private var activeTurn = UUID()
    private var awaitingAssistantClarification = false
    private var lastSpoken = ""
    private var lastSpokenAt = -Double.infinity
    private var lastReceiptTurn: UUID?
    private var voiceTurnStarted = -Double.infinity
    @Published private(set) var voiceResult: String?
    var currentVoiceTurn: UUID { activeTurn }
    var liveOutcomeContext: String? {
        guard ProcessInfo.processInfo.systemUptime - outcome.at < 60, let stream = cameraStream?(), stream == outcome.stream,
              cameraSubject?() == outcome.subject else { return nil }
        return outcome.line
    }
    var cameraSubject: (() -> UUID?)?
    private var outcome: (line: String?, at: Double, stream: UUID?, subject: UUID?) = (nil, -.infinity, nil, nil)
    var onCommand: ((TravelCommand) -> Void)?
    var onLiveLook: ((MyLookVoice, Double?) -> Bool)?
    var onViewfinderAssistant: ((String, ConversationLanguage, Double?, Bool) -> Bool)?
    var onVoiceTurn: ((Bool) -> Void)?
    var onReferenceDirection: ((String, ConversationLanguage) -> Bool)?

    override init() {
        super.init()
        directorUpdates = StationDirector.shared.$available.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        if let data = UserDefaults.standard.data(forKey: looksKey), let decoded = try? JSONDecoder().decode([SavedLook].self, from: data) {
            savedLooks = decoded.filter { $0.recipe.valid }
        }
        speech.delegate = self
        speech.usesApplicationAudioSession = true
        // Decode both halves of a wake exchange on the phone, including when Luna Wi-Fi
        // has no route to Windows. Remote visual reasoning is selected after transcription.
        voice.workstationSpeechTarget = nil
        voice.permitsWorkstationUpload = { [weak self] start in
            guard let self, self.listening, start != nil, UIApplication.shared.applicationState == .active else { return false }
            return true
        }
        voice.acceptsTranscript = { [weak self] _ in
            guard let self, self.listening, UIApplication.shared.applicationState == .active else { return false }
            return true
        }
        voice.vocabulary = ["开启头追", "关闭头追", "确认回中", "拍照", "介绍这个景点", "推荐机位", "怎么构图", "保存照片", "跟随", "停止跟拍", "记起点", "记终点", "五秒走一遍", "再来一遍", "取消运镜", "机内徕卡自然", "机内徕卡鲜艳", "机内徕卡经典", "机内正片", "机内负片", "机内CC胶片", "机内NC胶片", "机内清新", "机内电影感", "机内滤镜弱", "机内滤镜中", "机内滤镜强", "start head tracking", "stop head tracking", "confirm recenter", "take photo", "tell me about this place", "recommend a camera angle", "how to frame this", "save photo", "follow", "stop tracking", "mark start", "mark end", "replay in five seconds", "replay again", "do it again", "cancel move", "Leica Natural", "Leica Vivid", "Leica Chrome", "Pos Film", "Neg Film", "CC Film", "NC Film", "Fresh", "Cinematic", "filter strength low", "filter strength medium", "filter strength high"]
        voice.vocabulary?.append(contentsOf: ["Luna", "Hey Luna", "露娜", "路娜", "露纳", "路纳", "录娜", "打开头追", "跟踪白色鼠标", "Luna 跟踪白色鼠标", "Luna 打开头追", "more depth of field", "brighter subject", "more contrast",
            "less depth of field", "raise the exposure", "increase EV by one stop", "exposure compensation",
            "brighten the whole frame", "增加景深", "提亮主体", "提高对比度", "调高曝光", "调低曝光",
            "曝光补偿", "调高EV", "调低EV", "调亮整个画面", "背景压暗一点", "背景虚化", "blur the background"])
        voice.recognizesLocalLook = {
            if MyLookVoice.parse($0) != nil { return true }
            switch CameraDialogue.local($0) {
            case .adjustCamera(.bias), .exposureFilter, .exposureAndLook, .cameraFilter, .portrait: return true
            default: return false
            }
        }
        voice.onReady = { [weak self] _ in
            guard let self, self.listening else { return }
            if self.preparingWakeResponse {
                self.preparingWakeResponse = false
                self.wakeGate.microphoneReady(at: ProcessInfo.processInfo.systemUptime)
                self.message = self.replyLanguage.line("Listening…", "正在听…")
                self.scheduleWakeTimeout()
                self.playReceipt()
            } else if self.awaitingMicrophone {
                self.awaitingMicrophone = false
                self.message = self.standbyHint
            }
        }
        voice.needsVoiceConfirmation = { words in
            switch TravelCommand.parse(LunaWakeGate.request(afterAddressIn: words) ?? words) {
            case .start, .confirm, .capture, .originalPhoto, .previewPhoto, .save, .startVideo, .stopVideo, .playMove, .repeatMove: return true
            default: return false
            }
        }
        voice.onUncertainPhrase = { [weak self] draft in
            guard let self, self.listening else { return }
            self.clearWakeWindow()
            if let draft {
                self.heard = String(draft.prefix(160))
                self.heardCorrected = false
                let lang = ConversationLanguage.inferred(draft, fallback: self.voice.lastHeardLanguage)
                self.message = lang.line("Couldn't confirm “\(self.heard)”. Please speak again.", "未能确认「\(self.heard)」，请再说一次。")
            } else {
                self.message = self.replyLanguage.line("Couldn't transcribe the command. Please speak again.", "没有收到可用的指令，请再说一次。")
            }
            self.rearm()
        }
        voice.onPartialTranscript = { [weak self] words in
            guard let self, self.listening, self.repairUtterance == nil else { return }
            if !self.speechBusy { self.heard = String(words.prefix(160)); self.heardCorrected = false }
            guard self.voice.headsetConversation, self.speechBusy,
                  self.recordingCueUtterance == nil else { return }
            if LunaWakeGate.request(afterAddressIn: words) != nil &&
                !self.isPlaybackEcho(words, audible: true) {
                self.interruptAssistantSpeech()
            }
        }
        voice.onTranscript = { [weak self] transcript in
            guard let self, self.listening else { return }
            guard UIApplication.shared.applicationState == .active else { return }
            let compact: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
            let now = ProcessInfo.processInfo.systemUptime
            let replyAudible = self.speech.isSpeaking || self.cloudSpeech?.isBusy == true || self.workstationPlayer?.isPlaying == true
            if self.isPlaybackEcho(transcript, audible: replyAudible) {
                if self.wakeGate.deadline != nil { self.clearWakeWindow(); self.message = self.standbyHint }
                self.rearm()
                return
            }
            let rawCommand = (LunaWakeGate.request(afterAddressIn: transcript) ?? transcript)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawCommand.isEmpty else {
                self.rearm(); return
            }
            self.showAddress()
            self.wakeTimeout?.cancel(); self.wakeTimeout = nil
            let normalized = LunaWakeGate.normalizeCommand(rawCommand)
            self.heardCorrected = normalized != rawCommand
            let text = normalized
            var direct = CameraDialogue.local(text)
            if let pending = self.pendingPortrait {
                let word = compact(text)
                let left = ["left","theleftone","ontheleft","左边","左边那个","左边的人"].contains(word)
                let right = ["right","therightone","ontheright","右边","右边那个","右边的人"].contains(word)
                if left || right {
                    let terms = pending.split(separator:",").filter { $0 != "left" && $0 != "right" }
                    direct = .portrait((terms.map(String.init) + [left ? "left" : "right"]).joined(separator:","))
                }
            }
            if self.photo != nil {
                if case .some(.exposureFilter(_, _)) = direct { direct = .recipe(.describe(text)) }
                if case .some(.cameraFilter(_)) = direct { direct = nil }
            }
            let liveLook = MyLookVoice.parse(text)
            let localCommand = TravelCommand.parse(text)
            let parsed = direct ?? localCommand
            if !text.isEmpty {
                if let end = self.voice.lastSpeechEnd {
                    ValidationTrace.shared.record(.utterance_ended, at: end, stage: "detected_speech_end")
                }
                ValidationTrace.shared.record(.recognition_received, at: now)
                if self.speechBusy, self.voice.headsetConversation, self.recordingCueUtterance == nil { self.interruptAssistantSpeech() }
                self.cancelRouting()
                self.voiceResult = nil
                self.voiceTurnStarted = now
                self.message = ""
                self.onVoiceTurn?(parsed == nil && liveLook == nil)
                self.conversation.remember("user", text)
                self.receipt()
            }
            if !text.isEmpty {
                self.heard = text
                if parsed != nil || liveLook != nil || self.editingRecipe || self.awaitingLookStyle || self.focusDirection != nil { self.repair.reset() }
            }
            if !text.isEmpty { self.replyLanguage = .inferred(text, fallback: self.voice.lastHeardLanguage); self.speechEnd = self.voice.lastSpeechEnd; self.timedAnswer = nil }
            if let interruption = localCommand, interruption.interruptsShooting {
                if interruption == .mute { self.muteVoice() }
                else { self.onCommand?(interruption) }
            }
            else if self.rawEditing, !text.isEmpty {
                self.repair.reset()
                switch parsed {
                case .mute?: self.muteVoice()
                case .save?: self.save()
                case .live?: self.onCommand?(.live)
                default: self.reviseRawPhoto(text)
                }
            }
            else if self.photo == nil, let local = TravelCommand.parse(text), Self.isTrackingControl(local) {
                ValidationTrace.shared.record(.voice_route, stage: "local_tracking_control")
                self.onCommand?(local)
            }
            else if let focusDirection = self.focusDirection, !text.isEmpty {
                if TravelCommand.parse(text) == .mute { self.muteVoice() } else { focusDirection(text) }
            }
            else if let action = liveLook, case .globalTone = action, self.onLiveLook?(action,self.voice.lastSpeechEnd) == true {
                self.repair.reset()
            }
            else if !text.isEmpty, Self.allowsReferenceInterpretation(parsed),
                    self.onReferenceDirection?(text, self.replyLanguage) == true { self.repair.reset() }
            else if let action = liveLook, self.onLiveLook?(action,self.voice.lastSpeechEnd) == true { self.repair.reset() }
            else if self.photo == nil && LiveVisualProtocol.avoidsPreview(text) {
                self.interpretTurn(text, fallback: nil)
            }
            else if case .portrait = direct, self.photo == nil, self.localVisionTarget != nil || self.qwenConfigured {
                self.interpretTurn(text, fallback: direct)
            }
            else if let direct {
                ValidationTrace.shared.record(.voice_route, stage: "local_command")
                self.onCommand?(direct)
            }
            else if (self.editingRecipe || self.awaitingLookStyle), !text.isEmpty {
                switch TravelCommand.parse(text) {
                case .mute?: self.muteVoice()
                case .save?: self.save()
                case let cmd? where self.awaitingLookStyle: self.awaitingLookStyle = false; self.onCommand?(cmd)
                default: self.handleRecipe(RecipeIntent.parse(text) ?? .describe(text))
                }
            } else if !text.isEmpty {
                switch parsed {
                case .chooseComposition(_) where self.awaitingAssistantClarification:
                    self.interpretTurn(text, fallback: nil)
                case .ask(.photo, _), .none:
                    self.interpretTurn(text, fallback: parsed)
                case .recipe(.describe(_)) where self.photo == nil && (self.localVisionTarget != nil || self.qwenConfigured || (self.creativeReady && self.onlineLooks)):
                    self.interpretTurn(text, fallback: parsed)
                case let command?: self.onCommand?(command)
                }
            }
            self.rearm()
        }
        voice.onListeningFailure = { [weak self] error in
            guard let self else { return }
            self.stopVoice()
            self.onVoiceTurn?(false)
            self.message = error
        }
    }

    private static func isTrackingControl(_ command: TravelCommand) -> Bool {
        switch command {
        case .start, .stop, .confirm, .follow, .timedFollow, .stopSubject, .framing: return true
        default: return false
        }
    }

    private static func allowsReferenceInterpretation(_ command: TravelCommand?) -> Bool {
        switch command {
        case .stop, .stopMotion, .stopSubject, .stopVideo, .cancelMove, .mute, .capture, .originalPhoto, .previewPhoto, .save, .live,
             .confirm, .start, .startVideo, .markStart, .markEnd, .repeatMove, .playMove,
             .adjustCamera, .exposureAndLook, .exposureFilter, .cameraFilter:
            return false
        default: return true
        }
    }

    func cancelRouting(clearHistory: Bool = false) {
        activeTurn = UUID()
        routing?.cancel()
        routing = nil
        if clearHistory {
            conversation = CameraDialogue(); awaitingAssistantClarification = false
            outcome = (nil, -.infinity, nil, nil)
            voiceTurnStarted = -.infinity
            voiceResult = nil
        }
    }

    func cameraFeedback(_ line: String, speakAloud: Bool = true, spoken: String? = nil) {
        ValidationTrace.shared.record(.feedback_requested, stage: speakAloud && listening ? "spoken_and_visible" : "visible")
        awaitingAssistantClarification = false
        message = line
        conversation.remember("camera", line)
        if listening {
            let now = ProcessInfo.processInfo.systemUptime
            if now - voiceTurnStarted < 30 {
                voiceResult = line
                outcome = (String(line.prefix(190)), now, cameraStream?(), cameraSubject?())
            }
            if speakAloud { speak(spoken ?? line) }
        }
    }

    private func interpretTurn(_ text: String, fallback: TravelCommand?) {
        let textOnly = photo == nil && LiveVisualProtocol.avoidsPreview(text)
        if photo == nil, !textOnly {
            let visualHint: Bool
            switch fallback {
            case .portrait, .recipe(.describe(_)): visualHint = true
            default: visualHint = false
            }
            if onViewfinderAssistant?(text, replyLanguage, voice.lastSpeechEnd, visualHint) == true { return }
            if localVisionTarget != nil {
                cameraFeedback(replyLanguage.line("The assistant can't access the viewfinder from this screen.", "助手在当前页面无法读取取景。"))
                return
            }
        }
        guard creativeReady, onlineLooks else {
            if textOnly {
                cameraFeedback(replyLanguage.line("No preview was shared. A text assistant is unavailable.",
                                                  "没有分享画面，文字助手暂不可用。"))
                return
            }
            if let fallback { onCommand?(fallback); return }
            cameraFeedback(LP.feedback("这句话需要在线理解。请在助手设置连接服务；调亮画面或设置感光度可以离线用。", "Conversational control needs an enabled assistant service. Brightness and ISO commands also work offline."))
            return
        }
        let turn = activeTurn, language = replyLanguage, context = cameraContext?() ?? "camera unavailable"
        let photoOpen = photo != nil, stream = cameraStream?()
        let turns = conversation.history
        let provider = creativeProvider, key = creativeKey
        message = "Interpreting your request…"
        receipt()
        routing = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await CameraAssistant.interpret(text, history: turns, screen: photoOpen ? "photo editor" : "live viewfinder",
                                                             camera: context, language: language, key: key, provider: provider)
                try Task.checkCancellation()
                guard self.listening, self.activeTurn == turn else { return }
                guard (self.photo != nil) == photoOpen, self.cameraStream?() == stream else {
                    self.cameraFeedback(LP.feedback("取景已更换，请针对当前画面再告诉我你想改什么。", "The view changed before I could apply that. What would you like to change in this view?"))
                    return
                }
                switch try CameraDialogue.decode(data, words: text, photo: photoOpen) {
                case .liveLook(let edits):
                    self.repair.reset()
                    if self.onLiveLook?(.adjust(edits),self.voice.lastSpeechEnd) != true {
                        self.cameraFeedback(LP.feedback("请在实时取景时调整预览。","Open live view to adjust the preview."))
                    }
                case .command(let cmd):
                    self.repair.reset()
                    if textOnly {
                        self.cameraFeedback(language.line("No preview was shared. Ask for a specific setting or a text explanation.",
                                                          "没有分享画面。你可以直接指定相机参数，或请我用文字解释。"))
                    } else { self.onCommand?(cmd) }
                case .reply(let line, let clarification):
                    self.repair.reset()
                    self.cameraFeedback(line)
                    self.awaitingAssistantClarification = clarification
                }
            } catch {
                guard !Task.isCancelled, self.listening, self.activeTurn == turn else { return }
                if case .some(.recipe(.describe(let words))) = fallback, LookBaseline.resolve(words, base: .init()) != nil {
                    self.onCommand?(.recipe(.describe(words)))
                } else {
                    self.cameraFeedback(LP.feedback("听到了，但在线助手没有返回可用操作。仍可直接说，调亮画面，或设置 ISO 400。", "I heard you, but the assistant could not return an action. You can still say “brighter” or “set ISO to 400”."))
                }
            }
        }
    }

    func adjustPhotoLight(_ setting: CameraAdjustment) {
        guard case .bias(let tenths, let relative) = setting else {
            cameraFeedback(LP.feedback("感光度只能在拍摄前改。要我提亮这张照片吗？", "ISO is set before capture. Would you like to brighten this photo?"))
            return
        }
        var next = recipe
        next.exposure = max(-1, min(1, (relative ? recipe.exposure ?? 0 : 0) + Double(tenths) / 10))
        remember(heard)
        adjust(next, announce: true)
    }

    private var repair = SpeechRepairGate()
    private var repairUtterance: AVSpeechUtterance?
    private var awaitingMicrophone = false
    @Published private(set) var heard = ""
    @Published private(set) var heardCorrected = false

    func refineHeard(_ corrected: String?) {
        guard let cleaned = corrected?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleaned.isEmpty, cleaned.count <= 240, cleaned != heard else { return }
        heard = cleaned
        heardCorrected = true
        conversation.remember("user", cleaned)
    }
    private var triedOpeningVoice = false
    private func clearWakeWindow() {
        addressIndicator?.cancel(); addressHeard = false
        wakeTimeout?.cancel(); wakeTimeout = nil
        preparingWakeResponse = false
        wakeGate.reset()
    }

    private func scheduleWakeTimeout() {
        wakeTimeout?.cancel()
        guard let deadline = wakeGate.deadline else { return }
        wakeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime)))
            guard !Task.isCancelled, let self, self.listening, self.wakeGate.deadline == deadline else { return }
            if let start = self.voice.currentSpeechBeganAt,
               self.wakeGate.withinWindow(speechBeganAt: start, now: ProcessInfo.processInfo.systemUptime) { return }
            self.clearWakeWindow()
            self.voice.cancel()
            self.heard = ""; self.heardCorrected = false; self.message = self.standbyHint
            self.rearm()
        }
    }
    func openVoiceIfPreferred() {
        if listening {
            if voice.phase == .idle { rearm() }
            return
        }
        guard !triedOpeningVoice, (UserDefaults.standard.object(forKey: "voiceOnOpen") == nil || UserDefaults.standard.bool(forKey: "voiceOnOpen")) else { return }
        triedOpeningVoice = true
        beginVoice()
    }

    func leaveViewfinderVoice() {
        triedOpeningVoice = false
        stopVoice()
    }

    func muteVoice() {
        UserDefaults.standard.set(false, forKey: "voiceOnOpen")
        stopVoice()
    }

    func toggleVoice() {
        if listening { muteVoice() }
        else {
            UserDefaults.standard.set(true, forKey: "voiceOnOpen")
            beginVoice()
        }
    }

    private func beginVoice() {
        interruptAssistantSpeech()
        listening = true
        voice.keepSessionBetweenPhrases = true
        repair.reset()
        heard = ""
        replyLanguage = ConversationLanguage(rawValue: UserDefaults.standard.string(forKey: LP.conversationModeKey) ?? "") ?? voice.lastHeardLanguage
        awaitingMicrophone = true
        message = replyLanguage.line("Starting microphone…", "正在开启麦克风…")
        voice.start()
    }
    func stopVoice() {
        clearWakeWindow()
        cancelRouting(clearHistory: true)
        heard = ""; awaitingMicrophone = false
        listening = false; speechEnd = nil; timedAnswer = nil
        resumeListening?.cancel()
        if recordingCueUtterance == nil { interruptAssistantSpeech() }
        voice.suspend()
    }
    private func rearm() {
        resumeListening?.cancel()
        guard listening else { return }
        if voice.headsetConversation && repairUtterance == nil && recordingCueUtterance == nil {
            if voice.phase == .idle { voice.start() }
            return
        }
        resumeListening = Task { [weak self] in
            while let self, !Task.isCancelled, self.listening,
                  self.repairUtterance != nil || self.recordingCueUtterance != nil || (self.speechBusy && !self.voice.headsetConversation) {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            guard !Task.isCancelled, let self, self.listening, self.voice.phase == .idle else { return }
            self.voice.start()
        }
    }
    @Published private(set) var lastReplyLatency: Double?
    private var speechEnd: TimeInterval?
    private var timedAnswer: AVSpeechUtterance?
    private var cuePlayer: AVAudioPlayer?
    func receipt() {
        guard lastReceiptTurn != activeTurn else { return }
        lastReceiptTurn = activeTurn
        playReceipt()
    }
    private func playReceipt() {
        guard listening, readAloud, recordingCueUtterance == nil,
              hasBluetoothHeadphoneOutput(AVAudioSession.sharedInstance().currentRoute.outputs),
              let url = Bundle.main.url(forResource: "AssistantReceipt", withExtension: "wav") else { return }
        if cuePlayer == nil { cuePlayer = try? AVAudioPlayer(contentsOf: url) }
        cuePlayer?.currentTime = 0; cuePlayer?.play()
    }

    func speak(_ text: String, in language: ConversationLanguage? = nil, repairPrompt: Bool = false) {
        let lang = language ?? replyLanguage
        let line = lang == .mandarin ? (LP.mandarinFeedback(text) ?? (ConversationLanguage.inferred(text, fallback: lang) == .mandarin ? text : "请查看取景器上的状态提示。")) : text
        let spoken = VoiceDialoguePolicy.spokenLine(line)
        guard readAloud, !spoken.isEmpty else { return }
        deliverSpeech(spoken, language: lang, repairPrompt: repairPrompt)
    }

    func previewQwenSpeech(_ language: ConversationLanguage) {
        let sample = language.line("I've brightened the subject. Try framing a little wider to bring in more of the street.",
                                   "已经提亮了主体。试试把画面拉宽一点，让街景也进入画面。")
        deliverSpeech(sample, language: language, repairPrompt: false)
    }

    private func interruptAssistantSpeech() {
        cloudSpeech?.stop()
        workstationSpeechTask?.cancel(); workstationSpeechTask = nil
        workstationPlayer?.stop(); workstationPlayer = nil
        repairUtterance = nil
        timedAnswer = nil
        speech.stopSpeaking(at: .immediate)
    }

    private func deliverSpeech(_ line: String, language: ConversationLanguage, repairPrompt: Bool) {
        guard recordingCueUtterance == nil else { return }
        cuePlayer?.stop()
        if repairPrompt || !listening || !voice.headsetConversation { voice.cancel() }
        try? AVAudioSession.sharedInstance().setActive(true)
        interruptAssistantSpeech()
        lastSpoken = line; lastSpokenAt = -.infinity
        if let target = localVisionTarget {
            workstationSpeechTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let audio = try await target.speak(line, language: language)
                    try Task.checkCancellation()
                    let player = try AVAudioPlayer(data: audio)
                    self.workstationPlayer = player
                    guard player.play() else { throw URLError(.cannotDecodeContentData) }
                    self.qwenVoiceStatus = "Playing workstation voice"
                    self.lastSpokenAt = ProcessInfo.processInfo.systemUptime
                    self.recordSpeechStart()
                    try await Task.sleep(nanoseconds: UInt64(player.duration * 1_000_000_000))
                    self.qwenVoiceStatus = "Workstation voice connected"
                } catch {
                    if Task.isCancelled { return }
                    self.qwenVoiceStatus = "Workstation voice unavailable. Reply shown on screen."
                }
                if Task.isCancelled { return }
                if self.lastSpokenAt.isFinite { self.lastSpokenAt = ProcessInfo.processInfo.systemUptime }
                self.workstationPlayer = nil
                self.workstationSpeechTask = nil
                self.rearm()
            }
            rearm()
            return
        }
        let timeBudget = speechEnd.map { 4.5 - (ProcessInfo.processInfo.systemUptime - $0) } ?? 1.7
        if !repairPrompt, useQwenSpeech, localVisionTarget == nil, timeBudget >= 0.25,
           let request = qwenRegion.request(workspace: qwenWorkspace, key: qwenKey) {
            let output = cloudSpeech ?? QwenSpeechOutput()
            cloudSpeech = output
            output.speak(line, language: language, request: request,
                         waitMilliseconds: UInt64(min(1.7, timeBudget) * 1000), onStart: { [weak self] in
                guard let self else { return }
                self.qwenVoiceStatus = "Playing Qwen voice"
                self.lastSpokenAt = ProcessInfo.processInfo.systemUptime
                self.recordSpeechStart()
            }, onEnd: { [weak self] result in
                guard let self else { return }
                switch result {
                case .unavailable:
                    self.qwenVoiceStatus = "Qwen audio unavailable. Used the iPhone voice."
                    self.speakLocally(line, language: language, repairPrompt: false)
                case .interrupted: self.qwenVoiceStatus = "Qwen playback interrupted. The reply is on screen."
                case .played: self.qwenVoiceStatus = "Qwen voice connected"
                }
                self.rearm()
            })
        } else { speakLocally(line, language: language, repairPrompt: repairPrompt) }
        rearm()
    }

    private func speakLocally(_ line: String, language: ConversationLanguage, repairPrompt: Bool) {
        let utterance = TravelSpeechOutput.utterance(line, language: language)
        if repairPrompt { repairUtterance = utterance }
        timedAnswer = utterance
        speech.speak(utterance)
    }

    func announceRecording(_ cue: RecordingCue) {
        let lang = recordingLanguage ?? replyLanguage
        recordingLanguage = nil
        cuePlayer?.stop()
        let session = AVAudioSession.sharedInstance()
        guard hasBluetoothHeadphoneOutput(session.currentRoute.outputs) else { return }
        let line: String
        switch cue {
        case .started: line = LP.feedback("录像已开始。", "Recording started.")
        case .stopped: line = LP.feedback("录像已停止。", "Recording stopped.")
        case .uncertain: line = LP.feedback("相机没有确认录像状态，请查看取景画面。", "The camera could not confirm the recording state. Check the viewfinder.")
        }

        resumeVoiceAfterCue = listening
        resumeListening?.cancel()
        if listening { voice.cancel() }
        recordingCueUtterance = nil
        interruptAssistantSpeech()
        removeCueRouteObserver()
        do {
            if session.category != .playAndRecord && !BackgroundAudioKeeper.holdsAudioSession {
                try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch {
            resumeVoiceAfterCue = false
            rearm()
            return
        }
        guard hasBluetoothHeadphoneOutput(session.currentRoute.outputs) else {
            finishRecordingCue()
            return
        }

        cueRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.hasBluetoothHeadphoneOutput(session.currentRoute.outputs) else { return }
                self.recordingCueUtterance = nil
                self.speech.stopSpeaking(at: .immediate)
                self.finishRecordingCue()
            }
        }
        let utterance = TravelSpeechOutput.utterance(lang == .english ? line : LP.mandarinFeedback(line) ?? line, language: lang)
        recordingCueUtterance = utterance
        speech.speak(utterance)
    }

    private func hasBluetoothHeadphoneOutput(_ outputs: [AVAudioSessionPortDescription]) -> Bool {
        outputs.contains { [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType) }
    }

    private func removeCueRouteObserver() {
        if let cueRouteObserver { NotificationCenter.default.removeObserver(cueRouteObserver) }
        cueRouteObserver = nil
    }

    private func finishRecordingCue() {
        removeCueRouteObserver()
        if !listening && !BackgroundAudioKeeper.holdsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        guard resumeVoiceAfterCue else { return }
        resumeVoiceAfterCue = false
        rearm()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard timedAnswer === utterance else { return }
        lastSpokenAt = ProcessInfo.processInfo.systemUptime
        recordSpeechStart()
    }

    private func recordSpeechStart() {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        let headset = ports.contains(.bluetoothHFP) || ports.contains(.bluetoothA2DP) || ports.contains(.bluetoothLE)
        ValidationTrace.shared.record(.audio_playback_started, stage: headset ? "bluetooth_route" : "other_route")
        guard let start = speechEnd else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        if (0...45).contains(elapsed) { lastReplyLatency = elapsed }
        timedAnswer = nil; speechEnd = nil
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.repairUtterance === utterance {
                self.repairUtterance = nil
                self.rearm()
                return
            }
            guard let cue = self.recordingCueUtterance, cue === utterance else { return }
            self.recordingCueUtterance = nil
            self.finishRecordingCue()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.repairUtterance === utterance {
                self.repairUtterance = nil
                self.rearm()
                return
            }
            guard let cue = self.recordingCueUtterance, cue === utterance else { return }
            self.recordingCueUtterance = nil
            self.finishRecordingCue()
        }
    }

    func cancelWork() {
        gradeTask = nil; queuedDirections.removeAll()
        generation = UUID()
        operation?.cancel()
        operation = nil
        busy = false
    }
    func suspend() {
        cancelWork(); leaveViewfinderVoice(); recordingCueUtterance = nil; removeCueRouteObserver(); interruptAssistantSpeech()
        location.configure(false)
    }
    func backToLive() {
        cancelRouting(clearHistory: true)
        cancelWork()
        opensReferenceLook = false
        recordingCueUtterance = nil
        interruptAssistantSpeech()
        awaitingLookStyle = false
        portraitSession = nil; pendingPortrait = nil; portraitHint = nil
        clearRawPhoto()
        original = nil; current = nil; photo = nil; captureLocation = ""
        look = .original; answer = ""; message = ""
        rearm()
    }
    func start(_ activity: String, work: @escaping @MainActor (UUID) async throws -> Void) {
        cancelWork()
        let token = generation, language = replyLanguage
        busy = true; message = activity
        operation = Task { [weak self] in
            guard let self else { return }
            do { try await work(token) }
            catch {
                guard self.generation == token else { return }
                if let url = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost].contains(url.code) {
                    self.message = self.gradeTask == token ? "Online look unavailable. Try a local look such as silver gelatin." : "Photo guidance unavailable. Check internet access while connected to Luna."
                } else { self.message = error.localizedDescription }
                if let issue = error as? GradeIssue, case .askStyle = issue { self.awaitingLookStyle = true }
                if self.listening { self.speak(self.message, in: language) }
            }
            if self.generation == token {
                self.busy = false
                self.gradeTask = nil
                if !self.queuedDirections.isEmpty {
                    var rest = self.queuedDirections
                    let next = rest.removeFirst()
                    self.queuedDirections = []
                    self.handleRecipe(.describe(next))
                    self.queuedDirections.append(contentsOf: rest)
                }
            }
        }
    }
    private func setPhoto(_ data: Data, place: String) throws {
        cancelRouting(clearHistory: true)
        opensReferenceLook = false
        guard let image = UIImage(data: data) else { throw TravelError.photo }
        clearRawPhoto()
        recipe = ColorRecipe(); previousLooks = []; lookHistory = []
        portraitSession = nil; pendingPortrait = nil; portraitHint = nil
        original = data; current = data; photo = image
        captureLocation = place; look = .original; answer = ""; message = LP.feedback("照片已就绪", "Photo ready")
    }
    var workspaceJPEG: Data? { current }

    private func clearRawPhoto() {
        rawEditing = false; rawCompare = false; rawNeedsSubject = false
        rawPhoto = nil; rawOriginalPreview = nil; rawMask = nil; rawValues = nil
        rawLibraryID = nil
        rawLibrary = nil
        rawPending = nil; rawHistory = []; rawBrightnessDraft = nil
    }

    func reviewRawCapture(_ pair: RawPhotoCardHandoff.Pair, model: TrackingViewModel, source: RawPhotoCardHandoff.Source, library: PhoneLibrary,
                          scope: LookScope, values: MyLookValues, subject: CGRect?, pixels: CVPixelBuffer?,
                          showEditor: Bool, allowRawDraft: Bool, captureDate: Date) async {
        start(LP.feedback("Luna 已确认快门，正在打开 DNG…", "Luna confirmed the shutter. Opening its DNG…")) { token in
            var originalsInLibrary = false
            do {
                let files = try await RawPhotoCardHandoff.download(pair, model: model, source: source)
                defer {
                    try? FileManager.default.removeItem(at: files.jpeg)
                    try? FileManager.default.removeItem(at: files.raw)
                }
                guard self.generation == token, source.matches(model) else { return }
                let original = try await library.registerCapture(raw: files.raw, companion: files.jpeg, captureDate: captureDate)
                originalsInLibrary = true
                guard self.generation == token, source.matches(model) else { return }
                guard let stored = library.rawFiles(original.id) else { throw PhoneLibraryError.missingFile }
                let result = try await Task.detached(priority: .userInitiated) {
                    let reference = pixels.flatMap { try? TravelImage.jpeg(pixels: $0, aspect: nil, maxDimension: 720) }
                    return try RawPhotoEdit.open(file: stored.raw, companion: stored.jpeg, preview: reference,
                                                 subject: subject, scope: scope, ownsFile: false,
                                                 savedContext: original.rawCapture?.context)
                }.value
                guard self.generation == token, source.matches(model) else { return }
                let shot = try library.classifyCapture(original.id, context: result.0.classification,
                                                       allowDraft: allowRawDraft && values.strength == 0)
                guard self.generation == token, source.matches(model) else { return }
                if showEditor {
                    let draft = shot.rawCapture?.brightnessDraft
                    let grade = shot.rawCapture?.savedGrade ?? draft?.grade(for: result.0.scope) ?? values
                    let image = try await Task.detached(priority: .userInitiated) { try result.0.render(grade, mask: result.1) }.value
                    guard self.generation == token, source.matches(model) else { return }
                    self.showRaw(result.0, mask: result.1, image: image, grade: grade, id: shot.id, library: library, draft: draft)
                } else {
                    self.cameraFeedback(LP.feedback("Luna 原片已加入图库。", "Luna original added to Library."))
                }
            } catch {
                guard self.generation == token else { return }
                if originalsInLibrary {
                    self.cameraFeedback(LP.feedback("DNG 和机内 JPG 已保存在图库。暂时无法生成这张照片的编辑预览。",
                                                    "DNG and camera JPG saved in Library. The edit preview could not be prepared."))
                } else {
                    self.cameraFeedback(LP.feedback("未能导入这组 DNG 和 JPG。请在 Luna SD 卡查看原片。",
                                                    "Could not import the DNG and JPG. Check the originals on Luna's SD card."))
                }
            }
        }
        await operation?.value
    }

    func reviewLibraryRaw(_ item: StationPhoto, library: PhoneLibrary) {
        guard let files = library.rawFiles(item.id), let capture = item.rawCapture else { return }
        start(LP.feedback("正在打开图库原片…", "Opening the Library original…")) { token in
            let scope = capture.context?.scope ?? .initial
            let grade = capture.savedGrade ?? capture.brightnessDraft?.grade(for: scope) ?? .baseline(scope)
            let result = try await Task.detached(priority: .userInitiated) {
                let (photo, mask) = try RawPhotoEdit.open(file: files.raw, companion: files.jpeg,
                    preview: nil, subject: nil, scope: scope, ownsFile: false, savedContext: capture.context)
                return (photo, mask, try photo.render(grade, mask: mask))
            }.value
            guard self.generation == token else { return }
            self.showRaw(result.0, mask: result.1, image: result.2, grade: grade, id: item.id, library: library, draft: capture.brightnessDraft)
        }
    }

    private func showRaw(_ asset: RawPhotoEdit, mask: CIImage?, image: CGImage, grade: MyLookValues,
                         id: UUID, library: PhoneLibrary, draft: SavedBrightnessDraft?) {
        clearRawPhoto()
        cancelRouting(clearHistory: true)
        original = nil; current = nil
        portraitSession = nil; pendingPortrait = nil; portraitHint = nil
        answer = ""; opensReferenceLook = false
        rawPhoto = asset; rawLibraryID = id; rawLibrary = library; rawMask = mask; rawValues = grade
        rawBrightnessDraft = draft
        rawOriginalPreview = UIImage(cgImage: asset.originalPreview)
        photo = UIImage(cgImage: image)
        rawNeedsSubject = grade.requiresMask && mask == nil && canSelectRawSubject
        rawEditing = true
        cameraFeedback(rawNeedsSubject
            ? LP.feedback("原片已进图库。点主体继续局部调整。", "RAW is in Library. Tap the subject to continue local edits.")
            : LP.feedback("原片已进图库。可以继续调整或保存成片。", "RAW is in Library. Keep editing or save the result."),
            speakAloud: false)
    }

    private var canSelectRawSubject: Bool {
        if #available(iOS 17.0, *) { return true }
        return false
    }

    var canUndoRawPhoto: Bool { !rawHistory.isEmpty }

    func changeRawContrast(_ delta: Double) {
        guard var values = rawValues, !busy, rawPending == nil else { return }
        if values.strength == 0 {
            values = MyLookValues(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
        }
        let next = min(0.6, max(-0.6, values.contrast + delta))
        guard next != values.contrast else { return }
        values.contrast = next
        renderRaw(values, mask: rawMask, summary: delta > 0
            ? LP.feedback("已加强中间调反差，保护亮暗部。", "Midtone contrast increased with shadow and highlight protection.")
            : LP.feedback("已放柔中间调反差。", "Midtone contrast softened."))
    }

    func reviseRawPhoto(_ text: String) {
        guard let values = rawValues else { return }
        let language = ConversationLanguage.inferred(text, fallback: replyLanguage)
        guard !busy else {
            cameraFeedback(language.line("This photo is still processing.", "这张照片还在处理中。"))
            return
        }
        if case .undo? = RecipeIntent.parse(text) { undoRawPhoto(); return }
        if let step = SavedBrightnessDraft.voiceStep(text) {
            guard rawPending == nil else { return }
            let (next, _, zh, en) = RawPhotoDirection.brightness(step, values: values)
            guard next != values else {
                cameraFeedback(language.line("Brightness is at its limit.", "亮度已到上限。")); return
            }
            renderRaw(next, mask: rawMask, summary: language.line(en, zh), isNudge: true)
            return
        }
        if case let .strength(strength)? = RecipeIntent.parse(text) {
            var next = values; next.strength = min(1, max(0, strength))
            requestRawEdit(next, local: next.requiresMask,
                           summary: language.line("Set My Look strength to \(Int(next.strength * 100))%.",
                                                  "风格强度设为 \(Int(next.strength * 100))%。"))
            return
        }
        let change: (MyLookValues, Bool, String, String)?
        if case let .adjustCamera(.bias(tenths, relative))? = CameraDialogue.local(text) {
            change = RawPhotoDirection.brightness(Double(tenths) / 10, values: values, absolute: !relative)
        } else {
            change = RawPhotoDirection.change(text, values: values)
        }
        guard let (next, local, chinese, english) = change else {
            cameraFeedback(language.line("Try “brighten the photo”, “more contrast” or “tone down the background”.",
                                         "可以试试「整张照片提亮」「反差高一点」或「背景再淡一点」。"))
            return
        }
        requestRawEdit(next, local: local, summary: language.line(english, chinese))
    }

    private func requestRawEdit(_ values: MyLookValues, local: Bool, summary: String) {
        guard let base = rawValues, !busy else { return }
        guard values != base else {
            cameraFeedback(LP.feedback("这项调整已到上限。", "This adjustment is already at its limit."))
            return
        }
        if local && rawMask == nil {
            guard canSelectRawSubject else {
                cameraFeedback(LP.feedback("这台 iPhone 暂时只能调整整张原片。", "This iPhone only supports whole-photo RAW adjustments."))
                return
            }
            rawPending = (values, summary); rawNeedsSubject = true; rawCompare = false
            cameraFeedback(LP.feedback("在照片上点一下需要保留的主体。", "Tap the subject you want to protect."))
            return
        }
        rawPending = nil
        renderRaw(values, mask: rawMask, summary: summary)
    }

    func selectRawSubject(_ point: CGPoint) {
        guard let asset = rawPhoto, let base = rawValues, rawNeedsSubject, !busy else { return }
        let pending = rawPending
        start(LP.feedback("正在核对主体…", "Checking the subject…")) { token in
            let result = try await Task.detached(priority: .userInitiated) { () -> (CIImage, CGImage)? in
                guard let mask = asset.subjectMask(point: point) else { return nil }
                return (mask, try asset.render(pending?.0 ?? base, mask: mask))
            }.value
            guard self.generation == token else { return }
            guard let (mask, image) = result else {
                self.cameraFeedback(LP.feedback("试试点主体的中央。", "Try tapping the middle of the subject."))
                return
            }
            self.rawMask = mask; self.rawNeedsSubject = false; self.rawPending = nil
            if let (next, _) = pending {
                self.rawHistory.append((base, self.rawBrightnessDraft))
                self.rawBrightnessDraft?.rendered(before: base, after: next, isNudge: false)
                self.rawValues = next
            }
            self.rawCompare = false; self.photo = UIImage(cgImage: image)
            self.cameraFeedback(pending?.1 ?? LP.feedback("已选中主体。", "Subject selected."))
        }
    }

    func undoRawPhoto() {
        guard let last = rawHistory.last, !busy else { return }
        rawPending = nil
        renderRaw(last.grade, mask: rawMask, summary: LP.feedback("已撤销上一次调整。", "Undid the last edit."), undo: true)
    }

    func skipRawSubject() {
        guard var values = rawValues, rawNeedsSubject, !busy else { return }
        rawPending = nil
        values.muteBackground = 0
        values.detail?.subjectEV = 0
        values.detail?.backgroundEV = nil
        values.detail?.blur = 0
        if values == rawValues {
            rawNeedsSubject = false
            cameraFeedback(LP.feedback("保留整张照片的调整。", "Kept the whole-photo edits."))
        } else {
            renderRaw(values, mask: nil, summary: LP.feedback("保留整张照片的调整。", "Kept the whole-photo edits."))
        }
    }

    private func renderRaw(_ values: MyLookValues, mask: CIImage?, summary: String, undo: Bool = false, isNudge: Bool = false) {
        guard let asset = rawPhoto, let before = rawValues else { return }
        start(LP.feedback("正在更新照片…", "Updating the photo…")) { token in
            let image = try await Task.detached(priority: .userInitiated) { try asset.render(values, mask: mask) }.value
            guard self.generation == token else { return }
            if undo {
                self.rawBrightnessDraft = self.rawHistory.popLast()?.brightness
            } else {
                self.rawHistory.append((before, self.rawBrightnessDraft))
                self.rawBrightnessDraft?.rendered(before: before, after: values, isNudge: isNudge)
            }
            self.rawValues = values; self.rawCompare = false
            self.rawNeedsSubject = values.requiresMask && mask == nil && self.canSelectRawSubject
            self.photo = UIImage(cgImage: image)
            self.cameraFeedback(summary)
        }
    }

    func importWorkspacePhoto(_ data: Data) throws {
        cancelWork()
        try setPhoto(data, place: "")
    }
    func importPhoto(_ item: PhotosPickerItem) {
        start(LP.feedback("正在打开照片…", "Opening photo…")) { token in
            guard let bytes = try await item.loadTransferable(type: Data.self) else { throw TravelError.photo }
            let jpeg = try await Task.detached { try TravelImage.prepare(bytes) }.value
            guard self.generation == token else { return }
            try self.setPhoto(jpeg, place: "")
        }
    }
    func pickPortraitFace(_ point: CGPoint) {
        guard let pending = pendingPortrait else { return }
        portraitHint = CGRect(x:point.x-0.001,y:point.y-0.001,width:0.002,height:0.002)
        onCommand?(.portrait(pending))
    }

    func editPortrait(_ goal: String, preview: LunaPreviewRenderer, selection: CGRect?,
                      valid: @escaping @MainActor () -> Bool,
                      controls: @escaping @MainActor (PortraitFrame, Set<String>, @escaping @MainActor () -> Bool) async -> (Bool?,Bool?),
                      frozen: @escaping @MainActor () -> Void) {
        let terms = Set(goal.split(separator:",").map(String.init))
        let side = terms.contains("left") ? "left" : (terms.contains("right") ? "right" : nil)
        let saved = current, stream = preview.id
        let memory = portraitSession.flatMap { saved == $0.output && side == nil ? $0 : nil }
        let preferred = portraitHint ?? (side == nil ? (saved == nil ? selection : portraitSession?.displayFace) : nil)
        portraitHint = nil; pendingPortrait = nil
        receipt()
        start(LP.feedback("正在看人物和背景…","Checking the subject and background…")) { token in
            @MainActor func active() -> Bool {
                self.generation == token && !Task.isCancelled && valid()
                    && (saved != nil || (preview.id == stream && preview.live))
            }
            let frame: PortraitFrame, source: Data
            var focusResult: Bool?, exposureResult: Bool?
            func analyse(_ data: Data, hint: CGRect?, previous: PortraitFrame? = nil) async throws -> PortraitFrame {
                try await Task.detached(priority:.userInitiated) { try PortraitFrame.analyse(data,hint:hint,side:side,previous:previous) }.value
            }
            do {
                if let memory {
                    frame = memory.frame; source = memory.input
                } else if let saved {
                    frame = try await analyse(saved,hint:preferred); source = saved
                } else {
                    guard let stream, active() else { throw PortraitError.frame }
                    let first = try await preview.portraitSample(stream:stream)
                    let initial = try await analyse(first.jpeg,hint:preferred)
                    guard active() else { return }
                    let accepted = await controls(initial,terms,active)
                    guard active() else { return }
                    // Require a new camera sample after the control has settled, including when
                    // the camera only acknowledged the request but the lens did not improve.
                    let settle = (accepted.0 == true || accepted.1 == true) ? 0.35 : 0
                    let next = try await preview.portraitSample(stream:stream,after:first,since:ProcessInfo.processInfo.systemUptime+settle)
                    let f = initial.face
                    frame = try await analyse(next.jpeg,hint:f.insetBy(dx:-f.width*0.5,dy:-f.height*0.5),previous:initial)
                    source = next.jpeg
                    if let ack = accepted.0 { focusResult = ack && frame.stats.faceTexture > initial.stats.faceTexture*1.04+0.001 }
                    if let ack = accepted.1 { exposureResult = ack && frame.stats.face > initial.stats.face+0.008 }
                }
            } catch PortraitError.choosePerson {
                if active() { self.pendingPortrait = goal; self.cameraFeedback(PortraitError.choosePerson.localizedDescription) }
                return
            }
            guard active() else { return }
            let prior = memory?.grade ?? PortraitGrade()
            let result = try await Task.detached(priority:.userInitiated) { try PortraitEdit.render(frame,prior:prior,terms:terms) }.value
            guard active(), let image = UIImage(data:result.jpeg) else { return }
            if saved == nil { try self.setPhoto(source,place:""); frozen() }
            let ext = frame.image.extent, crop = result.bounds, face = frame.face
            let displayFace = CGRect(x:(face.minX*ext.width-crop.minX)/crop.width,y:(face.minY*ext.height-crop.minY)/crop.height,
                                     width:face.width*ext.width/crop.width,height:face.height*ext.height/crop.height)
            self.portraitSession = PortraitSession(frame:frame,grade:result.grade,input:source,output:result.jpeg,displayFace:displayFace)
            self.pendingPortrait = nil; self.current = result.jpeg; self.photo = image
            self.recipe = ColorRecipe(); self.previousLooks = []; self.lookHistory = []; self.look = .original
            self.cameraFeedback(result.feedback(prior:prior,terms:terms,focus:focusResult,exposure:exposureResult))
        }
    }

    func editLive(_ preview: LunaPreviewRenderer, intent: RecipeIntent) {
        if original != nil { handleRecipe(intent); return }
        let stream = preview.id
        start("Capturing photo…") { token in
            let frame = try await preview.capture()
            guard self.generation == token, preview.live, preview.id == stream else { return }
            try self.setPhoto(frame, place: "")
            self.handleRecipe(intent)
        }
    }

    func capture(_ preview: LunaPreviewRenderer, question: TravelQuestion? = nil, words: String = "") {
        let place = shareLocation ? location.hint : ""
        let stream = preview.id
        start(LP.feedback("正在拍一帧…", "Capturing a frame…")) { token in
            let data = try await preview.capture()
            guard self.generation == token else { return }
            guard preview.id == stream, preview.live else { throw TravelError.noFrame }
            try self.setPhoto(data, place: place)
            if let question { self.ask(question, words: words) }
            else if self.listening { self.speak(LP.feedback("已拍下。可以说推荐机位，或保存照片。", "Captured. Say ‘Suggest a camera angle’ or ‘Save photo’.")) }
        }
    }
    func ask(_ question: TravelQuestion, words: String = "", live preview: LunaPreviewRenderer? = nil) {
        guard current != nil || preview != nil else { return }
        receipt()
        let savedPhoto = current
        let stream = preview?.id
        let selectedProvider = creativeProvider
        let selectedKey = creativeKey
        let language = ConversationLanguage.inferred(words, fallback: replyLanguage)
        guard creativeReady else {
            message = selectedProvider == .codex ? TravelError.serviceUnavailable.localizedDescription : TravelError.key.localizedDescription
            return
        }
        let place = [city, shareLocation ? (preview == nil ? captureLocation : location.hint) : ""].filter { !$0.isEmpty }.joined(separator: LP.feedback("，", ", "))
        answer = ""
        start(LP.feedback("正在分析这张照片…", "Analysing this photo…")) { token in
            let data: Data
            if let preview {
                data = try await preview.capture()
                guard preview.id == stream && preview.live else { throw TravelError.noFrame }
            } else if let savedPhoto { data = savedPhoto }
            else { throw TravelError.photo }
            guard self.generation == token else { return }
            let result = try await question.answer(data: data, provider: selectedProvider, key: selectedKey,
                                                   place: place, question: words, language: language)
            guard self.generation == token else { return }
            self.answerLanguage = language; self.answer = result; self.message = preview == nil ? question.label : result; self.speak(result, in: language)
        }
    }
    func apply(_ next: TravelLook) {
        recipe = ColorRecipe(); previousLooks = []; lookHistory = []
        guard let original else { message = LP.feedback("先拍一张或从相册选择照片。", "Take a photo or choose one from your library first."); return }
        start(LP.feedback("正在调整照片…", "Adjusting photo…")) { token in
            let base = self.portraitSession?.output ?? original
            let data = next == .original ? original : try await Task.detached { try TravelImage.prepare(base, look: next) }.value
            guard self.generation == token else { return }
            guard let image = UIImage(data: data) else { throw TravelError.photo }
            if next == .original { self.portraitSession = nil }
            self.photo = image; self.current = data; self.look = next; self.answer = ""; self.message = next.label
        }
    }
    func handleRecipe(_ intent: RecipeIntent) {
        if case .describe(let words) = intent, words.isEmpty {
            awaitingLookStyle = true
            message = GradeIssue.askStyle.localizedDescription
            if listening { speak(message) }
            return
        }
        awaitingLookStyle = false
        guard let original = portraitSession?.output ?? original else { message = LP.feedback("先连接相机取得预览，或打开一张照片，我就可以调色。", "Connect the live preview or open a photo to apply this look."); if listening { speak(message) }; return }
        if case .undo = intent, let session = portraitSession, current == session.output {
            let restored = session.input
            current = restored; photo = UIImage(data:restored); portraitSession = nil
            cameraFeedback(LP.feedback("已撤销这组人像调整。","Restored the photo from before the portrait adjustments."))
            return
        }
        switch intent {
        case .undo:
            guard let previous = previousLooks.popLast() else { return }
            lookHistory.removeLast(); adjust(previous)
        case .strength(let value):
            let mark = LP.feedback("调整强度", "Adjust strength")
            if lookHistory.last != mark { remember(mark) }
            var next = recipe; next.strength = min(1, max(0, value)); adjust(next, announce: true)
        case .describe(let words):
            if busy, gradeTask == generation {
                if queuedDirections.count < 6 { queuedDirections.append(words) }
                return
            }
            if let next = LookBaseline.resolve(words, base: recipe) { remember(words); adjust(next, announce: true); return }
            guard onlineLooks, creativeReady else {
                message = LP.feedback("可以直接调暗部、高光、冷暖、饱和度和对比度。自由描述需在旅行设置开启在线调色。", "Choose a built-in look, or open Assistant settings to connect a service for this description."); if listening { speak(message) }; return
            }
            receipt()
            let previous = recipe, language = ConversationLanguage.inferred(words, fallback: replyLanguage)
            start(LP.feedback("正在设计滤镜…", "Designing your look…")) { token in
                let next = try await OnlineRecipe.interpret(words, base: previous, history: self.lookHistory, key: self.creativeKey, provider: self.creativeProvider)
                guard self.generation == token else { return }
                let bytes = try await Task.detached { try TravelImage.render(original, recipe: next) }.value
                guard self.generation == token, let image = UIImage(data: bytes) else { return }
                self.remember(words); self.recipe = next; self.current = bytes; self.photo = image; self.look = .original
                self.message = LP.feedback(GradeReply.summary(from: previous, to: next, chinese: true), GradeReply.summary(from: previous, to: next))
                if self.listening { self.speak(self.message, in: language) }
            }
            gradeTask = generation
        case .save(let name):
            let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            guard !name.isEmpty, !busy else { return }
            let old = savedLooks.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
            guard old != nil || savedLooks.count < 100 else { message = LP.feedback("已保存 100 个配方，可用已有名称更新。", "100 looks saved. Use an existing name to update one."); return }
            var next = savedLooks.filter { $0.id != old?.id }
            next.insert(SavedLook(id: old?.id ?? UUID(), name: name, recipe: recipe), at: 0)
            if let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: looksKey); savedLooks = next }
            message = LP.feedback("滤镜「\(name)」已保存", "Saved look ‘\(name)’")
        case .use(let name):
            guard let saved = savedLooks.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                message = LP.feedback("没有找到这个滤镜", "No saved look with that name"); return
            }
            remember(name); adjust(saved.recipe)
        }
    }

    func adjust(_ next: ColorRecipe, announce: Bool = false) {
        guard next.valid, let original = portraitSession?.output ?? original else { return }
        let previous = recipe, language = replyLanguage
        recipe = next
        start(LP.feedback("正在调色…", "Grading…")) { token in
            try await Task.sleep(nanoseconds: 140_000_000)
            try Task.checkCancellation()
            let bytes = try await Task.detached { try TravelImage.render(original, recipe: next) }.value
            guard self.generation == token, let image = UIImage(data: bytes) else { return }
            self.current = bytes; self.photo = image; self.look = .original
            self.message = LP.feedback(GradeReply.summary(from: previous, to: next, chinese: true), GradeReply.summary(from: previous, to: next))
            if announce { self.conversation.remember("photo", self.message) }
            if announce && self.listening { self.speak(self.message, in: language) }
        }
        gradeTask = generation
    }

    func save() {
        if let asset = rawPhoto, let values = rawValues, !busy {
            let mask = rawMask
            guard rawPending == nil, !values.requiresMask || mask != nil else {
                cameraFeedback(LP.feedback("点一下主体后再保存，才能应用这次局部调整。",
                                           "Tap the subject before saving to apply the local look."))
                return
            }
            guard let rawLibraryID, let rawLibrary else { return }
            start(LP.feedback("正在导出全分辨率成片…", "Exporting the full-resolution photo…")) { token in
                let (image, reusable) = try await Task.detached(priority: .userInitiated) {
                    (try asset.export(values, mask: mask), asset.reusableGrade(values))
                }.value
                guard self.generation == token else { return }
                let learned = try rawLibrary.confirmCapture(rawLibraryID, jpeg: image, grade: values, reusable: reusable, brightnessDraft: self.rawBrightnessDraft)
                self.cameraFeedback(learned
                    ? LP.feedback("全分辨率成片已保存到图库，并加入 My Look 学习。", "Full-resolution photo saved to Library and included in My Look.")
                    : LP.feedback("全分辨率成片已保存到图库。", "Full-resolution photo saved to Library."))
            }
            return
        }
        guard let current, !busy else { return }
        start(LP.feedback("正在保存…", "Saving…")) { token in
            try await self.savePhoto(current, token: token)
        }
    }
    func saveLookPair(pixels: CVPixelBuffer, scope: LookScope, values: MyLookValues, subject: CGRect?, singlePerson: Bool, didSave: @escaping (LookTrainingSample?) -> Void) {
        guard !busy else { return }
        start("Saving preview frame and My Look…") { token in
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard self.generation == token else { return }
            guard permission == .authorized || permission == .limited else {
                self.message = "Allow LunaPods to add photos in iPhone Settings."; return
            }
            let (pair, training) = try await Task.detached(priority:.userInitiated) {
                let engine = MyLookRenderer()
                let raw = CIImage(cvPixelBuffer:pixels)
                guard let source = engine.context.jpegRepresentation(of:raw,colorSpace:MyLookRenderer.space,options:[:]) else { throw TravelError.photo }
                var assets = [("Luna-preview-frame.jpg",source)]
                var training: LookTrainingSample?
                if values.strength > 0 {
                    let originalValues = MyLookValues.baseline(scope)
                    let copy = try engine.render(raw,scope:scope,values:values,maxEdge:max(raw.extent.width,raw.extent.height),
                                                 detectScope: true, subject:subject,singlePerson:singlePerson, verifyAgainst: originalValues)
                    guard let edited = engine.context.jpegRepresentation(of:CIImage(cgImage:copy.image),colorSpace:MyLookRenderer.space,options:[:]) else { throw TravelError.photo }
                    assets.append(("Luna-My-Look.jpg",edited))
                    if (copy.meanRGBChange ?? 0) >= 1, let classified = copy.detected, let light = engine.sceneLight(raw) {
                        let sourceID = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
                        training = LookTrainingSample(sourceID: sourceID, scope: classified, light: light, grade: values)
                    }
                }
                return (assets, training)
            }.value
            guard self.generation == token else { return }
            try await PHPhotoLibrary.shared().performChanges {
                for (name,bytes) in pair {
                    let options = PHAssetResourceCreationOptions(); options.originalFilename = name
                    PHAssetCreationRequest.forAsset().addResource(with:.photo,data:bytes,options:options)
                }
            }
            if self.generation == token {
                didSave(training)
                self.cameraFeedback(pair.count == 1 ? LP.feedback("已保存原始取景帧。","Unedited preview frame saved to iPhone Photos.") : LP.feedback("已保存原始取景帧和滤镜照片。","Preview frame and My Look copy saved to iPhone Photos."))
            }
        }
    }

    func savePreviewFrame(_ preview: LunaPreviewRenderer) {
        guard !busy else { return }
        let stream = preview.id
        start(LP.feedback("正在保存取景帧…", "Saving preview frame…")) { token in
            let frame = try await preview.capture()
            guard self.generation == token else { return }
            guard preview.id == stream, preview.live else { throw TravelError.noFrame }
            try await self.savePhoto(frame, token: token, previewFrame: true)
        }
    }

    private func savePhoto(_ current: Data, token: UUID, previewFrame: Bool = false, developedRAW: Bool = false) async throws {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard generation == token else { return }
        guard permission == .authorized || permission == .limited else {
            message = LP.feedback("请在系统设置中允许 LunaPods 添加照片。", "Allow LunaPods to add photos in iPhone Settings."); return
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: current, options: nil)
        }
        if generation == token {
            if previewFrame {
                cameraFeedback(LP.feedback("取景帧已保存到 iPhone 照片。", "Preview frame saved to iPhone Photos."))
            } else if developedRAW {
                cameraFeedback(LP.feedback("全分辨率成片已另存到照片。", "Full-resolution copy saved to Photos."))
            } else {
                message = LP.feedback("已保存到照片", "Saved to Photos")
                if listening { speak(LP.feedback("照片已保存。", "Photo saved.")) }
            }
        }
    }
}
