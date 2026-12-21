import CoreImage
import Foundation

/// Photo Merge's front door: previews for the dialogs and the merge itself, which writes the
/// floating-point DNG beside the first photo, its develop settings (Auto Settings → Auto Tone;
/// Auto Crop → a crop) and, with Create Stack, a stack of the sources under it.
public enum PhotoMerge {
    /// What a merge made.
    public struct Output: Sendable {
        public var url: URL
        public var settings: EditSettings
        public var width: Int, height: Int
        public var seconds: Double
        /// HDR: brightest ÷ darkest exposure (EV); pano: the projection used.
        public var report: [String: String]
    }

    /// A preview for the dialog: the merge at `edge` px, developed as the result would be.
    public struct Preview: @unchecked Sendable {
        public var image: CGImage
        public var settings: EditSettings
        public var report: [String: String]
        /// Pano: the projection Auto Select Projection chose.
        public var projection: PanoMergeOptions.Projection?
    }

    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                             .cacheIntermediates: false])

    // MARK: HDR

    public static func previewHDR(_ urls: [URL], options: HDRMergeOptions, edge: CGFloat = 1200) throws -> Preview {
        let sources = try urls.map { try MergeSource(url: $0) }
        let r = try HDRMerge.merge(sources, options: options, maxDimension: edge)
        let ref = sources[r.referenceIndex]
        let info = LinearDNG.Info(asShotKelvin: ref.asShot.kelvin, asShotTint: ref.asShot.tint, kind: "hdr", sourceEVRange: r.evRange)
        var (settings, cg) = try develop(r.image, info: info, exif: ref.exif, autoSettings: options.autoSettings, crop: nil, edge: edge)
        if options.showDeghostOverlay, let m = r.ghostMask, let base = CIImage(cgImage: cg) as CIImage? {
            let k = base.extent.width / r.image.extent.width
            let mask = m.transformed(by: CGAffineTransform(scaleX: k, y: k)).cropped(to: base.extent)
            if let o = context.createCGImage(HDRMerge.overlay(base, mask: mask), from: base.extent,
                                             format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) { cg = o }
        }
        return Preview(image: cg, settings: settings, report: hdrReport(r), projection: nil)
    }

    public static func mergeHDR(_ urls: [URL], options: HDRMergeOptions, output: URL? = nil,
                                cancelled: () -> Bool = { false }) throws -> Output {
        let start = Date()
        let sources = try urls.map { try MergeSource(url: $0) }
        let r = try HDRMerge.merge(sources, options: options, maxDimension: nil, cancelled: cancelled)
        let ref = sources[r.referenceIndex]
        let info = LinearDNG.Info(asShotKelvin: ref.asShot.kelvin, asShotTint: ref.asShot.tint, kind: "hdr", sourceEVRange: r.evRange)
        let url = output ?? PhotoMergeNaming.outputURL(for: urls, kind: .hdr)
        let (settings, w, h) = try finish(r.image, to: url, info: info, exif: ref.exif, autoSettings: options.autoSettings,
                                          crop: nil, stack: options.createStack ? urls : nil)
        return Output(url: url, settings: settings, width: w, height: h, seconds: Date().timeIntervalSince(start), report: hdrReport(r))
    }

    static func hdrReport(_ r: HDRMerge.Result) -> [String: String] {
        [
            "reference": r.frames[r.referenceIndex].source.url.lastPathComponent,
            "evRange": String(format: "%.2f", r.evRange),
            "gains": r.frames.map { String(format: "%+.2f", log2($0.gain)) }.joined(separator: " "),
            "alignmentErrorEV": String(format: "%.4f", r.alignmentError),
            "shifts": r.frames.map { f in
                let p = f.homography.apply(0, 0)
                return String(format: "%.1f,%.1f", p.x, p.y)
            }.joined(separator: " "),
            "deghosted": r.ghostMask == nil ? "no" : "yes",
        ]
    }

    // MARK: Panorama (stubs filled below)

    public static func mergePano(_ urls: [URL], options: PanoMergeOptions, output: URL? = nil,
                                 cancelled: () -> Bool = { false }) throws -> Output {
        throw PhotoMergeError.cantStitch("Not yet.")
    }

    public static func mergeHDRPano(_ urls: [URL], hdr: HDRMergeOptions, pano: PanoMergeOptions, output: URL? = nil,
                                    cancelled: () -> Bool = { false }) throws -> Output {
        throw PhotoMergeError.cantStitch("Not yet.")
    }

    // MARK: Shared

    /// An sRGB JPEG of a merged file developed with its sidecar settings.
    public static func writePreviewJPEG(_ dng: URL, to url: URL, maxDimension: CGFloat? = 2048) throws {
        let src = try SourceImage(url: dng, isRAW: true)
        let s = (try? Sidecar.load(for: dng)) ?? nil
        let img = Pipeline.render(src, s ?? EditSettings(), maxDimension: maxDimension)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let d = context.jpegRepresentation(of: img, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9]) else {
            throw PhotoMergeError.cantStitch("The preview couldn't be written.")
        }
        try d.write(to: url)
    }

    /// Renders a linear picture to half floats in linear Rec. 2020 (the DNG's space).
    static func halfPixels(_ img: CIImage) -> (Data, Int, Int) {
        let r = img.extent.integral
        let w = Int(r.width), h = Int(r.height)
        var d = Data(count: w * h * 8)
        d.withUnsafeMutableBytes { b in
            context.render(img, toBitmap: b.baseAddress!, rowBytes: w * 8, bounds: r, format: .RGBAh, colorSpace: HDRSource.space)
        }
        return (d, w, h)
    }

    /// The develop settings and an sRGB picture of a merged result: written small to a temporary
    /// DNG and opened as Photon opens the real one, so the preview is what the merge will be.
    static func develop(_ linear: CIImage, info: LinearDNG.Info, exif: LinearDNG.Exif, autoSettings: Bool,
                        crop: CropRect?, edge: CGFloat) throws -> (EditSettings, CGImage) {
        let k = min(1, edge / max(linear.extent.width, linear.extent.height))
        let small = HDRMerge.downscaled(linear, k)
        let (d, w, h) = halfPixels(small)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent("preview.dng")
        try LinearDNG.write(rgba: d, width: w, height: h, to: tmp, info: info, exif: exif, preview: nil)
        let src = try SourceImage(url: tmp, isRAW: true)
        var s = EditSettings()
        if let crop { s.crop = crop }
        if autoSettings { s.light = AutoTone.estimate(src, s) }
        let img = Pipeline.render(src, s, maxDimension: nil)
        guard let cg = context.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            throw PhotoMergeError.cantStitch("The preview couldn't be drawn.")
        }
        return (s, cg)
    }

    /// Writes the merged picture, its settings and the stack.
    static func finish(_ linear: CIImage, to url: URL, info: LinearDNG.Info, exif: LinearDNG.Exif, autoSettings: Bool,
                       crop: CropRect?, stack: [URL]?) throws -> (EditSettings, Int, Int) {
        let (settings, previewCG) = try develop(linear, info: info, exif: exif, autoSettings: autoSettings, crop: crop, edge: 1024)
        let (d, w, h) = halfPixels(linear)
        try LinearDNG.write(rgba: d, width: w, height: h, to: url, info: info, exif: exif, preview: previewCG)
        if settings != EditSettings() { try Sidecar.save(settings, for: url) }
        if let stack { try makeStack(top: url, members: stack) }
        return (settings, w, h)
    }

    /// Lightroom's Create Stack: the merged photo on top of its sources, collapsed.
    public static func makeStack(top: URL, members: [URL]) throws {
        let id = UUID().uuidString
        for u in [top] + members {
            var m = Sidecar.metadata(for: u) ?? LibraryMetadata()
            m.stack = PhotoStack(id: id, top: u == top, collapsed: true)
            try Sidecar.saveMetadata(m, for: u)
        }
    }
}
