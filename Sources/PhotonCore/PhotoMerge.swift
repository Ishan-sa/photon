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

    public static func previewHDR(_ urls: [URL], options: HDRMergeOptions, edge: CGFloat = 1200,
                                  cancelled: () -> Bool = { false }) throws -> Preview {
        let sources = try urls.map(MergeSource.asShown)
        let r = try HDRMerge.merge(sources, options: options, maxDimension: edge, cancelled: cancelled)
        if cancelled() { throw PhotoMergeError.cancelled }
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
        let sources = try urls.map(MergeSource.asShown)
        let r = try HDRMerge.merge(sources, options: options, maxDimension: nil, cancelled: cancelled)
        let ref = sources[r.referenceIndex]
        let info = LinearDNG.Info(asShotKelvin: ref.asShot.kelvin, asShotTint: ref.asShot.tint, kind: "hdr", sourceEVRange: r.evRange)
        let url = output ?? PhotoMergeNaming.outputURL(for: urls, kind: .hdr)
        try SafeFiles.checkOutput(url, madeFrom: urls)
        let (settings, w, h) = try finish(r.image, to: url, info: info, exif: ref.exif, autoSettings: options.autoSettings,
                                          crop: nil, stack: options.createStack ? urls : nil)
        return Output(url: url, settings: settings, width: w, height: h, seconds: Date().timeIntervalSince(start), report: hdrReport(r))
    }

    static func hdrReport(_ r: HDRMerge.Result) -> [String: String] {
        var report = [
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
        // Auto Align's crop to what every photo covers
        if r.coveredArea.size != r.alignedSize {
            report["croppedFrom"] = "\(Int(r.alignedSize.width))×\(Int(r.alignedSize.height))"
        }
        return report
    }

    // MARK: Panorama

    /// Long edge of each photo for the dialog's preview.
    static let panoPreviewFrameEdge: CGFloat = 900

    public static func previewPano(_ urls: [URL], options: PanoMergeOptions, hdr: Bool = false, hdrOptions: HDRMergeOptions = HDRMergeOptions(),
                                   edge: CGFloat = 1200, cancelled: () -> Bool = { false }) throws -> Preview {
        let (frames, info) = try panoFrames(urls, hdr: hdr, hdrOptions: hdrOptions, maxDimension: panoPreviewFrameEdge, cancelled: cancelled)
        let r = try PanoMerge.merge(frames, options: options, maxPixels: 12e6, cancelled: cancelled)
        if cancelled() { throw PhotoMergeError.cancelled }
        let (settings, cg) = try develop(r.image, info: info, exif: frames[0].exif, autoSettings: options.autoSettings, crop: r.crop, edge: edge)
        return Preview(image: cg, settings: settings, report: r.report, projection: r.projection)
    }

    public static func mergePano(_ urls: [URL], options: PanoMergeOptions, output: URL? = nil,
                                 cancelled: () -> Bool = { false }) throws -> Output {
        try mergePano(urls, options: options, hdr: false, hdrOptions: HDRMergeOptions(), output: output, cancelled: cancelled)
    }

    /// HDR Panorama: brackets grouped automatically, each merged to HDR, then stitched.
    public static func mergeHDRPano(_ urls: [URL], hdr: HDRMergeOptions, pano: PanoMergeOptions, output: URL? = nil,
                                    cancelled: () -> Bool = { false }) throws -> Output {
        try mergePano(urls, options: pano, hdr: true, hdrOptions: hdr, output: output, cancelled: cancelled)
    }

    static func mergePano(_ urls: [URL], options: PanoMergeOptions, hdr: Bool, hdrOptions: HDRMergeOptions, output: URL?,
                          cancelled: () -> Bool) throws -> Output {
        let start = Date()
        let (frames, info) = try panoFrames(urls, hdr: hdr, hdrOptions: hdrOptions, maxDimension: nil, cancelled: cancelled)
        let r = try PanoMerge.merge(frames, options: options, cancelled: cancelled)
        let url = output ?? PhotoMergeNaming.outputURL(for: urls, kind: hdr ? .hdrPano : .pano)
        try SafeFiles.checkOutput(url, madeFrom: urls)
        let (settings, w, h) = try finish(r.image, to: url, info: info, exif: frames[0].exif, autoSettings: options.autoSettings,
                                          crop: r.crop, stack: options.createStack ? urls : nil)
        var report = r.report
        if hdr { report["brackets"] = "\(frames.count)" }
        return Output(url: url, settings: settings, width: w, height: h, seconds: Date().timeIntervalSince(start), report: report)
    }

    /// The panorama's photos as linear pictures (HDR Panorama: one HDR merge per bracket).
    static func panoFrames(_ urls: [URL], hdr: Bool, hdrOptions: HDRMergeOptions, maxDimension: CGFloat?,
                           cancelled: () -> Bool = { false }) throws -> ([PanoMerge.Frame], LinearDNG.Info) {
        let sources = try urls.map(MergeSource.asShown)
        guard sources.count >= 2 else { throw PhotoMergeError.needTwo }
        var frames: [PanoMerge.Frame] = []
        let ref = sources[sources.count / 2]                    // its white balance is the panorama's
        if hdr {
            let groups = groupBrackets(sources)
            guard groups.count >= 2, groups.allSatisfy({ $0.count >= 2 }) else {
                throw PhotoMergeError.cantStitch("The photos aren't sets of bracketed exposures (found \(groups.map { "\($0.count)" }.joined(separator: ", ")) per set).")
            }
            for g in groups {
                if cancelled() { throw PhotoMergeError.cancelled }
                var o = hdrOptions
                o.autoAlign = true
                let r = try HDRMerge.merge(g.map { sources[$0] }, options: o, maxDimension: maxDimension, whiteBalance: ref.asShot, cancelled: cancelled)
                frames.append(PanoMerge.Frame(image: r.image, exif: sources[g[r.referenceIndex]].exif))
            }
        } else {
            for s in sources {
                if cancelled() { throw PhotoMergeError.cancelled }
                frames.append(PanoMerge.Frame(image: s.linear(maxDimension: maxDimension, whiteBalance: ref.asShot), exif: s.exif))
            }
        }
        return (frames, LinearDNG.Info(asShotKelvin: ref.asShot.kelvin, asShotTint: ref.asShot.tint, kind: hdr ? "hdr-pano" : "pano"))
    }

    /// Splits photos into brackets: in capture order (then name), a new set starts when an exposure
    /// repeats within the set or more than 30 s pass.
    public static func groupBrackets(_ sources: [MergeSource]) -> [[Int]] {
        func date(_ s: MergeSource) -> Date? {
            guard let d = s.exif.dateTimeOriginal else { return nil }
            let f = DateFormatter(); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
            return f.date(from: d)
        }
        let order = sources.indices.sorted {
            let a = date(sources[$0]), b = date(sources[$1])
            if let a, let b, a != b { return a < b }
            return sources[$0].url.lastPathComponent.localizedStandardCompare(sources[$1].url.lastPathComponent) == .orderedAscending
        }
        var groups: [[Int]] = []
        var current: [Int] = []
        for i in order {
            let ev = sources[i].exposureEV
            let repeats = current.contains { j in
                guard let a = sources[j].exposureEV, let ev else { return false }
                return abs(a - ev) < 0.15
            }
            let gap: Bool = {
                guard let last = current.last, let a = date(sources[last]), let b = date(sources[i]) else { return false }
                return b.timeIntervalSince(a) > 30
            }()
            if !current.isEmpty && (repeats || gap) { groups.append(current); current = [] }
            current.append(i)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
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
        try SafeFiles.checkOutput(url)
        try d.write(to: url, options: .atomic)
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
                        crop: CropRect?, edge: CGFloat, look: EditSettings = EditSettings()) throws -> (EditSettings, CGImage) {
        let k = min(1, edge / max(linear.extent.width, linear.extent.height))
        let small = HDRMerge.downscaled(linear, k)
        let (d, w, h) = halfPixels(small)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent("preview.dng")
        try LinearDNG.write(rgba: d, width: w, height: h, to: tmp, info: info, exif: exif, preview: nil)
        let src = try SourceImage(url: tmp, isRAW: true)
        var s = look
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
        // the merge is worked out once, into memory; the preview is made from those pixels
        var t = Date()
        let (d, w, h) = halfPixels(linear)
        timing("render \(w)×\(h)", &t)
        // boxed down on the CPU first: Core Image resampling a 100 MP bitmap is slow
        let k = max(1, max(w, h) / 2048)
        let (sd, sw, sh) = boxDownsample(d, w, h, k)
        let pixels = CIImage(bitmapData: sd, bytesPerRow: sw * 8, size: CGSize(width: sw, height: sh), format: .RGBAh, colorSpace: HDRSource.space)
        let (settings, previewCG) = try develop(pixels, info: info, exif: exif, autoSettings: autoSettings, crop: crop, edge: 1024)
        timing("develop", &t)
        defer { timing("write", &t) }
        try LinearDNG.write(rgba: d, width: w, height: h, to: url, info: info, exif: exif, preview: previewCG)
        if settings != EditSettings() { try Sidecar.save(settings, for: url) }
        if let stack { try makeStack(top: url, members: stack) }
        return (settings, w, h)
    }

    /// RGBA halves averaged over k × k blocks.
    static func boxDownsample(_ d: Data, _ w: Int, _ h: Int, _ k: Int) -> (Data, Int, Int) {
        guard k > 1 else { return (d, w, h) }
        let ow = (w + k - 1) / k, oh = (h + k - 1) / k
        var out = Data(count: ow * oh * 8)
        d.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            let s = src.bindMemory(to: Float16.self)
            out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                let o = dst.bindMemory(to: Float16.self)
                let base = UInt(bitPattern: o.baseAddress)
                DispatchQueue.concurrentPerform(iterations: oh) { oy in
                    let op = UnsafeMutablePointer<Float16>(bitPattern: base)!
                    for ox in 0..<ow {
                        var acc = SIMD4<Float>(repeating: 0)
                        var n: Float = 0
                        for y in (oy * k)..<min(h, oy * k + k) {
                            for x in (ox * k)..<min(w, ox * k + k) {
                                let i = (y * w + x) * 4
                                acc += SIMD4<Float>(Float(s[i]), Float(s[i + 1]), Float(s[i + 2]), Float(s[i + 3]))
                                n += 1
                            }
                        }
                        acc /= max(n, 1)
                        let j = (oy * ow + ox) * 4
                        op[j] = Float16(acc.x); op[j + 1] = Float16(acc.y); op[j + 2] = Float16(acc.z); op[j + 3] = Float16(acc.w)
                    }
                }
            }
        }
        return (out, ow, oh)
    }

    /// Prints how long a step took when PHOTON_MERGE_TIMING is set.
    static func timing(_ what: String, _ t: inout Date) {
        if ProcessInfo.processInfo.environment["PHOTON_MERGE_TIMING"] != nil {
            print(String(format: "  %@: %.2f s", what, Date().timeIntervalSince(t)))
        }
        t = Date()
    }

    /// Lightroom's Create Stack: the merged photo on top of its sources, collapsed.
    public static func makeStack(top: URL, members: [URL]) throws {
        let id = UUID().uuidString
        for u in [top] + members {
            // nobody else saves marks between reading these and saving them
            try FileLock.hold(Sidecar.url(for: u)) {
                var m = LibraryMetadataXMP.shown(for: u)       // a rating from Lightroom's XMP stays
                m.stack = PhotoStack(id: id, top: u == top, collapsed: true)
                try Sidecar.saveMetadata(m, for: u)
            }
        }
    }
}
