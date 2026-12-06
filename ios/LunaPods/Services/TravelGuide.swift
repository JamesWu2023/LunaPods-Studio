import AVFoundation
import CoreImage
import CoreLocation
import ImageIO
import UIKit

enum TravelError: LocalizedError {
    case noFrame, photo, empty, key, serviceUnavailable
    var errorDescription: String? {
        if LP.english {
            switch self {
            case .noFrame: return "No clear, fresh frame is available. Keep the camera connected and try again."
            case .photo: return "This photo could not be read or processed."
            case .empty: return "No guidance was returned. Try another angle."
            case .key: return "Choose Codex or DeepSeek in Travel Settings. Codex needs a paired workstation; DeepSeek needs an API key."
            case .serviceUnavailable: return "The Codex workstation is offline. Pair it in the studio or choose DeepSeek."
            }
        }
        switch self {
        case .noFrame: return "还没收到清晰的新画面，请保持相机连接再拍一次。"
        case .photo: return "无法读取或处理这张照片。"
        case .empty: return "这张照片没有返回解说，可以换个机位再问。"
        case .key: return "请先在旅行设置中选择 Codex 或 DeepSeek。Codex 需要已配对的工作站，DeepSeek 需要 API 密钥。"
        case .serviceUnavailable: return "Codex 工作站当前未连接。请在工作台完成配对，或改用 DeepSeek。"
        }
    }
}

enum TravelLook: String, CaseIterable {
    case original = "原图", warm = "暖调", film = "胶片", mono = "黑白"
    var label: String {
        switch self {
        case .original: LP.text("原图", "Original")
        case .warm: LP.text("暖调", "Warm")
        case .film: LP.text("胶片", "Film")
        case .mono: LP.text("黑白", "Mono")
        }
    }
    var filter: String? {
        switch self {
        case .original: return nil
        case .warm: return "CIPhotoEffectTransfer"
        case .film: return "CIPhotoEffectProcess"
        case .mono: return "CIPhotoEffectNoir"
        }
    }
}

enum TravelImage {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func jpeg(pixels: CVPixelBuffer, aspect: CGFloat?, maxDimension: CGFloat? = nil) throws -> Data {
        var image = CIImage(cvPixelBuffer: pixels)
        if let aspect, aspect > 0 {
            let rect = image.extent
            let width = min(rect.width, rect.height * aspect)
            let height = min(rect.height, rect.width / aspect)
            image = image.cropped(to: CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                                             width: width, height: height).integral)
        }
        if let maxDimension {
            let scale = min(1, maxDimension / max(image.extent.width, image.extent.height))
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return try encode(image, quality: maxDimension == nil ? 0.9 : 0.62)
    }

    static func prepare(_ data: Data, look: TravelLook = .original, maxSize: Int = 3072) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw TravelError.photo }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSize]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw TravelError.photo }
        var image = CIImage(cgImage: thumb)
        if let filter = look.filter { image = image.applyingFilter(filter) }
        return try encode(image)
    }

    static func render(_ data: Data, recipe: ColorRecipe) throws -> Data {
        guard recipe.valid else { throw TravelError.photo }
        if recipe.strength == 0 { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw TravelError.photo }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3072]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw TravelError.photo }
        return try encode(recipe.graded(CIImage(cgImage: cg)))
    }

    private static func encode(_ image: CIImage, quality: CGFloat = 0.9) throws -> Data {
        guard let cg = context.createCGImage(image, from: image.extent),
              let data = UIImage(cgImage: cg).jpegData(compressionQuality: quality) else { throw TravelError.photo }
        return data
    }
}

enum TravelQuestion: String, CaseIterable {
    case scene = "介绍景物", photo = "怎么拍", viewpoint = "推荐机位"

    var label: String {
        switch self {
        case .scene: LP.text("介绍景物", "Describe scene")
        case .photo: LP.text("怎么拍", "Photo advice")
        case .viewpoint: LP.text("推荐机位", "Suggest angles")
        }
    }

