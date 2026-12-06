import Foundation
#if canImport(CoreImage)
import CoreImage
#endif

struct SceneContext {
    let features: [Double]

    init?(features: [Double]) {
        guard features.count == 8, features.first == 1,
              features.allSatisfy({ (-1...1).contains($0) }) else { return nil }
        self.features = features
    }

    init?(rgba: [UInt8], c3: Bool = false) {
        guard !rgba.isEmpty, rgba.count.isMultiple(of: 4) else { return nil }
        let side = 64
        guard !c3 || rgba.count == side * side * 4 else { return nil }

        var rgb = stride(from: 0, to: rgba.count, by: 4).flatMap { i in
            [Double(rgba[i]) / 255, Double(rgba[i + 1]) / 255,
             Double(rgba[i + 2]) / 255]
        }
        if c3 {
            // Separable 5-tap B3-spline à trous wavelet decomposition (steps 1, 2, 4).
            // Strips fine detail bands (w1-w3: fur, foliage, sensor noise) so only coarse lighting base c3 remains.
            let kernel = [1.0, 4, 6, 4, 1].map { $0 / 16 }
            func reflect(_ i: Int) -> Int {
                if i < 0 { return -i }
                return i < side ? i : 2 * side - 2 - i
            }
            var work = rgb
            for step in [1, 2, 4] {
                for horizontal in [true, false] {
                    for y in 0..<side {
                        for x in 0..<side {
                            for channel in 0..<3 {
                                var sum = 0.0
                                for (tap, weight) in kernel.enumerated() {
                                    let offset = (tap - 2) * step
                                    let sx = horizontal ? reflect(x + offset) : x
                                    let sy = horizontal ? y : reflect(y + offset)
                                    sum += weight * rgb[(sy * side + sx) * 3 + channel]
                                }
                                work[(y * side + x) * 3 + channel] = sum
                            }
                        }
                    }
                    swap(&rgb, &work)
                }
            }
        }

        var luma = [Double](), warm = 0.0, sat = 0.0
        for i in stride(from: 0, to: rgb.count, by: 3) {
            let r = rgb[i], g = rgb[i + 1], b = rgb[i + 2]
            luma.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            warm += r - b
            let hi = max(r, g, b)
            if hi > 0.0001 { sat += (hi - min(r, g, b)) / hi }
        }
        let ordered = luma.sorted(), count = Double(luma.count)
        func percentile(_ p: Double) -> Double {
            let index = p * (count - 1), lo = Int(index)
            return ordered[lo] + (index - Double(lo)) *
                (ordered[min(lo + 1, ordered.count - 1)] - ordered[lo])
        }
        let p10 = percentile(0.1), p90 = percentile(0.9)
        // 8-D scene context vector: [bias, meanLuma, p10Shadow, p90Highlight, dynamicRange, clippedFrac, warmth, saturation].
        features = [1, luma.reduce(0, +) / count, p10, p90, p90 - p10,
                    Double(luma.filter { $0 > 0.9 }.count) / count,
                    warm / count, sat / count]
    }
}

/// Online ridge-regression look learner (8-D scene context -> 6-D bounded edit recipe)
/// updated via Sherman-Morrison recursive least squares (RLS) with diagonal prior lambda = 2.2.
struct OnlineContextualLookLearner: Codable {
    private var covariance = (0..<64).map { $0.isMultiple(of: 9) ? 1.0 / 2.2 : 0 }
    private var weights = [Double](repeating: 0, count: 48)

    init() {}

    private enum CodingKeys: String, CodingKey { case covariance, weights }
    init(from decoder: Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        covariance = try stored.decode([Double].self, forKey: .covariance)
        weights = try stored.decode([Double].self, forKey: .weights)
        guard covariance.count == 64, weights.count == 48,
              covariance.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              stride(from: 0, to: 64, by: 9).allSatisfy({ covariance[$0] > 0 }),
              weights.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }) else {
            throw DecodingError.dataCorruptedError(forKey: .covariance, in: stored, debugDescription: "Invalid online look state")
        }
    }

    private func dot(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private func leverage(_ x: [Double]) -> [Double] {
        (0..<8).map { i in (0..<8).reduce(0) { $0 + covariance[8 * i + $1] * x[$1] } }
    }

    private func fitted(_ x: [Double]) -> [Double] {
        (0..<6).map { j in (0..<8).reduce(0) { $0 + weights[6 * $1 + j] * x[$1] } }
    }

    /// Predict bounded edit offsets, attenuated by posterior leverage `x^T P x` in unfamiliar scenes.
    func predict(_ scene: SceneContext) -> [Double] {
        let x = scene.features, scale = 1 + 0.35 * max(0, dot(x, leverage(x)))
        return fitted(x).map { min(0.85, max(-0.85, $0 / scale)) }
    }

    /// Rank-1 Sherman-Morrison RLS update from a user-confirmed 6-D edit recipe in [-1, 1].
    @discardableResult
    mutating func updateConfirmed(_ scene: SceneContext, recipe: [Double]) -> Bool {
        guard recipe.count == 6, recipe.allSatisfy({ (-1...1).contains($0) }) else { return false }
        let x = scene.features, px = leverage(x), denominator = 1 + dot(x, px)
        guard denominator >= 1, denominator.isFinite else { return false }
        let prediction = fitted(x)
        for i in 0..<8 {
            let gain = px[i] / denominator // Kalman / RLS gain K_i = (P x)_i / (1 + x^T P x)
            for j in 0..<8 { covariance[8 * i + j] -= gain * px[j] }
            for j in 0..<6 {
                let value = weights[6 * i + j] + gain * (recipe[j] - prediction[j])
                weights[6 * i + j] = min(1.5, max(-1.5, value))
            }
        }
        return true
    }

    mutating func updatePairwiseTweak(_ scene: SceneContext, proposed: [Double], edited: [Double]) {
        guard proposed.count == 6, proposed.allSatisfy({ (-1...1).contains($0) }),
              updateConfirmed(scene, recipe: edited) else { return }
        let delta = zip(edited, proposed).map { $0.0 - $0.1 }
        let margin = sqrt(dot(delta, delta))
        guard margin > 0.0001 else { return }
        let px = leverage(scene.features), step = 0.08 / (1 + exp(min(10, margin * 2)))
        for i in 0..<8 {
            for j in 0..<6 {
                let value = weights[6 * i + j] + step * px[i] * delta[j]
                weights[6 * i + j] = min(1.5, max(-1.5, value))
            }
        }
    }
}

