import Foundation

@main enum OnlineAlgorithmTests {
    static func main() throws {
        let black = SceneContext(rgba: [0, 0, 0, 255])!
        precondition(black.features == [1, 0, 0, 0, 0, 0, 0, 0])
        let recipe = [0.4, -0.2, 0.15, 0.1, -0.08, 0.11]
        var learner = OnlineContextualLookLearner()
        precondition(learner.updateConfirmed(black, recipe: recipe))
        let expected = 0.4 / (3.2 + 0.35)
        precondition(abs(learner.predict(black)[0] - expected) < 1e-12)
        for _ in 0..<500 { learner.updateConfirmed(black, recipe: recipe) }
        precondition(abs(learner.predict(black)[0] - 0.4) < 0.01)
        var nudged = learner
        learner.updateConfirmed(black, recipe: recipe)
        nudged.updatePairwiseTweak(black, proposed: Array(repeating: 0, count: 6), edited: recipe)
        precondition(nudged.predict(black)[0] > learner.predict(black)[0])
        let data = try JSONEncoder().encode(nudged)
        let restored = try JSONDecoder().decode(OnlineContextualLookLearner.self, from: data)
        precondition(restored.predict(black) == nudged.predict(black))
        let neutral = OnlineLookCube.data(Array(repeating: 0, count: 6))!
        precondition(neutral.count == 17 * 17 * 17 * 16)
        let rgba = neutral.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(8)) }
        precondition(rgba == [0, 0, 0, 1, 0.0625, 0, 0, 1])

        var estimator = GimbalGainEstimator(), phi = 0.0
        for _ in 0..<120 {
            phi += 0.04 / 0.18 * (10 - phi)
            estimator.observe(command: 10, yawRate: 1.48 * phi, inlierRatio: 1, dt: 0.04, safelyInsideLimits: true)
        }
        precondition(abs(estimator.calibratedGain! - 1.48) < 0.01)
        let gain = estimator.gain
        estimator.observe(command: 21, yawRate: 50, inlierRatio: 1, dt: 0.04, safelyInsideLimits: true)
        estimator.observe(command: 10, yawRate: 50, inlierRatio: 0.4, dt: 0.04, safelyInsideLimits: true)
        precondition(estimator.gain == gain)
        for _ in 0..<100 {
            estimator.observe(command: 10, yawRate: 55, inlierRatio: 1, dt: 0.04, safelyInsideLimits: true)
        }
        precondition(estimator.gain == 2.20)

        // Multiscale c3, topic-isolated retrieval, shrunk colour delta & subject-residual checks
        let sampleRGBA: [UInt8] = [28, 30, 34, 255]
        let flat = Array(repeating: sampleRGBA, count: 64 * 64).flatMap { $0 }
        let coarse = SceneContext(rgba: flat, c3: true)!
        let pixel = SceneContext(rgba: sampleRGBA)!
        for (actual, expected) in zip(coarse.features, pixel.features) {
            precondition(abs(actual - expected) < 1e-12)
        }
        precondition(SceneContext(rgba: [28, 30, 34, 255], c3: true) == nil)

        var model = MultiscaleTopicLookLearner()
        let local = SubjectResidual(subjectEV: 0.4, backgroundEV: -0.2)
        precondition(model.record(coarse, topic: "Pets", day: 10,
                                  tone: [0.4, 0.1], colour: [0.6, -0.4], subject: local))
        for _ in 0..<10 {
            precondition(!model.record(coarse, topic: "Pets", day: 10,
                                       tone: [0.4, 0.1], colour: [0.6, -0.4], subject: local))
        }
        precondition(model.predict(coarse, topic: "Pets", before: 11, hasSubjectMask: true) == nil)
        precondition(model.record(coarse, topic: "Pets", day: 11,
                                  tone: [0, 0], colour: [0, 0], subject: local))

        let masked = model.predict(coarse, topic: "Pets", before: 12, hasSubjectMask: true)!
        precondition(abs(masked.global[1] - 0.1) < 1e-12)
        precondition(abs(masked.global[3] + 0.4 / 6) < 1e-12)
        precondition(masked.subject == local)
        precondition(model.predict(coarse, topic: "Pets", before: 12, hasSubjectMask: false)?.subject == nil)

        let undo = model
        precondition(model.record(coarse, topic: "Architecture", day: 10,
                                  tone: [-0.8, 0.2], colour: [-0.8, 0.8]))
        precondition(model.predict(coarse, topic: "Pets", before: 12, hasSubjectMask: true)?.global
                     == masked.global)
        precondition(model.record(coarse, topic: "Pets", day: 12, subject: SubjectResidual()))
        precondition(model.predict(coarse, topic: "Pets", before: 13, hasSubjectMask: true)?.subject == nil)
        let restoredTopicModel = try JSONDecoder().decode(
            MultiscaleTopicLookLearner.self, from: JSONEncoder().encode(undo)
        )
        precondition(restoredTopicModel.predict(coarse, topic: "Pets", before: 13, hasSubjectMask: true)?.subject == local)
        precondition(restoredTopicModel.topicColourDelta(topic: "Unknown", before: 13) == [0, 0])
    }
}
