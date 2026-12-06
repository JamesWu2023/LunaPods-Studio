import CoreImage
import CoreML
import Vision

/// Session-local clothing/body appearance. No face recognition or persisted identity.
struct PersonIdentity {
    static let minimumSimilarity: Float = 0.75
    private static let model: VNCoreMLModel? = {
        var url = Bundle.main.url(forResource: "LunaPersonIdentity", withExtension: "mlmodelc")
        #if os(macOS)
        if let fixture = ProcessInfo.processInfo.environment["LUNA_TEST_PERSON_MODEL"] {
            url = URL(fileURLWithPath: fixture)
        }
        #endif
        guard let url, let model = try? MLModel(contentsOf: url, configuration: MLModelConfiguration()) else { return nil }
        return try? VNCoreMLModel(for: model)
    }()

    static func embedding(_ patch: CIImage) -> [Float]? {
        guard let model, !Task.isCancelled else { return nil }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(ciImage: patch, orientation: .up, options: [:]).perform([request])
            guard let observation = request.results?.first as? VNCoreMLFeatureValueObservation,
                  let output = observation.featureValue.multiArrayValue, output.count == 512 else { return nil }
            let values = (0..<output.count).map { output[$0].floatValue }
            let length = sqrt(values.reduce(Float(0)) { $0 + $1 * $1 })
            guard length.isFinite, length > 0 else { return nil }
            return values.map { $0 / length }
        } catch { return nil }
    }

    private var target: [[Float]]
    private let others: [[Float]]
    init(seed: [Float], others: [[Float]]) {
        self.target = [seed]; self.others = others
    }

    private func similarity(_ embedding: [Float], to gallery: [[Float]]) -> Float {
        gallery.map { view in zip(view, embedding).reduce(Float(0)) { $0 + $1.0 * $1.1 } }.max() ?? 0
    }

    // A strong match to another person seen at selection counts against the return.
    func score(_ embedding: [Float]) -> Float {
        let positive = similarity(embedding, to: target)
        return min(positive, Self.minimumSimilarity + positive - similarity(embedding, to: others) - 0.08)
    }

    mutating func learnConfirmed(_ embedding: [Float]) {
        guard score(embedding) >= 0.8, similarity(embedding, to: target) < 0.95 else { return }
        if target.count == 6 { target.remove(at: 1) }
        target.append(embedding)
    }
}