enum OnlineLookCube {
    static let dimension = 17

    static func data(_ recipe: [Double]) -> Data? {
        guard recipe.count == 6, recipe.allSatisfy({ (-1...1).contains($0) }) else { return nil }
        let ev = pow(2, recipe[0] * 0.45), contrast = 1 + recipe[2] * 0.6, saturation = 1 + recipe[3]
        let warm = recipe[1], shadow = recipe[4], highlight = recipe[5]
        func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        func tone(_ i: Int) -> Double { clamp((clamp(Double(i) / 16 * ev) - 0.5) * contrast + 0.5) }
        func curve(_ x: Double, _ g: Double, _ d: Double, _ l: Double) -> Float {
            Float(clamp(g + d + (1 - 2 * d) * x + (d + l) * x * x))
        }
        var cube = [Float]()
        cube.reserveCapacity(dimension * dimension * dimension * 4)
        for b in 0..<dimension {
            for g in 0..<dimension {
                for r in 0..<dimension {
                    let red = tone(r), green = tone(g), blue = tone(b)
                    let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                    cube.append(curve(clamp(y + (red - y) * saturation), warm * 0.08, -shadow * 0.08, highlight * 0.06))
                    cube.append(curve(clamp(y + (green - y) * saturation), 0, shadow * 0.06, highlight * 0.012))
                    cube.append(curve(clamp(y + (blue - y) * saturation), -warm * 0.08, shadow * 0.09, -highlight * 0.10))
                    cube.append(1)
                }
            }
        }
        return cube.withUnsafeBytes { Data($0) }
    }

    #if canImport(CoreImage)
    static func apply(_ cube: Data, to image: CIImage) -> CIImage {
        guard cube.count == dimension * dimension * dimension * 4 * MemoryLayout<Float>.size,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": dimension, "inputCubeData": cube, "inputColorSpace": space,
        ])
    }
    #endif
}

/// Medium-scale semantic residual (subject vs. background separation), decoupled from large-scale global tone.
/// Small-scale high-frequency detail (fur, eyes, edges) is intentionally excluded from online learning
/// and preserved deterministically by edge-aware matting and depth feathering.
struct SubjectResidual: Codable, Equatable {
    var subjectEV: Double = 0
    var backgroundEV: Double = 0
    var blur: Double = 0
    var muteBackground: Double = 0

    var isZero: Bool {
        abs(subjectEV) < 0.001 && abs(backgroundEV) < 0.001 && blur < 0.001 && muteBackground < 0.001
    }

    var bounded: SubjectResidual {
        SubjectResidual(
            subjectEV: min(0.8, max(-0.6, subjectEV)),
            backgroundEV: min(0.5, max(-0.9, backgroundEV)),
            blur: min(0.7, max(0.0, blur)),
            muteBackground: min(0.6, max(0.0, muteBackground))
        )
    }
}

/// One vote per topic and UTC shooting day. Later explicit edits replace
/// that day's vote on the edited axes. Auto reads earlier days only.
struct MultiscaleTopicLookLearner: Codable {
    private struct Evidence: Codable, Equatable {
        let day: Int
        var features: [Double]?
        // Brightness normalized by 0.45 EV, then contrast.
        var tone: [Double]?
        // Warmth, then saturation, in native renderer units.
        var colour: [Double]?
        var subject: SubjectResidual?
    }

    private var topics: [String: [Evidence]] = [:]

    static func shootingDay(_ date: Date = Date()) -> Int {
        Int(floor(date.timeIntervalSince1970 / 86_400))
    }

