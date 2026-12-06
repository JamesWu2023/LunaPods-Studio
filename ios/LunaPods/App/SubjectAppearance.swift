import CoreImage
import Vision

@available(iOS 17.4, *)
actor SubjectAppearance {
    enum Verdict { case recorded, continuous, partial, match, different, unavailable }
    private struct View {
        let feature: VNFeaturePrintObservation
        let layout: SubjectSignature
    }
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let rgb = CGColorSpaceCreateDeviceRGB()
    private var gallery: [View] = []
    private var lastReliable: (view: View, time: Double, box: CGRect)?
    private var cleanTransitions = 0
    private var lastVisible: (signature: SubjectSignature, box: CGRect, time: Double)?
    private var initialPerson: CGRect?

    private var person: PersonIdentity?
    private var personEnrollmentAttempts = 0
    private var personEnrollmentClosed = false
    private let detectPeople: (@Sendable (CIImage) -> [CGRect])?
    private let unitFrame = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(detectPeople: (@Sendable (CIImage) -> [CGRect])? = nil) {
        self.detectPeople = detectPeople
    }

    private func project(_ relative: CGRect, into outer: CGRect) -> CGRect {
        CGRect(x: outer.minX + relative.minX * outer.width, y: outer.minY + relative.minY * outer.height,
               width: relative.width * outer.width, height: relative.height * outer.height).intersection(unitFrame)
    }

    private func bodies(_ image: CIImage, inside region: CGRect) -> [CGRect] {
        guard let patch = crop(image, region) else { return [] }
        return people(in: patch).map { project($0, into: region) }
    }

    private func enrollPerson(in image: CIImage, box: CGRect, patch: CIImage) {
        guard person == nil, !personEnrollmentClosed, personEnrollmentAttempts < 5,
              !Task.isCancelled else { return }
        personEnrollmentAttempts += 1
        let nearby = box.insetBy(dx: -box.width * 1.65, dy: -box.height * 0.95).intersection(unitFrame)
        let all = people(in: image)
        let ranked = (all + bodies(image, inside: nearby))
            .map { (body: $0, overlap: ZoomIdentity.intersection($0, box)) }
            .sorted { $0.overlap > $1.overlap }
        guard let best = ranked.first, best.overlap >= 0.35,
              !ranked.dropFirst().contains(where: {
                  ZoomIdentity.intersection($0.body, best.body) < 0.65 && best.overlap - $0.overlap < 0.10
              }),
              let seed = PersonIdentity.embedding(patch) else { return }
        let body = best.body
        let relative = CGRect(x: (box.minX - body.minX) / body.width, y: (box.minY - body.minY) / body.height,
                              width: box.width / body.width, height: box.height / body.height)
        let competing = all.filter { ZoomIdentity.intersection($0, body) < 0.10 }.prefix(6)
        let negatives = competing.compactMap { region -> [Float]? in
            guard let patch = crop(image, project(relative, into: region)) else { return nil }
            return PersonIdentity.embedding(patch)
        }
        guard !Task.isCancelled else { return }
        initialPerson = relative
        person = PersonIdentity(seed: seed, others: negatives)
    }

    private func locatePerson(_ identity: PersonIdentity, template: CGRect, image: CIImage) -> CGRect? {
        var ranked: [(box: CGRect, score: Float)] = []
        var seen: [CGRect] = []
        func evaluate(_ bodies: [CGRect]) {
            for body in bodies {
                guard !Task.isCancelled else { return }
                let candidate = project(template, into: body)
                if seen.contains(where: { ZoomIdentity.intersection($0, candidate) >= 0.80 }) { continue }
                seen.append(candidate)
                guard let patch = crop(image, candidate), let embedding = PersonIdentity.embedding(patch) else { continue }
                ranked.append((candidate, identity.score(embedding)))
            }
        }
        evaluate(people(in: image))
        // A person can leave one edge and enter at the opposite edge, much smaller.
        // Overlapping windows also give Vision another view of people missed at full scale.
        if (ranked.map { $0.score }.max() ?? 0) < PersonIdentity.minimumSimilarity {
            for y: CGFloat in [0, 0.40] {
                for x: CGFloat in [0, 0.40] {
                    guard !Task.isCancelled else { return nil }
                    evaluate(bodies(image, inside: CGRect(x: x, y: y, width: 0.60, height: 0.60)))
                }
            }
        }
        ranked.sort { $0.score > $1.score }
        guard let best = ranked.first, best.score >= PersonIdentity.minimumSimilarity else { return nil }
        let rival = ranked.dropFirst().first { ZoomIdentity.intersection(best.box, $0.box) < 0.35 }
        if let rival, best.score - rival.score < 0.10 { return nil }
        return best.box
    }

    // Used by the footage regression to distinguish missing enrollment from a rejected match.
    func hasPersonMemory() -> Bool { person != nil }

    func verifiesPersonReturn(_ pixels: CVPixelBuffer, box: CGRect) -> Bool {
        guard let person, let template = initialPerson, !Task.isCancelled else { return false }
        let image = CIImage(cvPixelBuffer: pixels)
        guard let patch = crop(image, box), let embedding = PersonIdentity.embedding(patch),
              person.score(embedding) >= PersonIdentity.minimumSimilarity,
              let located = locatePerson(person, template: template, image: image) else { return false }
        return ZoomIdentity.intersection(box, located) >= 0.40
    }

    private func people(in image: CIImage) -> [CGRect] {
        if let detectPeople { return detectPeople(image) }
        let scale = min(1, 896 / max(image.extent.width, image.extent.height))
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        do {
            try VNImageRequestHandler(ciImage: image.transformed(by: .init(scaleX: scale, y: scale)), options: [:]).perform([request])
            return (request.results ?? []).map { $0.boundingBox }
        } catch { return [] }
    }

    func freeze() {
        personEnrollmentClosed = true
        lastReliable = nil; lastVisible = nil; cleanTransitions = 0
    }

    private var variation: Float = 0.22
    private var gate: Float { min(0.72, max(0.38, variation * 1.7)) }

    private func crop(_ image: CIImage, _ box: CGRect) -> CIImage? {
        let roi = VNImageRectForNormalizedRect(box, Int(image.extent.width), Int(image.extent.height)).intersection(image.extent)
        guard roi.width >= 16, roi.height >= 16 else { return nil }
        return image.cropped(to: roi).transformed(by: CGAffineTransform(translationX: -roi.minX, y: -roi.minY))
    }

    private func layout(_ patch: CIImage) -> SubjectSignature? {
        let n = SubjectSignature.side
        let size = CGFloat(n)
        let thumb = patch.transformed(by: CGAffineTransform(scaleX: size/patch.extent.width, y: size/patch.extent.height))
        var pixels = [UInt8](repeating: 0, count: n*n*4)
        pixels.withUnsafeMutableBytes { bytes in
            context.render(thumb, toBitmap: bytes.baseAddress!, rowBytes: n*4, bounds: CGRect(x:0,y:0,width:size,height:size), format:.RGBA8, colorSpace:rgb)
        }
        return SubjectSignature(rgba: pixels)
    }

    private func feature(_ patch: CIImage, _ signature: SubjectSignature) throws -> View? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(ciImage: patch, options: [:]).perform([request])
        guard let result = request.results?.first as? VNFeaturePrintObservation else { return nil }
        return View(feature:result, layout:signature)
    }

    private func score(_ a: View, _ b: View) throws -> Float {
        var deep: Float = 0
        try a.feature.computeDistance(&deep, to:b.feature)
        // Both whole-object evidence and spatial appearance must agree with the same view.
        return max(deep / gate, Float(a.layout.distance(to:b.layout)) / 0.135)
    }

    private func nearest(_ sample: View) throws -> Float {
        try gallery.map { try score(sample,$0) }.min() ?? .infinity
    }

    func locate(_ pixels: CVPixelBuffer, near previous: CGRect?) -> CGRect? {
        guard !gallery.isEmpty, !Task.isCancelled else { return nil }
        let image = CIImage(cvPixelBuffer:pixels)
        if let person, let template = initialPerson { return locatePerson(person, template: template, image: image) }
        let scale = min(1,512/max(image.extent.width,image.extent.height))
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        do {
            try? VNImageRequestHandler(ciImage:image.transformed(by:.init(scaleX:scale,y:scale)),options:[:]).perform([request])
            var regions = (request.results?.first?.salientObjects ?? []).prefix(4).map { $0.boundingBox }
            if let previous {
                regions.append(previous)
                // Saliency can pick the whole group instead of a small, moving subject.
                // Search around the last box; every candidate still needs an identity match.
                for (dx,dy) in [(-0.45,0.0),(0.45,0.0),(0.0,-0.4),(0.0,0.4)] {
                    regions.append(previous.offsetBy(dx:previous.width*CGFloat(dx),dy:previous.height*CGFloat(dy)))
                }
            }
            // Rank the best scale of each distinct proposal before running expensive Vision requests.
            var shortlist: [(CGRect, CIImage, SubjectSignature, Double)] = []
            let unit = CGRect(x:0,y:0,width:1,height:1)
            for region in regions {
                var best: (CGRect, CIImage, SubjectSignature, Double)?
                for factor: CGFloat in [0.78,1,1.25] {
                    try Task.checkCancellation()
                    let roi = region.insetBy(dx:region.width*(1-factor)/2,dy:region.height*(1-factor)/2).intersection(unit)
                    guard let patch = crop(image,roi), let sig = layout(patch),
                          let distance = gallery.map({sig.distance(to:$0.layout)}).min() else { continue }
                    if distance <= 0.17, distance < (best?.3 ?? .infinity) { best = (roi,patch,sig,distance) }
                }
                if let best { shortlist.append(best) }
            }
            var ranked: [(CGRect,Float)] = []
            for (rect,patch,sig,_) in shortlist.sorted(by:{$0.3 < $1.3}).prefix(7) {
                try Task.checkCancellation()
                if let view = try feature(patch,sig) { ranked.append((rect,try nearest(view))) }
            }
            ranked.sort { $0.1 < $1.1 }
            guard let best = ranked.first, best.1 <= 0.87 else { return nil }
            for other in ranked.dropFirst() where other.1-best.1 < 0.22 {
                let overlap = best.0.intersection(other.0)
                let area = overlap.isNull ? 0 : overlap.width*overlap.height
                let union = best.0.width*best.0.height + other.0.width*other.0.height-area
                if area < 0.4*union { return nil }
            }
            return best.0
        } catch { return nil }
    }

    func verifiesTracklet(_ pixels: CVPixelBuffer, box: CGRect, allowPartial: Bool) -> Bool {
        guard !Task.isCancelled, !gallery.isEmpty,
              let patch = crop(CIImage(cvPixelBuffer: pixels), box), let signature = layout(patch) else { return false }
        if allowPartial && matchesVisiblePatches(signature) { return true }
        do {
            guard let view = try feature(patch, signature) else { return false }
            return try nearest(view) <= 0.87
        } catch { return false }
    }

    private func matchesVisiblePatches(_ signature: SubjectSignature) -> Bool {
        gallery.contains { view in
            let support = signature.patches.evidence(against: view.layout.patches)
            return support.count >= 6 && support.partial
        }
    }

    func compare(_ pixels: CVPixelBuffer, box: CGRect, at time: Double, returning: Bool) -> Verdict {
        guard !Task.isCancelled else { return .unavailable }
        if returning { personEnrollmentClosed = true }
        do {
            let image = CIImage(cvPixelBuffer: pixels)
            guard let patch = crop(image, box) else { return .unavailable }
            if returning, let person {
                guard let embedding = PersonIdentity.embedding(patch) else { return .unavailable }
                return person.score(embedding) >= PersonIdentity.minimumSimilarity ? .match : .different
            }
            guard let sig = layout(patch), let view = try feature(patch, sig) else { return .unavailable }
            if gallery.isEmpty {
                guard !returning else { return .unavailable }
                enrollPerson(in: image, box: box, patch: patch)
                gallery = [view]; lastReliable = (view,time,box); lastVisible = (sig,box,time); return .recorded
            }
            let distance = try nearest(view)
            if returning { return distance <= 0.87 ? .match : .different }
            var adjacent = false
            if let prior = lastVisible, time > prior.time, time-prior.time < 0.85 {
                let dx = abs(box.midX-prior.box.midX), dy = abs(box.midY-prior.box.midY)
                let dw = min(box.width,prior.box.width)/max(box.width,prior.box.width)
                let dh = min(box.height,prior.box.height)/max(box.height,prior.box.height)
                let stableBox = dx < max(0.025,prior.box.width*0.85) && dy < max(0.025,prior.box.height*0.65) && min(dw,dh)>0.72
                let anchored = gallery.contains { sig.coreColourChange(from:$0.layout) <= 0.20 }
                adjacent = stableBox && anchored && sig.coreColourChange(from:prior.signature) <= 0.13
                if !adjacent, SubjectTracklet.isAdjacent(box, to: prior.box, elapsed: time-prior.time),
                   matchesVisiblePatches(sig) {
                    lastVisible = (sig,box,time); cleanTransitions = 0
                    return .continuous
                }
            }
            var continuous = false
            var partial = false
            if let last = lastReliable, time > last.time, time-last.time < 1.3,
               hypot(box.midX-last.box.midX,box.midY-last.box.midY) < max(0.10, min(box.width,last.box.width)),
               min(box.width,last.box.width) > 0.56*max(box.width,last.box.width),
               min(box.height,last.box.height) > 0.56*max(box.height,last.box.height) {
                let support = view.layout.patches.evidence(against:last.view.layout.patches)
                if support.full { continuous = try score(view,last.view) <= 1.22 }
                partial = support.partial && !support.full
            }
            if adjacent && (!continuous || distance > 1) {
                // Continuity can preserve an existing tracklet, but cannot certify a returning ID
                // or train the long-term gallery. A frame after freeze() must pass strict matching.
                lastVisible = (sig,box,time); cleanTransitions = 0
                return .continuous
            }
            guard distance.isFinite, distance <= 1 || (continuous && distance < 1.20) else {
                cleanTransitions = 0
                return partial ? .partial : .different
            }
            if !continuous && partial && distance > 0.65 { cleanTransitions = 0; return .partial }
            lastVisible = (sig,box,time)
            cleanTransitions = continuous ? cleanTransitions + 1 : 0
            if person == nil, !personEnrollmentClosed, personEnrollmentAttempts < 5,
               continuous, cleanTransitions >= 2, distance <= 0.80, try score(view, gallery[0]) <= 0.80 {
                enrollPerson(in: image, box: box, patch: patch)
            }
            if continuous || distance <= 0.80 { lastReliable = (view,time,box) }
            if cleanTransitions >= 2 && distance > 0.26 {
                cleanTransitions = 0
                var deep = Float.infinity
                for entry in gallery {
                    var d: Float = 0
                    try view.feature.computeDistance(&d,to:entry.feature)
                    deep = min(deep,d)
                }
                if person != nil, let embedding = PersonIdentity.embedding(patch) { person?.learnConfirmed(embedding) }
                variation = 0.85*variation + 0.15*deep
                gallery.append(view)
                if gallery.count > 6 {
                    // Retain the initial view. Evict the most redundant of the other views.
                    var remove = 1, closest = Float.infinity
                    for i in 1..<gallery.count {
                        for j in gallery.indices where i != j {
                            let d = try score(gallery[i],gallery[j])
                            if d < closest { closest = d; remove = i }
                        }
                    }
                    gallery.remove(at:remove)
                }
            }
            return .recorded
        } catch { return .unavailable }
    }
}
