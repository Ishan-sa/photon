import Accelerate
import CoreGraphics
import CoreImage
import Foundation

/// The skin a picture's faces have, and how big the faces are.
public struct NeuralSkin: Sendable {
    /// 0…1 over the picture, at any size.
    var mask: MaskPlane
    /// The biggest face's width, in picture widths.
    var face: Double

    init(mask: MaskPlane, face: Double) { self.mask = mask; self.face = face }
    /// `values`: `width` × `height` numbers, top row first.
    public init(values: [Float], width: Int, height: Int, face: Double) { self.init(mask: MaskPlane(w: width, h: height, v: values), face: face) }
}

/// What the filters see and enhance with. Tests and the harness put small stand-ins in.
public struct NeuralModels: Sendable {
    /// nil when it isn't installed.
    public var denoiser: @Sendable () throws -> (any EnhanceTileModel)?
    public var upscaler: @Sendable () throws -> (any EnhanceTileModel)?
    public var depth: @Sendable () throws -> (any DepthEngine)?
    /// Whether they're there, without loading them.
    public var installed: @Sendable (NeuralModel) -> Bool
    var skin: @Sendable (CIImage) -> NeuralSkin?
    var subject: @Sendable (CGImage) -> CGImage?

    public init(denoiser: @escaping @Sendable () throws -> (any EnhanceTileModel)?, upscaler: @escaping @Sendable () throws -> (any EnhanceTileModel)?, depth: @escaping @Sendable () throws -> (any DepthEngine)?,
                installed: @escaping @Sendable (NeuralModel) -> Bool, skin: @escaping @Sendable (CIImage) -> NeuralSkin?, subject: @escaping @Sendable (CGImage) -> CGImage?) {
        self.denoiser = denoiser; self.upscaler = upscaler; self.depth = depth; self.installed = installed; self.skin = skin; self.subject = subject
    }

    /// Photon's own: Enhance's models, Lens Blur's, and Vision.
    public static let mac = NeuralModels(
        denoiser: { EnhanceModels.isInstalled(.denoise) ? try EnhanceModels.model(.denoise) : nil },
        upscaler: { EnhanceModels.isInstalled(.superResolution) ? try EnhanceModels.model(.superResolution) : nil },
        depth: { DepthModel.isInstalled || DepthEngines.override != nil || EngineScope.current?.depth != nil ? try DepthEngines.current() : nil },
        installed: { m in
            switch m {
            case .scunet: EnhanceModels.isInstalled(.denoise)
            case .swinIR: EnhanceModels.isInstalled(.superResolution)
            case .depth: DepthModel.isInstalled || DepthEngines.override != nil || EngineScope.current?.depth != nil
            default: false
            }
        },
        skin: { AIMasks.faceSkin($0) },
        subject: { SubjectMasker.vision($0).map { SubjectEngines.grey($0) } })

    @TaskLocal static var scoped: NeuralModels?
    /// The harness's stand-ins.
    nonisolated(unsafe) public static var override: NeuralModels?
    public static var current: NeuralModels { scoped ?? override ?? mac }

    /// The first model `f` needs that isn't there.
    public func missing(for f: NeuralFilter) -> NeuralModel? { f.models.first { !installed($0) } }
}

extension AIMasks {
    /// Face Skin and the size of the faces.
    static func faceSkin(_ base: CIImage) -> NeuralSkin? {
        guard let s = detectScene(base) else { return nil }
        var out = MaskPlane(w: s.w, h: s.h), widest: CGFloat = 0
        for p in s.persons where !p.faces.isEmpty {
            out = MaskPlane.zip(out, partsMask(s, p, parts: [.face]), max)
            widest = max(widest, p.faces.map(\.box.width).max() ?? 0)
        }
        return out.mean > 0 && widest > 0 ? NeuralSkin(mask: out, face: Double(widest) / Double(s.w)) : nil
    }
}