    private func earlier(_ topic: String, _ day: Int) -> [Evidence] {
        (topics[topic] ?? []).filter { $0.day < day }
    }

    func sampleCount(topic: String, before day: Int) -> Int {
        earlier(topic, day).count
    }

    @discardableResult
    mutating func record(
        _ scene: SceneContext, topic: String, day: Int,
        tone: [Double]? = nil, colour: [Double]? = nil,
        subject: SubjectResidual? = nil
    ) -> Bool {
        func valid(_ pair: [Double]?) -> Bool {
            guard let pair else { return true }
            return pair.count == 2 && pair.allSatisfy { (-1...1).contains($0) }
        }
        guard valid(tone), valid(colour),
              tone != nil || colour != nil || subject != nil else { return false }
        if let subject {
            guard [subject.subjectEV, subject.backgroundEV, subject.blur,
                   subject.muteBackground].allSatisfy(\.isFinite) else { return false }
        }

        let old = topics[topic] ?? []
        var rows = old
        if subject?.isZero == true {
            for i in rows.indices { rows[i].subject = nil }
        }
        var vote = rows.first { $0.day == day } ?? Evidence(day: day)
        if let tone {
            vote.features = scene.features
            vote.tone = tone
        }
        if let colour { vote.colour = colour }
        if let subject { vote.subject = subject.isZero ? nil : subject.bounded }
        rows.removeAll { $0.day == day }
        rows.append(vote)
        rows.removeAll { $0.tone == nil && $0.colour == nil && $0.subject == nil }
        rows.sort { $0.day < $1.day }
        rows = Array(rows.suffix(64))
        guard rows != old else { return false }
        topics[topic] = rows
        return true
    }

    func topicColourDelta(topic: String, before day: Int) -> [Double] {
        let votes = earlier(topic, day).compactMap(\.colour)
        return (0..<2).map { axis in
            votes.reduce(0.0) { $0 + $1[axis] } / (Double(votes.count) + 4.0)
        }
    }

    func predict(_ scene: SceneContext, topic: String, before day: Int,
                 hasSubjectMask: Bool) -> (global: [Double], subject: SubjectResidual?)? {
        let rows = earlier(topic, day)
        guard rows.count >= 2 else { return nil }

        let samples = rows.compactMap { row -> (x: [Double], y: [Double])? in
            guard let x = row.features, let y = row.tone else { return nil }
            return (x, y)
        }
        var ridge = OnlineContextualLookLearner()
        for sample in samples {
            guard let context = SceneContext(features: sample.x) else { continue }
            ridge.updateConfirmed(context, recipe: [sample.y[0], 0, sample.y[1], 0, 0, 0])
        }
        let n = Double(samples.count)
        let prior = ridge.predict(scene)
        var tone = [prior[0] * n / (n + 1), prior[2] * n / (n + 1)]

        if samples.count >= 2 {
            let scale = (1..<8).map { axis -> Double in
                let mean = samples.reduce(0.0) { $0 + $1.x[axis] } / n
                let variance = samples.reduce(0.0) { sum, sample in
                    let d = sample.x[axis] - mean
                    return sum + d * d
                } / n
                return max(0.08, sqrt(variance))
            }
            let distances = samples.map { sample in
                (1..<8).reduce(0.0) { sum, axis in
                    let d = (sample.x[axis] - scene.features[axis]) / scale[axis - 1]
                    return sum + d * d
                } / 7
            }
            let neighbours = distances.indices.sorted {
                distances[$0] == distances[$1] ? $0 < $1 : distances[$0] < distances[$1]
            }.prefix(5)
            let nearest = distances[neighbours.first!]
            let rawWeights = neighbours.map { exp(nearest - distances[$0]) }
            let total = rawWeights.reduce(0, +)
            let weights = rawWeights.map { $0 / total }
            let effective = 1 / weights.reduce(0.0) { $0 + $1 * $1 }
            let distance = zip(neighbours, weights).reduce(0.0) {
                $0 + distances[$1.0] * $1.1
            }
            let share = effective / (effective + 1.5) * exp(-0.35 * distance)
            for axis in tone.indices {
                let retrieved = zip(neighbours, weights).reduce(0.0) {
                    $0 + samples[$1.0].y[axis] * $1.1
                }
                tone[axis] = (1 - share) * tone[axis] + share * retrieved
            }
        }

        let colour = topicColourDelta(topic: topic, before: day)
        let locals = rows.compactMap(\.subject)
        var local: SubjectResidual?
        if hasSubjectMask && locals.count >= 2 {
            let count = Double(locals.count)
            local = SubjectResidual(
                subjectEV: locals.reduce(0) { $0 + $1.subjectEV } / count,
                backgroundEV: locals.reduce(0) { $0 + $1.backgroundEV } / count,
                blur: locals.reduce(0) { $0 + $1.blur } / count,
                muteBackground: locals.reduce(0) { $0 + $1.muteBackground } / count
            ).bounded
        }
        return ([tone[0], colour[0], tone[1], colour[1], 0, 0], local)
    }
}
