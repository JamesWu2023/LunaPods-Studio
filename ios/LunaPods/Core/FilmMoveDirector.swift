import Foundation

enum FilmMoveDirector {
    enum Issue: LocalizedError {
        case unavailable
        var errorDescription: String? { LP.text("无法把这段运镜可靠地转换成摇摄、俯仰或变焦。试试描述一个连续镜头。", "Could not translate this scene into pan, tilt, or zoom. Describe one continuous move.") }
    }

    static func valid(_ frames: [ClipKeyframe]) -> Bool {
        guard (2...24).contains(frames.count), let first = frames.first, let last = frames.last,
              first.time == 0, first.yaw == 0, first.pitch == 0, (1...12).contains(last.time),
              frames.allSatisfy({ $0.time.isFinite && $0.yaw.isFinite && $0.pitch.isFinite && abs($0.yaw) <= 60 && abs($0.pitch) <= 35 }),
              frames.allSatisfy({ $0.zoom == nil || ($0.zoom!.isFinite && (1...15).contains($0.zoom!)) }),
              frames.allSatisfy({ $0.zoomEasing == nil || $0.zoom != nil }),
              frames.allSatisfy({ $0.zoom == nil }) || frames.allSatisfy({ $0.zoom != nil }),
              frames.contains(where: { max(abs($0.yaw), abs($0.pitch)) >= 1 }) ||
                zip(frames, frames.dropFirst()).contains(where: { abs(($0.1.zoom ?? 0) - ($0.0.zoom ?? 0)) >= 0.05 }) else { return false }
        return zip(frames, frames.dropFirst()).allSatisfy { a, b in
            let dt = b.time - a.time
            let zoomSafe = a.zoom == nil || b.zoom == nil || abs(b.zoom! - a.zoom!) <= dt * 6
            return dt > 0 && max(abs(b.yaw-a.yaw), abs(b.pitch-a.pitch)) <= dt * 45 && zoomSafe
        }
    }

    static func onDevice(_ words: String, previous: [ClipKeyframe]) throws -> [ClipKeyframe]? {
        let direction = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        switch direction {
        case "pan reveal", "horizontal reveal", "横摇揭示", "横摇揭幕":
            return try local("pan right for five seconds", previous: [])
        case "tilt reveal", "vertical reveal", "上仰揭示", "仰摇揭幕":
            return try local("tilt up for five seconds", previous: [])
        case "slow zoom in", "slow zoom-in", "缓慢推焦", "缓慢变焦拉近":
            return try local("zoom from 1x to 2x in six seconds ease in out", previous: [])
        case "slow zoom out", "slow zoom-out", "缓慢变焦拉远":
            return try local("zoom from 2x to 1x in six seconds ease in out", previous: [])
        default: break
        }
        // Only claim instructions whose entire vocabulary is understood. A longer
        // scene description that happens to include "pan right" goes to interpretation.
        let tokens = ["pan right", "pan left", "tilt up", "tilt down", "then", "slower", "slow it down",
                      "smaller", "gentler", "hold", "pause", "last", "final", "for", "the", "in", "seconds", "second",
                      "zoom", "from", "to", "x", "ease in out", "ease-in-out", "ease in", "ease out", "linear",
                      "one", "two", "three", "four", "five", "six", "eight", "ten", "over", "pitch", "tilt", "yaw", "pan",
                      "用", "俯仰", "幅度", "向右摇", "向左摇", "向右", "向左", "向上", "向下", "上仰", "下俯", "然后", "再", "最后",
                      "停住", "停", "慢一点", "小一点", "五", "十", "六", "四", "三", "二", "两", "一", "秒",
                      "变焦", "从", "变到", "放大到", "到", "倍", "线性", "先慢后快", "先快后慢", "慢起慢停"]
        var rest = direction[...]
        while !rest.isEmpty {
            if let first = rest.first, first.isNumber || first.isWhitespace || ",.，。".contains(first) {
                rest.removeFirst()
            } else if let token = tokens.first(where: { rest.hasPrefix($0) }) {
                rest = rest.dropFirst(token.count)
            } else { return nil }
        }
        // A hold, a direction change, or a new path must not be silently discarded
        // by the legacy zoom/retiming helpers when interpreting compound requests.
        let hasZoom = parseZoom(direction) != nil || direction.contains("zoom") || direction.contains("变焦")
        let hasHold = ["hold","pause","停"].contains(where: direction.contains)
        if hasZoom && hasHold { return nil }
        if !previous.isEmpty && ClipDirectionHint.parse(direction) != nil && !["smaller","gentler","小一点"].contains(where: direction.contains) { return nil }
        return try? local(direction, previous: previous)
    }

