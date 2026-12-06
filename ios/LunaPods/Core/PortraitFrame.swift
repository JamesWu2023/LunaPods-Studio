import CoreImage
import ImageIO
import Vision

enum PortraitError: Error { case noPerson, choosePerson, identity, mask, verification, frame }

struct PortraitGrade: Equatable {
    var backgroundEV = 0.0
    var saturation = 1.0
    var blur = 0.0 // radius as a fraction of the shorter edge
    var faceEV = 0.0
    var inset = 0.0
}

struct PortraitMetrics {
    var face = 0.0, background = 0.0, colour = 0.0, texture = 0.0, faceTexture = 0.0
    var highlights = 0.0
}

struct PortraitFrame {
    let image: CIImage
    let mask: CIImage
    let face: CGRect // bottom-left normalised coordinates
    let stats: PortraitMetrics
    let appearance: [Double]
    static let colourSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.cacheIntermediates: false])

    private static let rowsStartAtTop: Bool = {
        let lower = CIImage(color:.black).cropped(to:CGRect(x:0,y:0,width:1,height:2))
        let upper = CIImage(color:.white).cropped(to:CGRect(x:0,y:1,width:1,height:1))
        var bytes = [UInt8](repeating:0,count:8)
        bytes.withUnsafeMutableBytes { context.render(upper.composited(over:lower),toBitmap:$0.baseAddress!,rowBytes:4,
            bounds:lower.extent,format:.RGBA8,colorSpace:colourSpace) }
        return bytes[0] > 128
    }()

    static func image(_ bytes: Data) throws -> CIImage {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:3072] as CFDictionary) else { throw PortraitError.frame }
        return CIImage(cgImage: cg)
    }

    static func selected(_ faces: [CGRect], hint: CGRect?, side: String?) throws -> CGRect {
        guard !faces.isEmpty else { throw PortraitError.noPerson }
        if let hint {
            let center = CGPoint(x: hint.midX,y: hint.midY)
            let candidates = faces.filter { f in
                hint.contains(CGPoint(x:f.midX,y:f.midY)) || f.insetBy(dx:-0.025,dy:-0.025).contains(center)
            }
            guard candidates.count == 1 else { throw PortraitError.choosePerson }
            return candidates[0]
        }
        if faces.count == 1 { return faces[0] }
        let ordered = faces.sorted { $0.midX < $1.midX }
        if side == "left", ordered[1].midX-ordered[0].midX > 0.07 { return ordered[0] }
        if side == "right", ordered.last!.midX-ordered[ordered.count-2].midX > 0.07 { return ordered.last! }
        throw PortraitError.choosePerson
    }

    private static func diagnostic(_ message: @autoclosure () -> String) {
        #if PORTRAIT_DIAGNOSTICS
        FileHandle.standardError.write(Data(("Portrait: "+message()+"\n").utf8))
        #endif
    }

    static func analyse(_ bytes: Data, hint: CGRect?, side: String?, previous: PortraitFrame? = nil) throws -> PortraitFrame {
        let image = try image(bytes)
        let scale = min(1, 896 / max(image.extent.width,image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX:scale,y:scale))
        guard let cg = context.createCGImage(small, from:small.extent.integral) else { throw PortraitError.frame }
        let handler = VNImageRequestHandler(cgImage:cg, options:[:])
        let detect = VNDetectFaceRectanglesRequest()
        try handler.perform([detect])
        let faces = (detect.results ?? []).map(\.boundingBox).filter { $0.width > 0.029 && $0.height > 0.029 }
        let face = try selected(faces, hint:hint, side:side)
        diagnostic("faces \(faces.count), selected \(face)")
        let ext = image.extent
        func projected(_ buffer: CVPixelBuffer, into rect: CGRect) -> CIImage {
            let plane = CIImage(cvPixelBuffer:buffer,options:[.colorSpace:NSNull()])
            let layer = plane.transformed(by:CGAffineTransform(scaleX:rect.width/plane.extent.width,y:rect.height/plane.extent.height))
                .transformed(by:CGAffineTransform(translationX:rect.minX,y:rect.minY))
            return layer.composited(over:CIImage(color:.black).cropped(to:ext)).cropped(to:ext)
        }
        var verified: (CIImage,PortraitMetrics,[Double])?
        func accept(_ matte: CIImage) throws {
            let (metrics,signature) = try measure(image,mask:matte,face:face,bounds:ext)
            verified = (matte,metrics,signature)
        }
        if #available(iOS 17, macOS 14, *) {
            do {
                let instance = try subjectInstance(VNGenerateForegroundInstanceMaskRequest(),handler:handler,face:face,others:faces.filter { $0 != face })
                try accept(projected(instance,into:ext))
            } catch { diagnostic("instance mask unavailable: \(error)") }
        }
        if verified == nil {
            // When the foreground model groups people, isolate a clearly separated person
            // before running person segmentation. Reject overlapping faces.
            var left: CGFloat = 0, right: CGFloat = 1
            for other in faces where other != face {
                let gap = 0.30*max(face.width,other.width)
                if other.maxX+gap < face.minX { left = max(left,(other.maxX+face.minX)/2) }
                else if other.minX-gap > face.maxX { right = min(right,(other.minX+face.maxX)/2) }
                else { throw PortraitError.mask }
            }
            let part = CGRect(x:left*ext.width,y:0,width:(right-left)*ext.width,height:ext.height).integral.intersection(ext)
            let cropped = image.cropped(to:part).transformed(by:CGAffineTransform(translationX:-part.minX,y:0))
            let ratio = min(1,896/max(part.width,part.height))
            let reduced = cropped.transformed(by:CGAffineTransform(scaleX:ratio,y:ratio))
            guard let local = context.createCGImage(reduced,from:reduced.extent.integral) else { throw PortraitError.frame }
            let buffer = try singlePersonMask(VNImageRequestHandler(cgImage:local,options:[:]),faceCount:1)
            try accept(projected(buffer,into:part))
        }
        guard let (mask,metrics,signature) = verified else { throw PortraitError.mask }
        let result = PortraitFrame(image:image,mask:mask,face:face,stats:metrics,appearance:signature)
        if let old = previous {
            let drift = hypot(face.midX-old.face.midX,face.midY-old.face.midY)
            let sizeChange = abs(log(face.width/old.face.width))
            let colourDistance = zip(old.appearance,signature).reduce(0.0) { $0 + abs($1.0-$1.1) }
            guard drift < max(0.16,old.face.width), sizeChange < 0.48, colourDistance < 0.72 else { throw PortraitError.identity }
        }
        return result
    }

    private static func singlePersonMask(_ handler: VNImageRequestHandler, faceCount: Int) throws -> CVPixelBuffer {
        guard faceCount == 1 else { throw PortraitError.mask }
        let people = VNDetectHumanRectanglesRequest()
        try handler.perform([people])
        guard (people.results ?? []).count <= 1 else { throw PortraitError.mask }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try handler.perform([request])
        guard let mask = request.results?.first?.pixelBuffer else { throw PortraitError.mask }
        return mask
    }

    @available(iOS 17, macOS 14, *)
    private static func subjectInstance(_ request: VNGenerateForegroundInstanceMaskRequest, handler: VNImageRequestHandler, face: CGRect, others: [CGRect]) throws -> CVPixelBuffer {
        try handler.perform([request])
        guard let obs = request.results?.first else { throw PortraitError.mask }
        let labels = obs.instanceMask
        CVPixelBufferLockBaseAddress(labels,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels,.readOnly) }
        guard CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
              let address = CVPixelBufferGetBaseAddress(labels) else { throw PortraitError.mask }
        func label(_ rect: CGRect) -> Int {
            let x = min(CVPixelBufferGetWidth(labels)-1,max(0,Int(rect.midX*CGFloat(CVPixelBufferGetWidth(labels)))))
            let y = min(CVPixelBufferGetHeight(labels)-1,max(0,Int((1-rect.midY)*CGFloat(CVPixelBufferGetHeight(labels)))))
            return Int(address.assumingMemoryBound(to:UInt8.self)[y*CVPixelBufferGetBytesPerRow(labels)+x])
        }
        let index = label(face)
        guard index > 0, obs.allInstances.contains(index), !others.contains(where:{ label($0)==index }) else { throw PortraitError.mask }
        return try obs.generateScaledMaskForImage(forInstances:IndexSet(integer:index),from:handler)
    }

    // Independent 160-pixel samples of the face and background, excluding the matte transition.
    static func measure(_ input: CIImage, mask: CIImage, face: CGRect, bounds: CGRect) throws -> (PortraitMetrics,[Double]) {
        let n = 160, stride = n*4
        func pixels(_ image: CIImage) -> [UInt8] {
            let tx = CGAffineTransform(translationX:-bounds.minX,y:-bounds.minY)
            let scaled = image.cropped(to:bounds).transformed(by:tx).transformed(by:CGAffineTransform(scaleX:CGFloat(n)/bounds.width,y:CGFloat(n)/bounds.height))
            var buffer = [UInt8](repeating:0,count:n*stride)
            buffer.withUnsafeMutableBytes {
                context.render(scaled,toBitmap:$0.baseAddress!,rowBytes:stride,bounds:CGRect(x:0,y:0,width:n,height:n),format:.RGBA8,colorSpace:colourSpace)
            }
            return buffer
        }
        let rgba = pixels(input), weights = pixels(mask)
        // Convert the renderer row order to the bottom-left coordinate system used by Vision.
        let facePixels = CGRect(x:face.minX*mask.extent.width,y:face.minY*mask.extent.height,width:face.width*mask.extent.width,height:face.height*mask.extent.height)
        let inner = facePixels.insetBy(dx:facePixels.width*0.14,dy:facePixels.height*0.14)
        let torso = CGRect(x:facePixels.midX-facePixels.width*0.75,y:facePixels.minY-facePixels.height*1.5,width:facePixels.width*1.5,height:facePixels.height*1.5)
        func luma(_ i:Int)->Double { (0.2126*Double(rgba[i])+0.7152*Double(rgba[i+1])+0.0722*Double(rgba[i+2]))/255 }
        var metrics = PortraitMetrics(), nf = 0, nb = 0, inside = 0, sig = [Double](repeating:0,count:16), ns = 0
        for y in 1..<n-1 {
            for x in 1..<n-1 {
                let p = CGPoint(x:bounds.minX+(CGFloat(x)+0.5)*bounds.width/CGFloat(n),y:bounds.minY + (CGFloat(rowsStartAtTop ? n-1-y : y)+0.5)*bounds.height/CGFloat(n))
                let i = y*stride+x*4, w = weights[i], l = luma(i)
                let edge = abs(l-luma(i+4))+abs(l-luma(i+stride))
                if inner.contains(p) { inside += 1; if w > 205 { nf += 1; metrics.face += l; metrics.faceTexture += edge } }
                if torso.contains(p), w > 205 {
                    let r = Double(rgba[i]), g = Double(rgba[i+1]), b = Double(rgba[i+2])
                    let sum = max(1,r+g+b)
                    sig[min(3,Int(r/sum*6))*4 + min(3,Int(b/sum*6))] += 1; ns += 1
                }
                if w < 18 && weights[i+4]<18 && weights[i+stride]<18 {
                    nb += 1; metrics.background += l; metrics.texture += edge
                    if l>0.90 { metrics.highlights += 1 }
                    let c = rgba[i..<i+3]; metrics.colour += Double(c.max()!-c.min()!)/255
                }
            }
        }
        guard nf >= 8, nf*3 >= inside*2, nb > 90 else {
            diagnostic("invalid coverage: face=\(nf)/\(inside), background=\(nb), topFirst=\(rowsStartAtTop), crop=\(bounds)")
            throw PortraitError.mask
        }
        metrics.face /= Double(nf); metrics.faceTexture /= Double(nf)
        metrics.background /= Double(nb); metrics.texture /= Double(nb); metrics.colour /= Double(nb); metrics.highlights /= Double(nb)
        return (metrics,sig.map { $0 / Double(max(1,ns)) })
    }
}
