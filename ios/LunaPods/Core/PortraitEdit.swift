import CoreImage
import ImageIO

struct PortraitEdit {
    struct Result {
        let jpeg: Data, grade: PortraitGrade, before: PortraitMetrics, after: PortraitMetrics
        let bounds: CGRect
    }

    static func cameraPlan(_ terms: Set<String>, frame: PortraitFrame) -> (focus:Bool, exposure:Bool) {
        guard terms.contains("pop") else { return (false,false) }
        let m = frame.stats
        return (m.faceTexture < 0.080 && m.faceTexture < m.texture*0.95,
                m.face < 0.38 && m.highlights < 0.025 && m.background < 0.58)
    }

    static func plan(_ terms: Set<String>, frame: PortraitFrame, prior: PortraitGrade) -> PortraitGrade {
        var g = prior
        let m = frame.stats
        if terms.contains("dark") { g.backgroundEV = max(-1.65, g.backgroundEV-0.45) }
        if terms.contains("muted") { g.saturation = max(0.08, g.saturation*0.67) }
        if terms.contains("blur") { g.blur = min(0.032,g.blur+0.009) }
        if terms.contains("pop") {
            if m.face < 0.49 { g.faceEV = min(0.55,g.faceEV+0.25) }
            if !terms.contains("dark"), m.background > m.face*0.87 { g.backgroundEV = max(-1.4,g.backgroundEV-0.32) }
            if !terms.contains("blur"), m.texture > 0.052 && m.texture > m.faceTexture { g.blur = min(0.024,g.blur+0.005) }
            if frame.face.width < 0.30 { g.inset = min(0.19,g.inset+0.10) }
            if prior == g && g.saturation > 0.32 { g.saturation *= 0.82 }
        }
        return g
    }

    private static func bounds(_ frame: PortraitFrame, _ grade: PortraitGrade) -> CGRect {
        let ext = frame.image.extent
        let w = ext.width*(1-grade.inset), h = ext.height*(1-grade.inset)
        let x = min(ext.maxX-w,max(0, ext.width*frame.face.midX-w/2))
        let y = min(ext.maxY-h,max(0, ext.height*frame.face.midY-h*0.65))
        return CGRect(x:x,y:y,width:w,height:h).integral.intersection(ext)
    }

    private static func composite(_ frame: PortraitFrame, grade: PortraitGrade) -> CIImage {
        let image = frame.image, ext = image.extent
        var background = image
        if grade.blur > 0 {
            // Remove foreground colours before convolution. Normalise by the blurred coverage
            // so a bright face does not leave a coloured halo on the background.
            let clear = CIImage(color:.clear).cropped(to:ext)
            let cutout = clear.applyingFilter("CIBlendWithMask",parameters:[
                kCIInputBackgroundImageKey:image,kCIInputMaskImageKey:frame.mask])
            let blurred = cutout.clampedToExtent().applyingGaussianBlur(sigma:grade.blur*min(ext.width,ext.height)).cropped(to:ext)
            let opaque = blurred.applyingFilter("CIColorMatrix",parameters:[
                "inputAVector":CIVector(x:0,y:0,z:0,w:0), "inputBiasVector":CIVector(x:0,y:0,z:0,w:1)])
            background = opaque
        }
        if grade.backgroundEV != 0 {
            background = background.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:grade.backgroundEV])
        }
        if grade.saturation != 1 {
            background = background.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:grade.saturation])
        }
        let person = grade.faceEV == 0 ? image : image.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:grade.faceEV])
        return person.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:background,kCIInputMaskImageKey:frame.mask]).cropped(to:ext)
    }

    static func render(_ frame: PortraitFrame, prior: PortraitGrade, terms: Set<String>) throws -> Result {
        let next = plan(terms,frame:frame,prior:prior), crop = bounds(frame,next)
        let old = composite(frame,grade:prior)
        let before = try PortraitFrame.measure(old,mask:frame.mask,face:frame.face,bounds:crop).0
        let output = composite(frame,grade:next).cropped(to:crop)
        guard let cg = PortraitFrame.context.createCGImage(output,from:crop) else { throw PortraitError.verification }
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes,"public.jpeg" as CFString,1,nil) else { throw PortraitError.verification }
        CGImageDestinationAddImage(dest,cg,[kCGImageDestinationLossyCompressionQuality:0.94] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PortraitError.verification }
        let decoded = try PortraitFrame.image(bytes as Data).transformed(by:CGAffineTransform(translationX:crop.minX,y:crop.minY))
        let after = try PortraitFrame.measure(decoded,mask:frame.mask,face:frame.face,bounds:crop).0
        guard abs(after.face-before.face) < (next.faceEV > prior.faceEV ? 0.16 : 0.032) else { throw PortraitError.verification }
        if next.backgroundEV < prior.backgroundEV && before.background > 0.06 {
            guard after.background < before.background-0.005 else { throw PortraitError.verification }
        }
        if next.blur > prior.blur && before.texture > 0.015 {
            guard after.texture < before.texture*0.98 else { throw PortraitError.verification }
        }
        if next.saturation < prior.saturation && before.colour > 0.022 {
            guard after.colour < before.colour*0.96 else { throw PortraitError.verification }
        }
        return Result(jpeg:bytes as Data,grade:next,before:before,after:after,bounds:crop)
    }
}