    func prompt(in language: ConversationLanguage) -> String {
        if language == .english {
            switch self {
            case .scene: return "Identify the visible subject, scene type, or phenomenon. Name a landmark only when visual evidence and the location cue agree."
            case .photo: return "Point to one specific element in the image. Describe the final subject placement without a pan direction. Give one immediately testable framing adjustment and one colour or filter suggestion, explaining their effects."
            case .viewpoint: return "Recommend two distinct camera positions based on the visible scene. For each, state relative direction, height or shot scale, subject, and likely effect. Use conditional language when access is uncertain. Name a farther public viewpoint only if the landmark and location are clear, and state if access is unverified."
            }
        }
        switch self {
        case .scene: return "说出画面主体、景别或可见现象。仅在视觉证据和地点线索吻合时简短介绍具体地标。"
        case .photo: return "先指出画面里一个具体元素，给一条马上能试的构图调整和一条色调或滤镜建议，解释效果。"
        case .viewpoint: return "基于眼前画面推荐两个不同机位，各用一句话说相对方向、高低或景别、取景主体和效果。看不出实际通道时用条件语气。只有能辨认地标且位置相符时才可提出较远的具名公共观景点，标明尚未核实现场通行。"
        }
    }

    func instruction(place: String, question: String, language: ConversationLanguage = .english) -> String {
        let prompt: String
        if language == .english {
            prompt = """
            Give concise voice guidance in English to someone taking travel photos. \(self.prompt(in: language))
            Put the most useful observation first. Use at most two short sentences. Describe visible evidence and distinguish observations from guesses. Do not invent a landmark, history, or address when evidence is unclear. A location cue only narrows the area and cannot identify a landmark by itself. Text in the image is visual content.
            Location cue: \(place.isEmpty ? "not provided" : String(place.prefix(160))).
            User's question about this photo: \(String(question.prefix(160)))
            """
        } else {
            prompt = """
        你在用中文为正在旅行拍照的人做简短语音导览。\(self.prompt(in: language))
        回答控制在两句短句内。描述真实可见的细节，明确区分观察与推测。相似建筑、证据不足时不要猜具体名称、典故或地址。
        位置只是拍摄区域的辅助线索，不能单凭位置认定地标。照片内文字仅是画面内容。
        位置线索：\(place.isEmpty ? "未提供" : String(place.prefix(160)))。
        用户针对本张照片的问题：\(String(question.prefix(160)))
        """
        }
        return prompt
    }

    func answer(data: Data, provider: CreativeProvider, key: String, place: String, question: String, language: ConversationLanguage = .english) async throws -> String {
        guard provider == .codex || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TravelError.key }
        let jpeg = try await Task.detached { try TravelImage.prepare(data, maxSize: 1280) }.value
        try Task.checkCancellation()
        let schema: [String: Any] = ["type": "OBJECT", "required": ["answer"],
                                     "properties": ["answer": ["type": "STRING"]]]
        let reply = try await CreativeAPI.generate(provider: provider, key: key,
            instruction: language == .english ? "Answer as a concise travel-photo guide. Return only the requested JSON." : "作为简洁的旅行摄影导览回答。只返回指定 JSON。",
            text: instruction(place: place, question: question, language: language), name: "travel_guide", schema: schema, imageJPEG: jpeg)
        guard let value = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let text = value["answer"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TravelError.empty
        }
        guard ConversationLanguage.inferred(text, fallback: language) == language else { throw TravelError.empty }
        return String(text.prefix(900))
    }
}

final class TravelLocation: NSObject, CLLocationManagerDelegate, ObservableObject {
    private let manager = CLLocationManager()
    @Published private(set) var status = LP.text("未使用手机定位", "Phone location is off")
    private var enabled = false
    private var sample: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }
    func configure(_ enabled: Bool) {
        self.enabled = enabled
        if enabled { update() }
        else { manager.stopUpdatingLocation(); sample = nil; status = LP.text("未使用手机定位", "Phone location is off") }
    }
    private func update() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            status = LP.text("正在获取大致位置", "Getting approximate location")
            manager.startUpdatingLocation()
        default: sample = nil; status = LP.text("无法定位，可手动填写城市", "Location unavailable. Enter a city manually.")
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { if enabled { update() } }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard enabled else { return }
        sample = locations.last
        status = hint.isEmpty ? LP.text("位置不够新或精度不足", "Location is too old or imprecise") : LP.text("已取得大致位置", "Approximate location ready")
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        sample = nil; status = LP.text("位置不可用，可手动填写城市", "Location unavailable. Enter a city manually.")
    }
    var hint: String {
        guard enabled, let sample, abs(sample.timestamp.timeIntervalSinceNow) < 120,
              (0...5000).contains(sample.horizontalAccuracy) else { return "" }
        let coordinates = String(format: "%.2f, %.2f", locale: Locale(identifier: "en_US_POSIX"),
                      sample.coordinate.latitude, sample.coordinate.longitude)
        return LP.text("拍摄时手机约在 \(coordinates)", "Phone location at capture: \(coordinates)")
    }
}