/// What came out: the pixels and where the filters acted (nil: everywhere).
public struct NeuralResult: Sendable {
    public var pixels: PixelAdjust.Pixels
    public var area: [Float]?
}

/// Numbers of the whole picture that a filter needs, so a part of it comes out as the whole does.
public struct NeuralMeasure: Equatable, Sendable {
    /// The darkest and lightest encoded value of red, green and blue, strays left out.
    var low = [0.0, 0.0, 0.0], high = [1.0, 1.0, 1.0]
    /// The whole picture's long edge, in px at the scale of what is filtered.
    var edge: Double

    public init(_ p: PixelAdjust.Pixels) {
        edge = Double(max(p.width, p.height))
        let step = max(1, p.count / 500_000)
        for c in 0..<3 {
            var bins = [Int](repeating: 0, count: 1024), n = 0
            for i in stride(from: 0, to: p.count, by: step) where p.px[i * 4 + 3] > 0.5 {
                bins[Int(min(max(PixelAdjust.encode(p.px[i * 4 + c]), 0), 1) * 1023)] += 1; n += 1
            }
            guard n > 0 else { continue }
            func at(_ q: Double) -> Double {
                var left = Int(Double(n) * q)
                for (i, b) in bins.enumerated() { left -= b; if left < 0 { return Double(i) / 1023 } }
                return 1
            }
            low[c] = at(0.002); high[c] = at(0.998)
        }
    }
}

public enum NeuralEngine {
    public typealias Progress = @Sendable (Double) -> Void
    /// The biggest layer the filters take, and the biggest picture Super Zoom makes.
    public static let maxPixels = 120_000_000, maxZoomed = 100_000_000

    /// Why `filters` can't be run on a document in `space`; nil = they can.
    public static func refusal(_ filters: [NeuralFilter], in space: DocColorSpace, models: NeuralModels = .current) -> (any Error)? {
        guard DocColorSpace.allCases.contains(space) || space.isGray else { return NeuralError.mode }
        guard !filters.isEmpty else { return NeuralError.nothingOn }
        for f in filters {
            if f.kind.isWaiting { return NeuralError.waiting(f.kind) }
            if space.isGray, f.kind.needsColor { return NeedsColor(f.kind.label) }
            if f.kind == .superZoom, filters.count > 1 { return NeuralError.alone(.superZoom) }
            if f.kind.takesReference, f.reference == nil { return NeuralError.noReference(f.kind) }
            if let m = models.missing(for: f) { return NeuralError.needs(f.kind, m) }
        }
        return nil
    }

