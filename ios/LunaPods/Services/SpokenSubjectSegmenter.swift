import CoreImage
import CoreML
import CoreVideo
import Foundation

/// One model prediction per spoken selection. This actor has no camera or motor interface.
actor SpokenSubjectSegmenter {
    static let shared = SpokenSubjectSegmenter()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var model: MLModel?

    func locate(_ jpeg: Data, query: SpokenSubjectQuery, compiledModel: URL? = nil) throws -> CGRect {
        try Task.checkCancellation()
        guard let source = CIImage(data: jpeg, options: [.applyOrientationProperty: true]),
              let url = compiledModel ?? Bundle.main.url(forResource: "LunaSpokenSubject", withExtension: "mlmodelc")
        else { throw SpokenSubjectQuery.Issue.model }
        if model == nil { model = try MLModel(contentsOf: url) }
        guard let model else { throw SpokenSubjectQuery.Issue.model }
        let size = 640
        var storage: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, options, &storage) == kCVReturnSuccess,
              let image = storage else { throw SpokenSubjectQuery.Issue.model }
        let scale = min(CGFloat(size) / source.extent.width, CGFloat(size) / source.extent.height)
        let width = source.extent.width * scale, height = source.extent.height * scale
        let dx = (CGFloat(size) - width) / 2, dy = (CGFloat(size) - height) / 2
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: dx - source.extent.minX * scale, ty: dy - source.extent.minY * scale)
        let extent = CGRect(x: 0, y: 0, width: size, height: size)
        let canvas = CIImage(color: CIColor(red: 114.0/255.0, green: 114.0/255.0, blue: 114.0/255.0)).cropped(to: extent)
        context.render(source.transformed(by: transform).composited(over: canvas), to: image,
                       bounds: extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: image)])
        let output = try model.prediction(from: input)
        try Task.checkCancellation()
        let arrays = output.featureNames.compactMap { output.featureValue(for: $0)?.multiArrayValue }
        guard let rows = arrays.first(where: { $0.shape.map(\.intValue) == [1,300,38] }),
              let protos = arrays.first(where: { $0.shape.map(\.intValue) == [1,32,160,160] }),
              rows.dataType == .float32, protos.dataType == .float32
        else { throw SpokenSubjectQuery.Issue.model }
        let row = rows.dataPointer.assumingMemoryBound(to: Float.self)
        let proto = protos.dataPointer.assumingMemoryBound(to: Float.self)
        let rs = rows.strides.map(\.intValue), ps = protos.strides.map(\.intValue)
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw SpokenSubjectQuery.Issue.model }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let bgra = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else {
            throw SpokenSubjectQuery.Issue.model
        }
        let pitch = CVPixelBufferGetBytesPerRow(image)
        var candidates: [SpokenSubjectQuery.Candidate] = []
        for i in 0..<300 {
            let offset = i * rs[1]
            func value(_ j: Int) -> Float { row[offset + j * rs[2]] }
            guard value(4) >= 0.25, value(5) == Float(query.category) else { continue }
            // The end-to-end head returns xyxy in 640-pixel input coordinates.
            let x0 = max(0, min(159, Int(floor(value(0) / 4))))
            let x1 = max(0, min(159, Int(ceil(value(2) / 4)) - 1))
            let y0 = max(0, min(159, Int(floor(value(1) / 4))))
            let y1 = max(0, min(159, Int(ceil(value(3) / 4)) - 1))
            guard x1 >= x0, y1 >= y0 else { continue }
            let weights = (0..<32).map { value(6 + $0) }
            var left = 160, right = -1, top = 160, bottom = -1, count = 0, colourCount = 0
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = y * ps[2] + x * ps[3]
                    var logit: Float = 0
                    for c in 0..<32 { logit += weights[c] * proto[c * ps[1] + p] }
                    guard logit > 0 else { continue }
                    left = min(left,x); right = max(right,x); top = min(top,y); bottom = max(bottom,y)
                    count += 1
                    if let colour = query.colour {
                        let p = (4*y+2)*pitch + (4*x+2)*4
                        if colour.matches(r: Int(bgra[p+2]), g: Int(bgra[p+1]), b: Int(bgra[p])) { colourCount += 1 }
                    }
                }
            }
            guard count >= 6 else { continue }
            let bounds = CGRect(x: (CGFloat(left*4) - dx)/width, y: 1 - (CGFloat((bottom+1)*4) - dy)/height,
                                width: CGFloat((right-left+1)*4)/width, height: CGFloat((bottom-top+1)*4)/height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !bounds.isNull, bounds.width > 0.01, bounds.height > 0.01 else { continue }
            candidates.append(.init(bounds: bounds, colourFraction: Double(colourCount)/Double(count)))
        }
        return try query.select(candidates)
    }
}