    static func revise(_ words: String, previous: [ClipKeyframe], history: [String], key: String, provider: CreativeProvider? = .deepseek) async throws -> [ClipKeyframe] {
        if let frames = try onDevice(words, previous: previous) { return frames }
        if let provider, provider == .codex || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await propose(words, key: key, previous: previous, history: history, provider: provider)
        }
        throw Issue.unavailable
    }

    static func local(_ words: String, previous: [ClipKeyframe]) throws -> [ClipKeyframe] {
        var text = words.lowercased()
        for (word, n) in [("十二",12),("ten",10),("十",10),("eight",8),("八",8),("six",6),("六",6),("five",5),("五",5),("four",4),("四",4),("three",3),("三",3),("two",2),("两",2),("二",2),("one",1),("一",1)] { text = text.replacingOccurrences(of: word, with: String(n)) }
        func has(_ phrases: [String]) -> Bool { phrases.contains { text.contains($0) } }
        if let zoomPair = parseZoom(text), let duration = duration(in: text) {
            let easing = parseZoomEasing(text)
            let base: [ClipKeyframe]
            if !previous.isEmpty, valid(previous) {
                let oldDuration = previous.last!.time
                base = previous.map { frame in
                    ClipKeyframe(time: frame.time * duration / oldDuration, yaw: frame.yaw, pitch: frame.pitch)
                }
            } else if let hint = ClipDirectionHint.parse(words) {
                base = [.init(time: 0, yaw: 0, pitch: 0),
                        .init(time: duration, yaw: Double(hint.yaw) * 22, pitch: Double(hint.pitch) * 14)]
            } else {
                base = [.init(time: 0, yaw: 0, pitch: 0), .init(time: duration, yaw: 0, pitch: 0)]
            }
            let plan = base.enumerated().map { index, frame -> ClipKeyframe in
                let t = frame.time / duration
                return ClipKeyframe(time: frame.time, yaw: frame.yaw, pitch: frame.pitch,
                                    zoom: zoomPair.start + (zoomPair.end - zoomPair.start) * easing.value(at: t),
                                    zoomEasing: index == 0 ? easing : nil)
            }
            guard valid(plan) else { throw Issue.unavailable }
            return plan
        }
        guard !has(["环绕","推轨","推近","变焦","绕着","dolly","orbit","zoom","cut to","切到"]) else { throw Issue.unavailable }
        let hold = has(["停","hold","pause","linger"])
        let smaller = has(["小1点","小点","减小","轻1点","less","smaller","gentler"])
        let slower = has(["慢1点","慢点","slower","slow it down"])
        let timePattern = try NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)?\s*(?:秒|seconds?|secs?)"#)
        let numbers = timePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Double? in
            guard let range = Range(match.range, in: text) else { return nil }
            return Double(text[range].prefix { $0.isNumber || $0 == "." })
        }
        let seconds = numbers.first
        if !previous.isEmpty {
            guard valid(previous), let end = previous.last else { throw Issue.unavailable }
            guard hold || smaller || slower || seconds != nil else { throw Issue.unavailable }
            let pitchOnly = has(["仰","俯","pitch","tilt"]), yawOnly = has(["摇","yaw","pan"])
            let tiltScale = smaller && (!yawOnly || pitchOnly) ? 0.72 : 1
            let panScale = smaller && (!pitchOnly || yawOnly) ? 0.72 : 1
            let duration = hold ? end.time : (seconds ?? (slower ? min(12, end.time * 1.3) : end.time))
            let holdSeconds = hold ? (numbers.last ?? 1) : 0
            let within = hold && has(["最后","末尾","last","final"])
            let movingTime = within ? duration - holdSeconds : duration
            guard movingTime >= 0.5 else { throw Issue.unavailable }
            var plan = previous.map { ClipKeyframe(time: $0.time * movingTime / end.time, yaw: $0.yaw * panScale, pitch: $0.pitch * tiltScale, zoom: $0.zoom, zoomEasing: $0.zoomEasing) }
            if hold, let last = plan.last {
                plan.append(.init(time: last.time + holdSeconds, yaw: last.yaw, pitch: last.pitch, zoom: last.zoom))
            }
            guard valid(plan) else { throw Issue.unavailable }; return plan
        }
        guard let hint = ClipDirectionHint.parse(words) else { throw Issue.unavailable }
        let segments = words.replacingOccurrences(of: "，再", with: "|").replacingOccurrences(of: "然后", with: "|")
            .replacingOccurrences(of: "接着", with: "|").replacingOccurrences(of: " then ", with: "|", options: .caseInsensitive)
            .components(separatedBy: "|").compactMap { ClipDirectionHint.parse($0) }
        let yaw = Double(hint.yaw) * 22, pitch = Double(hint.pitch) * 14
        let onlyHoldDuration = hold && numbers.count == 1 && has(["最后","last","final","停","hold","pause"])
        let end = onlyHoldDuration ? 5 : (seconds ?? 5)
        let holdTime = hold ? (numbers.count > 1 || onlyHoldDuration ? numbers.last ?? 1 : 1) : 0
        guard end - holdTime >= 0.5 else { throw Issue.unavailable }
        let span = end - holdTime
        if segments.count > 1 && segments.count < 4 {
            var path = [ClipKeyframe(time: 0, yaw: 0, pitch: 0)]
            let step = span / Double(segments.count)
            for (index, direction) in segments.enumerated() {
                let last = path[path.count-1]
                let next = ClipKeyframe(time: Double(index+1)*step, yaw: last.yaw + Double(direction.yaw)*17,
                                        pitch: last.pitch + Double(direction.pitch)*12)
                path.append(next)
            }
            if hold, let last = path.last { path.append(.init(time: end, yaw: last.yaw, pitch: last.pitch, zoom: last.zoom)) }
            guard valid(path) else { throw Issue.unavailable }; return path
        }
        let p: [ClipKeyframe] = (0...6).map { i in
            let t = Double(i) / 6
            let eased = t*t*(3-2*t)
            return ClipKeyframe(time: t*span, yaw: eased*yaw, pitch: eased*pitch)
        }
        let result = hold ? p + [.init(time: end, yaw: yaw, pitch: pitch, zoom: p.last?.zoom)] : p
        guard valid(result) else { throw Issue.unavailable }; return result
    }

    static func propose(_ words: String, key: String, previous: [ClipKeyframe] = [], history: [String] = [], provider: CreativeProvider = .deepseek) async throws -> [ClipKeyframe] {
        guard let url = Bundle.main.url(forResource: "CameraMoveContract", withExtension: "json"),
              let contract = try JSONSerialization.jsonObject(with: Data(contentsOf:url)) as? [String:Any],
              let instruction = contract["instruction"] as? String, let schema = contract["schema"] as? [String:Any] else { throw Issue.unavailable }
        let existing = previous.prefix(24).map { frame -> [String: Any] in
            var value: [String: Any] = ["time": frame.time, "yaw": frame.yaw, "pitch": frame.pitch]
            if let zoom = frame.zoom { value["zoom"] = zoom }
            if let easing = frame.zoomEasing { value["zoomEasing"] = easing.rawValue }
            return value
        }
        let context: [String: Any] = ["previousPath":existing, "priorDirections":Array(history.suffix(4)).map { String($0.prefix(360)) },
                                      "latestDirection":String(words.prefix(360))]
        let id = try CreativeBaseline.signature(task: "camera_move", provider: provider, context: context)
        if let saved = CreativeBaseline.saved([ClipKeyframe].self, id: id), valid(saved) { return saved }
        let direction = String(decoding: try JSONSerialization.data(withJSONObject: context, options: [.sortedKeys]), as: UTF8.self)
        let data = try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction, text: direction, name: "camera_move", schema: schema)
        struct Frame: Decodable { let time, yaw, pitch: Double; let zoom: Double?; let zoomEasing: ZoomEasing? }
        struct Plan: Decodable { let supported: Bool; let frames: [Frame] }
        guard let plan = try? JSONDecoder().decode(Plan.self, from: data), plan.supported else { throw Issue.unavailable }
        let frames = plan.frames.map { ClipKeyframe(time: $0.time, yaw: $0.yaw, pitch: $0.pitch, zoom: $0.zoom, zoomEasing: $0.zoomEasing) }
        guard valid(frames) else { throw Issue.unavailable }
        CreativeBaseline.remember(frames, id: id)
        return frames
    }

    private static func duration(in text: String) -> Double? {
        let pattern = try? NSRegularExpression(pattern: #"([0-9]+(?:\.[0-9]+)?)\s*(?:秒|seconds?|secs?)"#)
        guard let match = pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Double(text[range])
    }

    private static func parseZoom(_ text: String) -> (start: Double, end: Double)? {
        let pattern = #"(?:from\s*)?([0-9]+(?:\.[0-9]+)?)\s*(?:x|倍)?\s*(?:变到|变成|放大到|放大至|拉近到|到|to)\s*([0-9]+(?:\.[0-9]+)?)\s*(?:x|倍)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r0 = Range(match.range(at: 1), in: text), let r1 = Range(match.range(at: 2), in: text),
              let start = Double(text[r0]), let end = Double(text[r1]),
              (1...15).contains(start), (1...15).contains(end), abs(end - start) >= 0.05 else { return nil }
        return (start, end)
    }

    private static func parseZoomEasing(_ text: String) -> ZoomEasing {
        if ["先快后慢", "快起慢收", "ease out", "ease-out", "easeout"].contains(where: text.contains) { return .easeOut }
        if ["慢起慢停", "慢进慢出", "ease in out", "ease-in-out", "easeinout"].contains(where: text.contains) { return .easeInOut }
        if ["先慢后快", "慢到快", "ease in", "ease-in", "easein"].contains(where: text.contains) { return .easeIn }
        return .linear
    }
}

