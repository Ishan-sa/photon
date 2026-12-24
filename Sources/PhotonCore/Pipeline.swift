import CoreImage

public enum Pipeline {
    /// Renders a photo with its edits. The result's extent starts at (0,0).
    /// Size is the (cropped) output at the proxy's scale when `maxDimension` is set.
    /// `hdr`: which look of a photo edited in HDR (the SDR one unless asked: thumbnails, prints, Compose).
    public static func render(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?, crop: Bool = true, hdr: HDROutput = .sdr) -> CIImage {
        if src.isVideo { return develop(src, e, maxDimension: maxDimension) }       // a clip has none of what follows
        var img = develop(src, e, maxDimension: maxDimension)
        if !e.layers.isEmpty {
            img = applyLayers(img, e.layers, subjectKey: subjectKey(src, e), photoPath: src.url.path)
        }
        // sharpening comes last, like Lightroom's output sharpening, so layers don't soften it
        img = Detail.sharpen(img, e.detail, scale: detailScale(img, src, e))
        if crop, !e.crop.isFull { img = applyCrop(img, e.crop) }
        // post-crop effects work on the final frame
        img = Effects.apply(img, e.effects, scale: detailScale(img, src, e, cropped: crop))
        img = HDR.finish(img, e.hdr, hdr)
        if let m = coverage(src, e, maxDimension: maxDimension, crop: crop, matching: img) {
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: img.extent)
            img = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: white, kCIInputMaskImageKey: m])
                .cropped(to: img.extent)
        }
        return img
    }

    /// Where a merged panorama has picture (white) and where its edges are empty (black, from the
    /// file's transparency mask), through the photo's geometry (rotation, distortion, Transform,
    /// crop) so it lines up with `img`; nil for every other photo. The empty parts are shown white
    /// (as Lightroom shows them) and Auto Settings leaves them out.
    static func coverage(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?, crop: Bool, matching img: CIImage) -> CIImage? {
        guard var m = src.transparencyMask(maxDimension: maxDimension) else { return nil }
        m = turn(m, e.quarterTurns)
        if e.lens.distortion != 0 { m = Lens.distort(m, amount: e.lens.distortion) }
        m = warp(m, e.transform)
        if crop, !e.crop.isFull { m = applyCrop(m, e.crop) }
        if m.extent.size != img.extent.size, m.extent.width > 0, m.extent.height > 0 {
            m = m.transformed(by: CGAffineTransform(scaleX: img.extent.width / m.extent.width, y: img.extent.height / m.extent.height))
        }
        return m.transformed(by: CGAffineTransform(translationX: img.extent.minX - m.extent.minX, y: img.extent.minY - m.extent.minY))
    }

    /// The Develop stage: lens corrections, noise reduction, calibration, dehaze, tone,
    /// texture/clarity, tone curve, HSL, point color, color grading, then the Transform warp.
    /// Layers sit on this.
    public static func develop(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?) -> CIImage {
        let e = src.isVideo ? e.forVideo : e
        var img = turn(src.image(light: e.light, maxDimension: maxDimension, lensProfile: e.lens.profile, shading: e.lens.shading, hdr: e.hdr.enabled), e.quarterTurns)
        img = Lens.apply(img, e.lens, scale: detailScale(img, src, e))
        img = Detail.denoise(img, e.detail, scale: detailScale(img, src, e))
        img = lensBlur(img, src, e)
        img = Calibration.apply(img, e.calibration)
        img = Profiles.apply(img, e.light)          // Basic's Profile and Treatment: the base look
        img = Presence.dehaze(img, e.light)
        img = tone(img, e.light, exposureInKernel: !src.isRAW)
        img = Presence.localContrast(img, e.light)
        img = ToneCurve.apply(img, e.toneCurve)
        img = Detail.hsl(img, e.hsl)
        img = PointColor.apply(img, e.pointColor)
        img = ColorGrading.apply(img, e.colorGrading)
        return warp(img, e.transform)
    }

    /// Lens Blur, on the photo's light before any tone or colour. A photo whose depth isn't known (yet) stays sharp.
    static func lensBlur(_ img: CIImage, _ src: SourceImage, _ e: EditSettings) -> CIImage {
        guard e.lensBlur.isOn, let d = PhotoDepths.forDrawing(src, e) else { return img }
        let range = e.lensBlur.range ?? d.depth.subjectFocus
        // nothing lies in front of the range, or is painted there: one half of the work
        let near = range.near > 0.5
        return LensBlur.apply(img, depth: placed(d.image, on: img.extent, e), e.lensBlur, range: range, near: near)
    }

    /// The photo's depth (grey, of the upright photo) where Develop's geometry before Transform puts it.
    static func placed(_ depth: CIImage, on ext: CGRect, _ e: EditSettings) -> CIImage {
        var m = turn(depth, e.quarterTurns)
        m = m.clampedToExtent().transformed(by: CGAffineTransform(scaleX: ext.width / m.extent.width, y: ext.height / m.extent.height))
            .cropped(to: CGRect(origin: .zero, size: ext.size))
        if e.lens.distortion != 0 { m = Lens.distort(m, amount: e.lens.distortion) }
        return m.transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
    }

    /// Visualize Depth: the photo as `render` draws it, coloured by its depth (near warm, far cool); with
    /// `focus`, what's in the focal range white. nil while the depth isn't known.
    public static func depthView(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?, crop: Bool = true, focus: Bool = false) -> CIImage? {
        guard let d = PhotoDepths.forDrawing(src, e) else { return nil }
        var plain = e
        plain.lensBlur = LensBlurParams(); plain.crop = CropRect(); plain.hdr = HDRParams()
        let img = develop(src, plain, maxDimension: maxDimension)
        let m = warp(placed(d.image, on: img.extent, e), e.transform)
        var out = LensBlur.visualize(img, depth: m, e.lensBlur, range: e.lensBlur.range ?? d.depth.subjectFocus, focus: focus)
        if crop, !e.crop.isFull { out = applyCrop(out, e.crop) }
        return out
    }

    /// This image's pixels per full-resolution pixel (1 for exports, below 1 for preview proxies).
    static func detailScale(_ img: CIImage, _ src: SourceImage, _ e: EditSettings, cropped: Bool = false) -> CGFloat {
        var w = e.workingSize(src.size).width
        if cropped, !e.crop.isFull { w *= CGFloat(e.crop.w) }
        return w > 0 ? min(1, img.extent.width / w) : 1
    }

    /// What identifies a photo's subject (Select Subject, Select Background): the file and its
    /// geometry. Stable across launches, so a subject from a cloud or model engine is found again.
    public static func subjectKey(_ src: SourceImage, _ e: EditSettings) -> String { subjectKey(src.url, e) }

    /// The same for the photo file at `url` (the master: the RAW of a pair).
    public static func subjectKey(_ url: URL, _ e: EditSettings) -> String {
        SubjectKey.photo(url: url, quarterTurns: e.quarterTurns, transform: e.transform, lens: e.lens)
    }

    /// Composites adjustment layers (bottom first) over the developed photo.
    /// Masks that read the photo (luminance, colour range, subject) read `base`, the developed photo.
    public static func applyLayers(_ base: CIImage, _ layers: [Layer], subjectKey: String, photoPath: String? = nil) -> CIImage {
        let ext = base.extent
        var out = base
        let subject = { SubjectMasker.mask(for: base, key: subjectKey) }
        for layer in layers where layer.visible && layer.opacity > 0 {
            let top: CIImage
            if case .retouch(let r) = layer.adjustment {
                top = r.apply(to: out, photoPath: photoPath).cropped(to: ext)
            } else {
                top = layer.adjustment.applied(toPhoto: out).cropped(to: ext)
            }
            let m = layer.mask.flatMap { $0.isTrivial ? nil : MaskRenderer.render($0, base: base, subject: subject, key: subjectKey) }
            out = mixLayer(layer, top, over: out, mask: m, extent: ext)
        }
        return out
    }

    /// One layer's adjusted photo `top` put over `below` in its blend mode, through its mask at its
    /// opacity, by Photoshop's formulas on the picture's numbers; Dissolve picks pixels of `top` by
    /// the mask × opacity.
    static func mixLayer(_ layer: Layer, _ top: CIImage, over below: CIImage, mask m: CIImage?, extent ext: CGRect) -> CIImage {
        if layer.blend == .dissolve {
            return DocKernels.adjustMix(below, top, mask: m, opacity: layer.opacity, mode: .dissolve,
                                        seed: DocKernels.seed(for: layer.id), extent: ext)
        }
        if layer.blend == .normal, m == nil, layer.opacity >= 1 { return top }
        let one = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: ext)
        return WideColour.mix(top, over: below, mode: layer.blend, mask: m ?? one, opacity: layer.opacity, extent: ext)
    }

    /// The mask of one layer as it renders on this photo (for the red overlay), before crop.
    public static func layerMask(_ src: SourceImage, _ e: EditSettings, layerID: UUID, maxDimension: CGFloat?) -> CIImage? {
        guard let layer = e.layers.first(where: { $0.id == layerID }), let mask = layer.mask else { return nil }
        let base = develop(src, e, maxDimension: maxDimension)
        let key = subjectKey(src, e)
        return MaskRenderer.render(mask, base: base, subject: { SubjectMasker.mask(for: base, key: key) }, key: key)
    }

    /// Full-resolution output size after crop.
    public static func outputSize(_ src: SourceImage, _ e: EditSettings) -> CGSize {
        let c = e.crop.isFull ? CropRect() : e.crop
        let s = e.workingSize(src.size)
        return CGSize(width: (s.width * c.w).rounded(), height: (s.height * c.h).rounded())
    }

    /// Rotates by 90° clockwise steps; the result's extent starts at (0,0).
    public static func turn(_ img: CIImage, _ quarterTurns: Int) -> CIImage {
        let q = ((quarterTurns % 4) + 4) % 4
        guard q != 0 else { return img }
        let o: CGImagePropertyOrientation = [.up, .right, .down, .left][q]
        let out = img.oriented(o)
        return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    }

    public static func tone(_ img: CIImage, _ l: LightParams, exposureInKernel: Bool) -> CIImage {
        let ev = exposureInKernel ? l.exposure : 0
        if ev == 0 && l.contrast == 0 && l.highlights == 0 && l.shadows == 0 && l.whites == 0 && l.blacks == 0
            && l.saturation == 0 && l.vibrance == 0 { return img }
        // the sliders move a pixel's lightness, which a colour outside sRGB hides: its negative channel
        // cancels most of it, so Blacks −10 took a saturated red almost to black
        return WideColour.keeping(img) { img in
            let args: [Any] = [img, ev, l.contrast, l.highlights, l.shadows, l.whites, l.blacks, l.saturation, l.vibrance]
            return Kernels.tone.apply(extent: img.extent, arguments: args) ?? img
        }
    }

    /// Applies the Transform homography (computed in this image's own pixel size).
    public static func warp(_ img: CIImage, _ t: TransformParams) -> CIImage {
        let W = Double(img.extent.width), H = Double(img.extent.height)
        let M = Geometry.outputMatrix(t, width: W, height: H)
        if M.isApproximatelyIdentity() { return img }
        let F = Matrix3([1, 0, 0, 0, -1, H, 0, 0, 1])          // top-left ↔ Core Image (y-up)
        let inv = (F * M * F).inverse()
        let m = inv.m
        let src = img.clampedToExtent()
        let bounds = CIVector(x: 0, y: 0, z: CGFloat(W), w: CGFloat(H))
        let out = Kernels.warp.apply(
            extent: CGRect(x: 0, y: 0, width: W, height: H),
            roiCallback: { _, _ in CGRect(x: -2, y: -2, width: W + 4, height: H + 4) },
            arguments: [src, CIVector(x: m[0], y: m[1], z: m[2]), CIVector(x: m[3], y: m[4], z: m[5]),
                        CIVector(x: m[6], y: m[7], z: m[8]), bounds])
        // Core Image may evaluate a kernel outside its extent once the result is moved/scaled;
        // an explicit crop guarantees nothing leaks past the edges.
        return out?.cropped(to: CGRect(x: 0, y: 0, width: W, height: H)) ?? img
    }

    public static func applyCrop(_ img: CIImage, _ c: CropRect) -> CIImage {
        let W = img.extent.width, H = img.extent.height
        let r = CGRect(x: CGFloat(c.x) * W, y: (1 - CGFloat(c.y) - CGFloat(c.h)) * H, width: CGFloat(c.w) * W, height: CGFloat(c.h) * H).integral
        return img.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }
}
