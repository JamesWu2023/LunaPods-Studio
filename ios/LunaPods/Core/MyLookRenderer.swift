import CoreImage
import Vision
import ImageIO

/// Used by both the viewfinder and photo export, and by the real-media benchmark.
final class MyLookRenderer {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CIContext(options: [.cacheIntermediates: false])
    private let person = VNGeneratePersonSegmentationRequest()
    init() {
        person.qualityLevel = .fast
        person.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    struct Frame {
        let image: CGImage
        let protectionAvailable: Bool
        let detected: LookScope?
        let meanRGBChange: Double?
        let original: CGImage?
    }
    func render(_ raw: CIImage, scope: LookScope, values: MyLookValues,
                maxEdge: CGFloat, detectScope: Bool = false, subject: CGRect? = nil, singlePerson: Bool = false,
                verifyAgainst previous: MyLookValues? = nil, includeOriginal: Bool = false,
                preparedMask: CIImage? = nil, verifyMask: Bool = false) throws -> Frame {
        let input = scaled(raw, limit: maxEdge)
        let area = input.extent.integral
        var mask: CIImage?
        var detected: LookScope?
        let needsMask = (verifyMask || values.requiresMask || previous?.requiresMask == true) && subject?.isNull != true
        if needsMask || detectScope {
            let analysis = scaled(raw, limit: 448)
            if let thumbnail = context.createCGImage(analysis, from: analysis.extent.integral) {
                let handler = VNImageRequestHandler(cgImage: thumbnail, options: [:])
                if detectScope {
                    let detector = VNDetectFaceRectanglesRequest()
                    if (try? handler.perform([detector])) != nil {
                        let faces = (detector.results ?? []).map { $0.boundingBox }
                        var bodies = [CGRect]()
                        if faces.isEmpty {
                            let people = VNDetectHumanRectanglesRequest()
                            people.upperBodyOnly = false
                            if (try? handler.perform([people])) != nil {
                                bodies = (people.results ?? []).filter { $0.confidence >= 0.45 }.map { $0.boundingBox }
                            }
                        }
                        detected = LookScopeDetector.estimate(faces:faces,bodies:bodies)
                    }
                }
                let isolatedPerson = !singlePerson || subject != nil || Self.onePerson(in: handler)
                if needsMask && isolatedPerson {
                    if (scope.scene == .landscape && !singlePerson) || subject != nil {
                        let request = VNGenerateAttentionBasedSaliencyImageRequest()
                        var subjectHandler: VNImageRequestHandler? = handler
                        if let subject {
                            let rect = CGRect(x:subject.minX*analysis.extent.width,y:subject.minY*analysis.extent.height,
                                              width:subject.width*analysis.extent.width,height:subject.height*analysis.extent.height)
                                .intersection(analysis.extent).integral
                            subjectHandler = rect.width >= 4 && rect.height >= 4
                                ? context.createCGImage(analysis,from:rect).map { VNImageRequestHandler(cgImage:$0,options:[:]) } : nil
                        }
                        if let subjectHandler, (try? subjectHandler.perform([request])) != nil, let saliency = request.results?.first,
                           let objects = saliency.salientObjects, !objects.isEmpty {
                            mask = fit(saliency.pixelBuffer, in: area)
                        }
                    } else if (try? handler.perform([person])) != nil, let result = person.results?.first {
                        let plane = CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
                        let average = plane.applyingFilter("CIAreaAverage",parameters:[kCIInputExtentKey:CIVector(cgRect:plane.extent)])
                        var sample = [UInt8](repeating:0,count:4)
                        sample.withUnsafeMutableBytes { context.render(average,toBitmap:$0.baseAddress!,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),format:.RGBA8,colorSpace:nil) }
                        if sample[0] >= 2 { mask = fit(result.pixelBuffer, in: area) }
                    }
                }
            }
        }
        if let subject, let full = mask {
            let roi = CGRect(x:area.minX + subject.minX*area.width, y:area.minY + subject.minY*area.height,
                             width:subject.width*area.width, height:subject.height*area.height).intersection(area)
            let black = CIImage(color:.black).cropped(to:area)
            let window = CIImage(color:.white).cropped(to:roi).composited(over:black)
                .applyingGaussianBlur(sigma:max(1,min(roi.width,roi.height)*0.025)).cropped(to:area)
            // The saliency image came from an explicit crop. Place it back in the selected rectangle.
            let local = full.transformed(by:CGAffineTransform(scaleX:subject.width,y:subject.height))
                .transformed(by:CGAffineTransform(translationX:roi.minX,y:roi.minY)).composited(over:black)
            mask = local.applyingFilter("CIMultiplyCompositing",parameters:[kCIInputBackgroundImageKey:window]).cropped(to:area)
        }
        if let preparedMask {
            mask = preparedMask.transformed(by: CGAffineTransform(scaleX: area.width, y: area.height))
                .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY))
                .clampedToExtent()
                .applyingGaussianBlur(sigma: max(0.5, min(area.width, area.height) * 0.0015))
                .cropped(to: area)
        }
        let result = graded(input, area: area, mask: mask, values: values)
        guard let rendered = context.createCGImage(result,from:area,format:.RGBA8,colorSpace:Self.space,deferred:false) else {
            throw CocoaError(.coderInvalidValue)
        }
        let difference = previous.map {
            meanRGBDifference(result, graded(input, area: area, mask: mask, values: $0), area: area)
        }
        let original = includeOriginal ? context.createCGImage(input, from: area, format: .RGBA8, colorSpace: Self.space, deferred: false) : nil
        return Frame(image: rendered, protectionAvailable: mask != nil, detected: detected, meanRGBChange: difference, original: original)
    }


    private static let protectedTone = CIColorKernel(source: """
        kernel vec4 lunaTone(__sample px, float contrast, float saturation, float warmth,
                             float toe, float pivot, float shoulder) {
            vec3 raw = px.rgb;
            float y = clamp(dot(raw, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            float luma = y < 0.0031308 ? y * 12.92 : 1.055 * pow(y, 0.416666667) - 0.055;
            float x = luma;
            float slope = clamp(contrast * 2.65, -0.85, 0.85);
            if (luma < pivot && luma > toe) {
                float span = pivot - toe;
                float t = (luma - toe) / span;
                x -= slope * span * t * t * (1.0 - t);
            } else if (luma >= pivot && luma < shoulder) {
                float span = shoulder - pivot;
                float t = (luma - pivot) / span;
                x += slope * span * t * (1.0 - t) * (1.0 - t);
            }
            float weight = smoothstep(toe, pivot, luma) * (1.0 - smoothstep(pivot, shoulder, luma));
            float newY = x < 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4);
            vec3 chroma = (raw - vec3(y)) * (1.0 + saturation * weight);
            chroma += warmth * weight * vec3(1.0, -0.24, -1.0);
            float gain = 1.0;
            float positive = max(chroma.r, max(chroma.g, chroma.b));
            float negative = min(chroma.r, min(chroma.g, chroma.b));
            if (positive > 0.0001) gain = min(gain, (1.0 - newY) / positive);
            if (negative < -0.0001) gain = min(gain, newY / (-negative));
            return vec4(vec3(newY) + chroma * clamp(gain, 0.0, 1.0), px.a);
        }
        """)

    func automaticToneShape(_ input: CIImage) -> PreviewToneShape {
        .automatic(luminance: sampleLuminance(input))
    }

    func sceneLight(_ input: CIImage) -> LookLight? { LookLight.classify(sampleLuminance(input)) }

    private func sampleLuminance(_ input: CIImage) -> [Double] {
        let bounds = CGRect(x: 0, y: 0, width: 24, height: 16)
        let area = input.extent
        guard area.width > 0, area.height > 0 else { return [] }
        let transform = CGAffineTransform(translationX: -area.minX, y: -area.minY)
            .concatenating(CGAffineTransform(scaleX: bounds.width / area.width, y: bounds.height / area.height))
        var bytes = [UInt8](repeating: 0, count: 24 * 16 * 4)
        bytes.withUnsafeMutableBytes {
            context.render(input.transformed(by: transform), toBitmap: $0.baseAddress!, rowBytes: 24 * 4,
                           bounds: bounds, format: .RGBA8, colorSpace: Self.space)
        }
        return stride(from: 0, to: bytes.count, by: 4).map { i in
            (Double(bytes[i]) * 0.2126 + Double(bytes[i + 1]) * 0.7152 + Double(bytes[i + 2]) * 0.0722) / 255
        }
    }

    private func graded(_ input: CIImage, area: CGRect, mask: CIImage?, values: MyLookValues) -> CIImage {
        let amount = values.strength
        guard amount > 0 else { return input }
        let detail = values.detail ?? LiveLookDetail()
        var result = input
        if values.brightness != 0 {
            result = result.applyingFilter("CIExposureAdjust", parameters:[kCIInputEVKey:values.brightness * amount])
        }
        if detail.contrast != 0 || values.colour != 0 || values.warmth != 0 {
            let shape = detail.toneShape ?? .automatic(luminance: [])
            result = Self.protectedTone?.apply(extent: area, arguments: [
                result, detail.contrast * amount, values.colour * amount * 0.65, values.warmth * amount * 0.06,
                shape.shadows, shape.pivot, shape.highlights
            ]) ?? result.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + amount * detail.contrast, kCIInputSaturationKey: 1 + values.colour * amount * 0.65
            ])
        }
        if values.fade > 0 {
            let toe = CGFloat(0.15 * values.fade * amount)
            let curve = CIVector(x:toe,y:1-toe,z:0,w:0)
            result = result.applyingFilter("CIColorPolynomial", parameters:[
                "inputRedCoefficients":curve, "inputGreenCoefficients":curve, "inputBlueCoefficients":curve
            ])
        }
        if let mask {
            var background = result
            if let ev = detail.backgroundEV, ev != 0 {
                background = background.applyingFilter("CIExposureAdjust", parameters:[kCIInputEVKey:ev*amount])
            }
            if values.muteBackground > 0 {
                background = background.applyingFilter("CIColorControls", parameters:[kCIInputSaturationKey:1-values.muteBackground*amount])
            }
            if detail.blur > 0 {
                let radius = min(area.width,area.height)*0.022*amount*detail.blur
                background = background.clampedToExtent().applyingGaussianBlur(sigma:radius).cropped(to:area)
            }
            let foreground = detail.subjectEV == 0 ? result : result.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:detail.subjectEV*amount])
            result = foreground.applyingFilter("CIBlendWithMask", parameters:[kCIInputBackgroundImageKey:background,kCIInputMaskImageKey:mask])
        }
        return result
    }

    private func meanRGBDifference(_ first: CIImage, _ second: CIImage, area: CGRect) -> Double {
        let width = 40, height = 24
        let bounds = CGRect(x:0,y:0,width:width,height:height)
        let transform = CGAffineTransform(translationX:-area.minX,y:-area.minY)
            .concatenating(CGAffineTransform(scaleX:CGFloat(width)/area.width,y:CGFloat(height)/area.height))
        func pixels(_ image: CIImage) -> [UInt8] {
            var result = [UInt8](repeating:0,count:width*height*4)
            result.withUnsafeMutableBytes {
                context.render(image.transformed(by:transform),toBitmap:$0.baseAddress!,rowBytes:width*4,
                               bounds:bounds,format:.RGBA8,colorSpace:Self.space)
            }
            return result
        }
        let a = pixels(first), b = pixels(second)
        var distance = 0
        for offset in stride(from:0,to:a.count,by:4) {
            distance += abs(Int(a[offset])-Int(b[offset]))
            distance += abs(Int(a[offset+1])-Int(b[offset+1]))
            distance += abs(Int(a[offset+2])-Int(b[offset+2]))
        }
        return Double(distance)/Double(width*height*3)
    }

    private static func onePerson(in handler: VNImageRequestHandler) -> Bool {
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        guard (try? handler.perform([faces, people])) != nil else { return false }
        let visibleFaces = (faces.results ?? []).filter { $0.confidence >= 0.45 }.count
        let visiblePeople = (people.results ?? []).filter { $0.confidence >= 0.45 }.count
        return max(visibleFaces, visiblePeople) == 1
    }

    private func scaled(_ source: CIImage, limit: CGFloat) -> CIImage {
        let rect = source.extent
        let factor = min(1,limit/max(rect.width,rect.height))
        return source.transformed(by:CGAffineTransform(translationX:-rect.minX,y:-rect.minY))
            .transformed(by:CGAffineTransform(scaleX:factor,y:factor))
    }
    private func fit(_ pixels: CVPixelBuffer, in bounds: CGRect) -> CIImage {
        let image = CIImage(cvPixelBuffer:pixels,options:[.colorSpace:NSNull()])
        return image.transformed(by:CGAffineTransform(scaleX:bounds.width/image.extent.width,y:bounds.height/image.extent.height)).cropped(to:bounds)
    }
}