    /// Runs the filters one after the other. `measure` is the whole picture's when `p` is a part of it.
    public static func run(_ filters: [NeuralFilter], on p: PixelAdjust.Pixels, space: DocColorSpace = .sRGB, measure: NeuralMeasure? = nil, models: NeuralModels = .current,
                           progress: Progress? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> NeuralResult {
        if let e = refusal(filters, in: space, models: models) { throw e }
        guard p.count <= maxPixels else { throw NeuralError.tooBig("Neural Filters take layers of up to \(maxPixels / 1_000_000) megapixels.") }
        var out = NeuralResult(pixels: p, area: [Float](repeating: 0, count: p.count))
        let n = Double(filters.count)
        var m = measure
        for (i, f) in filters.enumerated() {
            if cancelled?() == true { throw CancellationError() }
            // once, before the first filter for detail: a preview of a part has only that to go by
            if m == nil, f.kind.worksOnDetail { m = NeuralMeasure(out.pixels) }
            let step: Progress = { progress?((Double(i) + min(max($0, 0), 1)) / n) }
            let r = try one(f, out.pixels, m, models, step, cancelled)
            out.pixels = r.pixels
            if let a = r.area, out.area != nil { for k in a.indices { out.area![k] = max(out.area![k], a[k]) } } else { out.area = nil }
            step(1)
        }
        return out
    }

    private static func one(_ f: NeuralFilter, _ p: PixelAdjust.Pixels, _ m: NeuralMeasure?, _ models: NeuralModels, _ progress: @escaping Progress, _ cancelled: (@Sendable () -> Bool)?) throws -> NeuralResult {
        switch f.kind {
        case .skinSmoothing: return try smoothSkin(f, p, models)
        case .harmonization, .colorTransfer: return NeuralResult(pixels: try recolor(f, p), area: nil)
        case .depthBlur: return NeuralResult(pixels: try depthBlur(f, p, models), area: nil)
        case .jpegArtifacts:
            return NeuralResult(pixels: try denoise(p, [0.5, 0.75, 1][Int(f["strength"])], f.kind, models, progress, cancelled), area: nil)
        case .photoRestoration: return NeuralResult(pixels: try restore(f, p, m ?? NeuralMeasure(p), models, progress, cancelled), area: nil)
        case .superZoom: return NeuralResult(pixels: try zoomed(f, p, to: CGSize(width: p.width, height: p.height), part: part(f, p.width, p.height), models, progress, cancelled), area: nil)
        default: throw NeuralError.waiting(f.kind)
        }
    }

    // MARK: Pixels as planes

    /// Red, green and blue as encoded sRGB numbers (beyond 0…1 where the colours are).
    static func planes(_ p: PixelAdjust.Pixels) -> [MaskPlane] {
        (0..<3).map { c in
            var m = MaskPlane(w: p.width, h: p.height)
            for i in 0..<p.count { m.v[i] = PixelAdjust.encode(p.px[i * 4 + c]) }
            return m
        }
    }

    /// Adds what was changed (new − old, both encoded and inside 0…1), so colours past 0…1 keep what they have.
    static func add(_ delta: [MaskPlane], to p: PixelAdjust.Pixels) -> PixelAdjust.Pixels {
        var o = p
        for i in 0..<p.count where p.px[i * 4 + 3] > 0 {
            for c in 0..<3 where delta[c].v[i] != 0 { o.px[i * 4 + c] = PixelAdjust.decode(PixelAdjust.encode(p.px[i * 4 + c]) + delta[c].v[i]) }
        }
        return o
    }

    /// Transparent pixels as mid grey, for what looks at whole pictures.
    static func picture(_ p: PixelAdjust.Pixels) -> CIImage {
        PixelAdjust.image(p).composited(over: CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: p.width, height: p.height)))
    }

    // MARK: Skin Smoothing

    /// The skin's middle-sized unevenness (blotches, spots) goes; how much of its finest texture stays is Smoothness.
    static func smoothSkin(_ f: NeuralFilter, _ p: PixelAdjust.Pixels, _ models: NeuralModels) throws -> NeuralResult {
        guard let skin = models.skin(picture(p)) else { throw NeuralError.noFaces }
        let mask = skin.mask.resized(p.width, p.height)
        // only the box round the skin is worked on
        var x0 = p.width, y0 = p.height, x1 = -1, y1 = -1
        for y in 0..<p.height { for x in 0..<p.width where mask.v[y * p.width + x] > 0.004 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0 else { throw NeuralError.noFaces }
        let blur = Float(f["blur"] / 100), face = Float(skin.face) * Float(p.width)
        let r = max(1, Int(face * (0.008 + 0.05 * blur))), fine = max(1, r / 5), pad = 2 * r + 2
        x0 = max(0, x0 - pad); y0 = max(0, y0 - pad); x1 = min(p.width - 1, x1 + pad); y1 = min(p.height - 1, y1 + pad)
        let w = x1 - x0 + 1, h = y1 - y0 + 1, eps = powf(0.015 + 0.11 * blur, 2), keep = Float(0.5 - f["smoothness"] / 100)
        func crop(_ m: MaskPlane) -> MaskPlane {
            var o = MaskPlane(w: w, h: h)
            for y in 0..<h { for x in 0..<w { o.v[y * w + x] = m.v[(y + y0) * p.width + x + x0] } }
            return o
        }
        let rgb = planes(p).map { crop($0).clamped() }
        var guide = rgb[0]
        for i in 0..<guide.count { guide.v[i] = 0.3 * rgb[0].v[i] + 0.59 * rgb[1].v[i] + 0.11 * rgb[2].v[i] }
        var delta = (0..<3).map { _ in MaskPlane(w: p.width, h: p.height) }
        if blur > 0 {
            for c in 0..<3 {
                let base = rgb[c].guided(by: guide, r: r, eps: eps), soft = rgb[c].boxBlur(fine)
                for y in 0..<h { for x in 0..<w {
                    let i = y * w + x, at = (y + y0) * p.width + x + x0, k = mask.v[at]
                    guard k > 0 else { continue }
                    // the finest texture, without the bumps a spot leaves in it
                    let t = min(max(rgb[c].v[i] - soft.v[i], -0.03), 0.03)
                    delta[c].v[at] = (min(max(base.v[i] + t * keep, 0), 1) - rgb[c].v[i]) * k
                } }
            }
        }
        return NeuralResult(pixels: add(delta, to: p), area: mask.v)
    }

    // MARK: Harmonization, Color Transfer

    static func recolor(_ f: NeuralFilter, _ p: PixelAdjust.Pixels) throws -> PixelAdjust.Pixels {
        guard let ref = f.reference?.statistics else { throw NeuralError.noReference(f.kind) }
        guard let own = ColorStatistics(p) else { return p }
        let harmony = f.kind == .harmonization
        let mt = SIMD3<Float>(Float(own.mean[0]), Float(own.mean[1]), Float(own.mean[2])), ms = SIMD3<Float>(Float(ref.mean[0]), Float(ref.mean[1]), Float(ref.mean[2]))
        var gain = SIMD3<Float>()
        // Harmonization only leans towards the reference's contrast: a subject isn't its background
        for c in 0..<3 { gain[c] = Float(min(max(ref.deviation[c] / max(own.deviation[c], 0.5), harmony ? 0.7 : 0.1), harmony ? 1.4 : 4)) }
        let k = Float(f["strength"] / 100), sat = Float(1 + f["saturation"] / 50), light = Float(f["brightness"]) * 0.6
        // Lab's a is green to red, its b blue to yellow; cyan to red moves along both
        let red = Float(f["cyanred"]), green = Float(f["magentagreen"]), blue = Float(f["yellowblue"])
        let push = SIMD3<Float>(0, (red * 0.7 - green) * 0.5, (red * 0.35 - blue) * 0.5)
        let hold = !harmony && f.on("luminance")
        var o = p
        for i in 0..<p.count where p.px[i * 4 + 3] > 0 {
            let l = Lab.from(p.rgb(i))
            var q = (l - mt) * gain + ms
            if hold { q.x = l.x }
            q = l + (q - l) * k
            q.y *= sat; q.z *= sat
            q += push
            // brightness bends the tones between black and white
            let x = min(max(q.x, 0), 100)
            q.x = min(max(x + light * 4 * (x / 100) * (1 - x / 100), 0), 100)
            let c = Lab.linear(q)
            o.px[i * 4] = c.x; o.px[i * 4 + 1] = c.y; o.px[i * 4 + 2] = c.z
        }
        return o
    }

    // MARK: Depth Blur

    static func depthBlur(_ f: NeuralFilter, _ p: PixelAdjust.Pixels, _ models: NeuralModels) throws -> PixelAdjust.Pixels {
        guard let e = try models.depth() else { throw NeuralError.needs(f.kind, .depth) }
        let img = picture(p)
        guard let guide = SubjectEngines.cgImage(img, maxEdge: 2048) else { throw NeuralError.failed("Couldn't read the layer's pixels.") }
        let map = try e.depth(of: guide).refined(to: guide), full = CGRect(x: 0, y: 0, width: p.width, height: p.height)
        let depth = map.image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: full.width / CGFloat(map.width), y: full.height / CGFloat(map.height))).cropped(to: full)
        func floats(_ i: CIImage) -> [Float] {
            var px = [Float](repeating: 0, count: p.count * 4)
            DocumentRenderer.context.render(i, toBitmap: &px, rowBytes: p.width * 16, bounds: full, format: .RGBAf, colorSpace: nil)
            return px
        }
        var o = p
        if f.on("depthmap") {
            let z = floats(depth)
            for i in 0..<p.count { for c in 0..<3 { o.px[i * 4 + c] = PixelAdjust.decode(1 - z[i * 4]) } }      // near is light
            return o
        }
        var s = LensBlurParams()
        s.active = true; s.amount = f["strength"]; s.boost = 30
        var range = FocalRange(sharp: f["distance"] - f["range"] / 4, f["distance"] + f["range"] / 4)
        if f.on("subject") {
            let m = models.subject(guide)
            let r = m.flatMap { map.under(mask: $0.greyBytes(), width: $0.width, height: $0.height) }
            range = PhotoDepth(map: map, source: e.name, subject: r.map { $0.lo...max($0.lo, $0.hi) }).subjectFocus
        }
        let haze = Float(f["haze"] / 100)
        let z = haze > 0 ? floats(depth) : []
        if s.isOn {
            let b = PixelAdjust.read(LensBlur.apply(img, depth: depth, s, range: range), frame: p.frame, maxEdge: .infinity)
            for i in 0..<p.count { for c in 0..<3 { o.px[i * 4 + c] = b.px[i * 4 + c] } }
        }
        if haze > 0 {
            for i in 0..<p.count {
                let k = haze * powf(max(z[i * 4], 0), 1.5)
                for c in 0..<3 { let v = PixelAdjust.encode(o.px[i * 4 + c]); o.px[i * 4 + c] = PixelAdjust.decode(v + (0.86 - v) * k) }
            }
        }
        return o
    }

    // MARK: Enhance's networks

    /// SCUNet's answer, `strength` of it. It was trained on pictures with noise, blur and JPEG's damage.
    static func denoise(_ p: PixelAdjust.Pixels, _ strength: Double, _ k: NeuralKind, _ models: NeuralModels, _ progress: @escaping Progress, _ cancelled: (@Sendable () -> Bool)?) throws -> PixelAdjust.Pixels {
        guard strength > 0 else { return p }
        guard let model = try models.denoiser() else { throw NeuralError.needs(k, .scunet) }
        let x = planar(p), y = try Enhance.run(model, on: x, progress: progress, cancelled: cancelled), n = p.count
        return add((0..<3).map { c in
            var d = MaskPlane(w: p.width, h: p.height)
            for i in 0..<n { d.v[i] = (min(max(y.data[c * n + i], 0), 1) - x.data[c * n + i]) * Float(strength) }
            return d
        }, to: p)
    }

    /// Encoded, inside 0…1: what the networks were trained on.
    static func planar(_ p: PixelAdjust.Pixels) -> PlanarImage {
        var o = PlanarImage(width: p.width, height: p.height)
        let n = p.count
        for c in 0..<3 { for i in 0..<n { o.data[c * n + i] = min(max(PixelAdjust.encode(p.px[i * 4 + c]), 0), 1) } }
        return o
    }

    // MARK: Super Zoom

    /// The part of the layer that fills it at this zoom, in px from the top left.
    static func part(_ f: NeuralFilter, _ w: Int, _ h: Int) -> CGRect {
        let z = f["zoom"], pw = max(1, (Double(w) / z).rounded()), ph = max(1, (Double(h) / z).rounded())
        let x = min(max(Double(w) * f["centerx"] / 100 - pw / 2, 0), Double(w) - pw).rounded(.down), y = min(max(Double(h) * f["centery"] / 100 - ph / 2, 0), Double(h) - ph).rounded(.down)
        return CGRect(x: x, y: y, width: pw, height: ph)
    }

    /// `part` of the picture, enlarged to `size`.
    static func zoomed(_ f: NeuralFilter, _ p: PixelAdjust.Pixels, to size: CGSize, part r: CGRect, _ models: NeuralModels, _ progress: @escaping Progress, _ cancelled: (@Sendable () -> Bool)?) throws -> PixelAdjust.Pixels {
        let W = Int(size.width), H = Int(size.height)
        guard W * H <= maxZoomed else { throw NeuralError.tooBig("Super Zoom would make a picture of \(W) × \(H) pixels. It makes up to \(maxZoomed / 1_000_000) megapixels: choose a smaller Zoom.") }
        var q = crop(p, r)
        let clean = max(f["noise"] / 100, f.on("jpeg") ? 0.75 : 0), start = clean > 0 ? 0.3 : 0
        if clean > 0 { q = try denoise(q, clean, .superZoom, models, { progress($0 * 0.3) }, cancelled) }
        var x = planar(q)
        let times = max(0, Int(ceil(log2(max(size.width / r.width, size.height / r.height)) - 0.001)))
        if times > 0 {
            guard let up = try models.upscaler() else { throw NeuralError.needs(.superZoom, .swinIR) }
            // each time is four times the work of the one before
            let whole = (0..<times).reduce(0.0) { $0 + pow(4, Double($1)) }
            var done = 0.0
            for t in 0..<times {
                let share = pow(4, Double(t)) / whole, from = done
                x = try Enhance.run(up, on: x, progress: { progress(start + (1 - start) * (from + share * $0) * 0.95) }, cancelled: cancelled)
                done += share
            }
        }
        var alpha = [Float](repeating: 1, count: q.count)
        for i in 0..<q.count { alpha[i] = q.px[i * 4 + 3] }
        let n = x.width * x.height
        var rgb = (0..<3).map { resize(Array(x.data[($0 * n)..<(($0 + 1) * n)]), x.width, x.height, W, H) }
        let a = resize(alpha, q.width, q.height, W, H)
        if f["sharpen"] > 0 {
            let k = Float(f["sharpen"] / 100) * 1.2
            for c in 0..<3 { let b = MaskPlane.box(rgb[c], W, H, 1); for i in 0..<(W * H) { rgb[c][i] += (rgb[c][i] - b[i]) * k } }
        }
        var o = PixelAdjust.Pixels(width: W, height: H, px: [Float](repeating: 0, count: W * H * 4), frame: p.frame, scale: p.scale)
        for i in 0..<(W * H) {
            for c in 0..<3 { o.px[i * 4 + c] = PixelAdjust.decode(min(max(rgb[c][i], 0), 1)) }
            o.px[i * 4 + 3] = min(max(a[i], 0), 1)
        }
        return o
    }

    static func crop(_ p: PixelAdjust.Pixels, _ r: CGRect) -> PixelAdjust.Pixels {
        let x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        guard x != 0 || y != 0 || w != p.width || h != p.height else { return p }
        var px = [Float]()
        px.reserveCapacity(w * h * 4)
        for j in y..<(y + h) { px.append(contentsOf: p.px[((j * p.width + x) * 4)..<((j * p.width + x + w) * 4)]) }
        let k = 1 / p.scale
        return PixelAdjust.Pixels(width: w, height: h, px: px, frame: CGRect(x: p.frame.minX + r.minX * k, y: p.frame.minY + r.minY * k, width: r.width * k, height: r.height * k), scale: p.scale)
    }

    static func resize(_ v: [Float], _ w: Int, _ h: Int, _ W: Int, _ H: Int) -> [Float] {
        guard w != W || h != H else { return v }
        var src = v, out = [Float](repeating: 0, count: W * H)
        src.withUnsafeMutableBytes { s in
            out.withUnsafeMutableBytes { o in
                var a = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                var b = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(H), width: vImagePixelCount(W), rowBytes: W * 4)
                vImageScale_PlanarF(&a, &b, nil, vImage_Flags(kvImageHighQualityResampling | kvImageEdgeExtend))
            }
        }
        return out
    }

    // MARK: Photo Restoration

    static func restore(_ f: NeuralFilter, _ p: PixelAdjust.Pixels, _ m: NeuralMeasure, _ models: NeuralModels, _ progress: @escaping Progress, _ cancelled: (@Sendable () -> Bool)?) throws -> PixelAdjust.Pixels {
        var o = p
        if f["scratches"] > 0 { o = fill(o, marks(planes(o).map { $0.clamped() }, edge: m.edge, sensitivity: f["scratches"] / 100)) }
        o = try denoise(o, f["noise"] / 100, .photoRestoration, models, progress, cancelled)
        if f["colornoise"] > 0 { o = evenColors(o, f["colornoise"] / 100) }
        if f["enhancement"] > 0 { o = enhance(o, m, f["enhancement"] / 100) }
        return o
    }

    /// Fading leaves no black and no white, and each colour fades by itself: each is stretched back most of the way.
    static func enhance(_ p: PixelAdjust.Pixels, _ m: NeuralMeasure, _ amount: Double) -> PixelAdjust.Pixels {
        var o = p
        // a flat grey has nothing to bring back; where one colour kept its range, the others' follow it further
        let widest = (0..<3).map { m.high[$0] - m.low[$0] }.max() ?? 1, least = min(max(0.6 - widest, 0.2), 0.4)
        for c in 0..<3 {
            let span = max(m.high[c] - m.low[c], least), mid = (m.high[c] + m.low[c]) / 2
            let low = min(m.low[c], max(mid - span / 2, 0)), k = Float(amount), a = Float(low), g = Float(0.97 / min(span, 0.97))
            for i in 0..<p.count where p.px[i * 4 + 3] > 0 {
                let v = PixelAdjust.encode(p.px[i * 4 + c]), t = (v - a) * g + 0.015
                // past the ends it eases in, so nothing that was apart becomes one white
                let e = t > 0.94 ? 0.94 + 0.06 * (1 - exp(-(t - 0.94) / 0.06)) : t < 0.04 ? 0.04 * exp((t - 0.04) / 0.04) : t
                o.px[i * 4 + c] = PixelAdjust.decode(v + (e - v) * k)
            }
        }
        return o
    }

    /// Blotches of colour go, edges of brightness hold them.
    static func evenColors(_ p: PixelAdjust.Pixels, _ amount: Double) -> PixelAdjust.Pixels {
        let v = planes(p).map { $0.clamped() }
        var y = v[0]
        for i in 0..<y.count { y.v[i] = 0.3 * v[0].v[i] + 0.59 * v[1].v[i] + 0.11 * v[2].v[i] }
        let r = 2 + Int(amount * 8), k = Float(min(1, amount * 1.5))
        let delta = [0, 2].map { c -> MaskPlane in
            let d = MaskPlane.zip(v[c], y) { ($0 - $1) * 0.5 + 0.5 }, s = d.guided(by: y, r: r, eps: 0.003)
            return MaskPlane.zip(s, d) { ($0 - $1) * 2 * k }
        }
        var green = delta[0]
        for i in 0..<green.count { green.v[i] = -(0.3 * delta[0].v[i] + 0.11 * delta[1].v[i]) / 0.59 }      // the brightness stays
        return add([delta[0], green, delta[1]], to: p)
    }

    /// Thin straight-ish scratches and small specks that stand out from smooth surroundings.
    static func marks(_ rgb: [MaskPlane], edge: Double, sensitivity: Double) -> [Bool] {
        let w = rgb[0].w, h = rgb[0].h
        var y = rgb[0]
        for i in 0..<y.count { y.v[i] = 0.3 * rgb[0].v[i] + 0.59 * rgb[1].v[i] + 0.11 * rgb[2].v[i] }
        let r = max(1, Int((edge * 0.0012).rounded())), need = Float(0.22 - 0.17 * sensitivity)
        let bright = MaskPlane.zip(y, y.eroded(r).dilated(r), -), dark = MaskPlane.zip(y.dilated(r).eroded(r), y, -)
        // how busy the surroundings are, without the marks themselves
        let calm = MaskPlane.zip(y, bright, -), wide = r * 5
        let mean = calm.boxBlur(wide), square = calm.map { $0 * $0 }.boxBlur(wide)
        var on = [Bool](repeating: false, count: w * h)
        for m in [bright, dark] {
            // joined across corners and one-pixel gaps: a slanted scratch is one mark, not a row of steps
            let c = MaskPlane.components(MaskPlane(w: w, h: h, v: m.v.map { $0 > need ? 1 : 0 }).dilated(1).v.map { $0 > 0.5 }, w, h)
            guard !c.size.isEmpty else { continue }
            var sums = [(n: Double, x: Double, y: Double, xx: Double, yy: Double, xy: Double, busy: Double)](repeating: (0, 0, 0, 0, 0, 0, 0), count: c.size.count)
            for j in 0..<h { for i in 0..<w {
                let l = Int(c.label[j * w + i])
                guard l >= 0, l < sums.count, m.v[j * w + i] > need else { continue }
                let X = Double(i), Y = Double(j), at = j * w + i
                sums[l].n += 1; sums[l].x += X; sums[l].y += Y; sums[l].xx += X * X; sums[l].yy += Y * Y; sums[l].xy += X * Y
                sums[l].busy += Double(max(square.v[at] - mean.v[at] * mean.v[at], 0).squareRoot())
            } }
            let take = sums.map { s -> Bool in
                guard s.n > 0 else { return false }
                let mx = s.x / s.n, my = s.y / s.n, a = s.xx / s.n - mx * mx + 1 / 12.0, b = s.yy / s.n - my * my + 1 / 12.0, k = s.xy / s.n - mx * my
                let root = (((a - b) / 2) * ((a - b) / 2) + k * k).squareRoot(), long = (12 * ((a + b) / 2 + root)).squareRoot(), thin = (12 * max((a + b) / 2 - root, 0)).squareRoot()
                let busy = s.busy / s.n
                if long > max(edge * 0.03, 12), thin < Double(2 * r + 2), long > thin * 8 { return busy < 0.16 }      // a scratch
                return s.n <= Double((2 * r + 1) * (2 * r + 1)) && long < Double(4 * r + 2) && busy < 0.035          // a speck
            }
            for i in on.indices { let l = Int(c.label[i]); if l >= 0, l < take.count, take[l], m.v[i] > need { on[i] = true } }
        }
        guard on.contains(true) else { return on }
        // the soft rim belongs to the mark
        return MaskPlane(w: w, h: h, v: on.map { $0 ? 1 : 0 }).dilated(max(1, r / 2)).v.map { $0 > 0.5 }
    }

    /// The marked pixels from what is round them, the nearest first.
    static func fill(_ p: PixelAdjust.Pixels, _ on: [Bool]) -> PixelAdjust.Pixels {
        guard on.contains(true) else { return p }
        var o = p, left = on.indices.filter { on[$0] && p.px[$0 * 4 + 3] > 0 }, open = on
        let w = p.width, h = p.height
        while !left.isEmpty {
            var now: [(Int, SIMD3<Float>)] = [], later: [Int] = []
            for i in left {
                let x = i % w, y = i / w
                var s = SIMD3<Float>(), n: Float = 0
                for dy in -2...2 { for dx in -2...2 {
                    let a = x + dx, b = y + dy
                    guard a >= 0, b >= 0, a < w, b < h else { continue }
                    let j = b * w + a
                    guard !open[j], p.px[j * 4 + 3] > 0 else { continue }
                    let k = 1 / Float(dx * dx + dy * dy)
                    s += o.rgb(j) * k; n += k
                } }
                if n > 0 { now.append((i, s / n)) } else { later.append(i) }
            }
            if now.isEmpty { break }
            for (i, c) in now { o.px[i * 4] = c.x; o.px[i * 4 + 1] = c.y; o.px[i * 4 + 2] = c.z; open[i] = false }
            left = later
        }
        return o
    }
}
