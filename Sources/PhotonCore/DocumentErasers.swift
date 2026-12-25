import CoreGraphics
import CoreImage
import Foundation

// Photoshop's other two erasers (the E group). The Background Eraser takes the colour under the
// brush's centre out of a layer as it is dragged, leaving what is unlike it; the Magic Eraser takes
// out the pixels like the one clicked. Both make pixels transparent, so a Background becomes an
// ordinary layer first ("Layer 0").
//
// Neither touches the pixels: on a pixel layer the area is a fill in Clear mode, on an image layer
// it is kept in `ImageContent.eraseAreas`, beside the Eraser's strokes. The app and photon-cli
// (`doc background-eraser`, `doc magic-eraser`) work through the same calls.

/// An area an eraser took out of an image layer.
public struct EraseArea: Codable, Equatable, Hashable, Sendable {
    /// In the layer's own space, 1 = erased.
    public var area: Mask
    /// How much of it, 0…1; nil = all.
    public var opacity: Double?
    public init(area: Mask, opacity: Double = 1) { self.area = area; self.opacity = opacity >= 1 ? nil : max(0, opacity) }
}

// MARK: - Background Eraser

public final class BackgroundEraser {
    /// Which colour goes: the one under the centre all along, the one where the stroke began, or
    /// the background swatch.
    public enum Sampling: String, CaseIterable, Codable, Sendable {
        case continuous, once, backgroundSwatch
        public var label: String {
            switch self {
            case .continuous: "Continuous"
            case .once: "Once"
            case .backgroundSwatch: "Background Swatch"
            }
        }
    }

    /// Where under the brush it goes.
    public enum Limits: String, CaseIterable, Codable, Sendable {
        case discontiguous, contiguous, findEdges
        public var label: String {
            switch self {
            case .discontiguous: "Discontiguous"
            case .contiguous: "Contiguous"
            case .findEdges: "Find Edges"
            }
        }
    }

    public struct Options: Equatable, Sendable {
        public var sampling: Sampling = .continuous
        public var limits: Limits = .contiguous
        /// 1…100 %.
        public var tolerance: Double = 50
        /// Colours like the foreground one stay.
        public var protectForeground = false
        public var foreground = RGB.black
        public var background = RGB.white
        /// 0…100 %.
        public var hardness: Double = 100
        public init() {}
    }

    /// The stroke, canvas px.
    public struct Stroke: Sendable {
        public var points: [CGPoint]
        public var radius: CGFloat
        /// Pen pressure per point, when it sets the size.
        public var pressures: [Double]?
        /// Dab spacing, a fraction of the diameter.
        public var spacing: Double
        public init(points: [CGPoint], radius: CGFloat, pressures: [Double]? = nil, spacing: Double = 0.25) {
            self.points = points; self.radius = radius; self.pressures = pressures; self.spacing = spacing
        }
        func step(_ r: CGFloat) -> CGFloat { max(0.5, r * 2 * CGFloat(min(max(spacing, 0.01), 10))) }
    }

    /// The layer's pixels before the stroke.
    private let source: RGBABitmap
    public let options: Options
    /// How much of each pixel is erased so far.
    public private(set) var cover: SelectionMatte
    /// The colour being erased (0…255), once known.
    private var sample: (Float, Float, Float)?
    // one dab's working room
    private var match: [Float] = []
    private var state: [UInt8] = []
    private var stack: [Int32] = []

    public init(_ source: RGBABitmap, options: Options) {
        self.source = source
        self.options = options
        cover = SelectionMatte(width: source.width, height: source.height)
        if options.sampling == .backgroundSwatch { sample = Self.bytes(options.background) }
    }

    private static func bytes(_ c: RGB) -> (Float, Float, Float) {
        func v(_ x: Double) -> Float { Float(min(max(x, 0), 1) * 255) }
        return (v(c.r), v(c.g), v(c.b))
    }

    /// The colour at a source pixel, nil where there is none.
    private func colour(_ x: Int, _ y: Int) -> (Float, Float, Float)? {
        guard x >= 0, y >= 0, x < source.width, y < source.height else { return nil }
        let i = (y * source.width + x) * 4
        guard source.pixels[i + 3] > 0 else { return nil }
        return (Float(source.pixels[i]), Float(source.pixels[i + 1]), Float(source.pixels[i + 2]))
    }

    /// One dab at `c` (source px, top-left origin). Returns what it reached, empty when nothing.
    @discardableResult
    public func dab(_ c: CGPoint, radius: CGFloat) -> CGRect {
        let W = source.width, H = source.height, r = Float(max(radius, 0.5))
        let hx = Int(c.x.rounded(.down)), hy = Int(c.y.rounded(.down))
        let here = colour(hx, hy)
        switch options.sampling {
        case .continuous: sample = here
        case .once: if sample == nil { sample = here }
        case .backgroundSwatch: break
        }
        guard let s = sample else { return .zero }
        let x0 = max(0, Int((Float(c.x) - r - 1).rounded(.down))), x1 = min(W, Int((Float(c.x) + r + 1).rounded(.up)))
        let y0 = max(0, Int((Float(c.y) - r - 1).rounded(.down))), y1 = min(H, Int((Float(c.y) + r + 1).rounded(.up)))
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return .zero }

        let tol = Float(min(max(options.tolerance, 1), 100) / 100 * 255)
        let sharp = options.limits == .findEdges, inner = tol * (sharp ? 0.9 : 0.7)
        let fg = options.protectForeground ? Self.bytes(options.foreground) : nil
        if match.count < w * h { match = [Float](repeating: 0, count: w * h); state = [UInt8](repeating: 0, count: w * h) }
        let hard = Float(min(max(options.hardness / 100, 0), 1)), cx = Float(c.x), cy = Float(c.y)
        let connected = options.limits != .discontiguous
        // Find Edges stops where the picture itself steps
        let step = sharp ? max(8, tol * 0.35) : .infinity

        source.pixels.withUnsafeBufferPointer { px in
            match.withUnsafeMutableBufferPointer { m in
                state.withUnsafeMutableBufferPointer { st in
                    for y in 0..<h {
                        let dy = Float(y + y0) + 0.5 - cy
                        for x in 0..<w {
                            let i = y * w + x
                            st[i] = 0; m[i] = 0
                            let dx = Float(x + x0) + 0.5 - cx, d2 = dx * dx + dy * dy
                            guard d2 < (r + 0.5) * (r + 0.5) else { continue }
                            let p = ((y + y0) * W + x + x0) * 4
                            guard px[p + 3] > 0 else { continue }
                            let R = Float(px[p]), G = Float(px[p + 1]), B = Float(px[p + 2])
                            let d = max(abs(R - s.0), abs(G - s.1), abs(B - s.2))
                            guard d < tol || d == 0 else { continue }
                            var e: Float = d <= inner ? 1 : (tol - d) / (tol - inner)
                            if let fg {
                                let f = max(abs(R - fg.0), abs(G - fg.1), abs(B - fg.2))
                                if f <= 2 { continue }
                                if f <= tol { e *= min(max((f / (d + f) - 0.45) * 10, 0), 1) }     // nearer the kept colour than the erased one
                            }
                            guard e > 0 else { continue }
                            m[i] = e
                        }
                    }
                    if connected {
                        // from the centre outwards
                        let start = (min(max(hy, y0), y1 - 1) - y0) * w + min(max(hx, x0), x1 - 1) - x0
                        guard hx >= x0, hx < x1, hy >= y0, hy < y1, m[start] > 0 else { for i in 0..<(w * h) { m[i] = 0 }; return }
                        stack.removeAll(keepingCapacity: true)
                        stack.append(Int32(start)); st[start] = 1
                        while let top = stack.popLast() {
                            let i = Int(top), x = i % w, y = i / w
                            let p = ((y + y0) * W + x + x0) * 4
                            @inline(__always) func go(_ j: Int, _ q: Int) {
                                guard st[j] == 0, m[j] > 0 else { return }
                                if sharp {
                                    let a = abs(Int(px[p]) - Int(px[q])), b = abs(Int(px[p + 1]) - Int(px[q + 1])), c = abs(Int(px[p + 2]) - Int(px[q + 2]))
                                    guard Float(max(a, b, c)) <= step else { return }
                                }
                                st[j] = 1
                                stack.append(Int32(j))
                            }
                            if x > 0 { go(i - 1, p - 4) }
                            if x < w - 1 { go(i + 1, p + 4) }
                            if y > 0 { go(i - w, p - W * 4) }
                            if y < h - 1 { go(i + w, p + W * 4) }
                        }
                        for i in 0..<(w * h) where st[i] == 0 { m[i] = 0 }
                    }
                }
            }
        }
        cover.values.withUnsafeMutableBufferPointer { o in
            match.withUnsafeBufferPointer { m in
                for y in 0..<h {
                    let dy = Float(y + y0) + 0.5 - cy, row = (y + y0) * W + x0
                    for x in 0..<w where m[y * w + x] > 0 {
                        let dx = Float(x + x0) + 0.5 - cx, d = (dx * dx + dy * dy).squareRoot(), t = d / r
                        // the tip: full to its hardness, then falling to its edge, which is a pixel soft
                        var k = min(max(r - d + 0.5, 0), 1)
                        if hard < 1, t > hard { k = min(k, max(0, (1 - t) / (1 - hard))) }
                        let e = m[y * w + x] * k
                        if e > o[row + x] { o[row + x] = e }
                    }
                }
            }
        }
        return CGRect(x: x0, y: y0, width: w, height: h)
    }

    // MARK: On a document

    /// What `stroke` erases from `layer`, canvas-normalised and frozen into `package`; nil when nothing.
    public static func area(_ stroke: Stroke, options: Options, layer: UUID, selection: Mask?, doc d: PhotonDocument,
                            renderer: DocumentRenderer, package: DocumentPackage) throws -> Mask? {
        guard let f = stroke.points.first else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height)
        var box = CGRect(origin: f, size: .zero)
        for p in stroke.points { box = box.union(CGRect(origin: p, size: .zero)) }
        box = box.insetBy(dx: -stroke.radius - 2, dy: -stroke.radius - 2).integral.intersection(canvas)
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return nil }
        let ci = CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height)
        // the layer as it is, at full size, where the stroke goes
        let img = renderer.render(d, layers: [layer], scale: 1).cropped(to: ci)
        let src = RGBABitmap(ciImage: img.composited(over: CIImage(color: .clear).cropped(to: ci)), colorSpace: d.canvas.colorSpace.cgSpace)
        let e = BackgroundEraser(src, options: options)
        e.run(stroke, offset: box.origin)
        if let selection, !DocumentSelection.isAll(selection) {
            let sel = DocumentSelection.image(selection, width: d.canvas.width, height: d.canvas.height, rasters: DocumentSelection.rasters(package)).cropped(to: ci)
            let m = SelectionMatte(SelectionBitmap(sel.transformed(by: CGAffineTransform(translationX: -ci.minX, y: -ci.minY)), width: src.width, height: src.height))
            for i in e.cover.values.indices { e.cover.values[i] *= m.values[i] }
        }
        guard e.cover.bounds(threshold: 1 / 512) != nil else { return nil }
        let id = try DocumentSelection.freeze(e.cover.bitmap(deep: package.deepMasks), into: package)
        // kept only where the stroke went
        let at = CGAffineTransform(a: box.width / canvas.width, b: 0, c: 0, d: box.height / canvas.height, tx: box.minX / canvas.width, ty: box.minY / canvas.height)
        return Mask(base: 0, items: [MaskItem(.add, .raster(id: MaskRasterPlacement.moved(id, by: at)))])
    }

    /// The whole stroke, its points less `offset`.
    public func run(_ s: Stroke, offset: CGPoint = .zero) {
        var d = PaintRaster.Dabber(spacing: s.step(s.radius))
        for (i, p) in s.points.enumerated() {
            let pressure = s.pressures.flatMap { i < $0.count ? $0[i] : nil } ?? 1
            for (c, k) in d.add(CGPoint(x: p.x - offset.x, y: p.y - offset.y), pressure: CGFloat(pressure)) { dab(c, radius: s.radius * k) }
        }
    }

    /// The dabs of a stroke that is still being drawn, for the app's preview.
    public static func dabber(_ s: Stroke, scale: CGFloat) -> PaintRaster.Dabber { .init(spacing: s.step(s.radius * scale)) }

    /// `cover` in `r` (px, top-left origin) as a grey picture.
    public func coverImage(_ r: CGRect) -> CGImage? {
        let a = r.integral.intersection(CGRect(x: 0, y: 0, width: cover.width, height: cover.height))
        guard !a.isEmpty, let ctx = CGContext(data: nil, width: Int(a.width), height: Int(a.height), bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = ctx.bytesPerRow, w = Int(a.width), x0 = Int(a.minX), y0 = Int(a.minY)
        cover.values.withUnsafeBufferPointer { v in
            for y in 0..<Int(a.height) {
                let from = (y0 + y) * cover.width + x0
                for x in 0..<w { p[y * row + x] = UInt8(v[from + x] * 255 + 0.5) }
            }
        }
        return ctx.makeImage()
    }
}

// MARK: - Taking an area out of a layer

public enum DocumentErasers {
    public enum Refusal: LocalizedError, Equatable {
        case noLayer, notPixels(String, tool: String), locked(String, tool: String), transparencyLocked(String, tool: String)
        public var errorDescription: String? {
            switch self {
            case .noLayer: "Select a layer first."
            case .notPixels(let n, let t): "Could not use the \(t) because the layer “\(n)” isn't made of pixels. Rasterize it first."
            case .locked(let n, let t): "Could not use the \(t) because the layer “\(n)” is locked."
            case .transparencyLocked(let n, let t): "Could not use the \(t) because the layer “\(n)” has its transparent pixels locked."
            }
        }
    }

    /// Why `tool` can't erase layer `id`, or nil when it can.
    public static func refusal(_ id: UUID?, tool: String, in d: PhotonDocument) -> Refusal? {
        guard let id, let l = d.layer(id) else { return .noLayer }
        if l.locks.all || !l.isBackground && !l.locks.canPaint { return .locked(l.name, tool: tool) }
        switch l.content {
        case .paint, .image: return nil
        default: return l.isPlainBackground ? nil : .notPixels(l.name, tool: tool)
        }
    }

    /// Takes `area` (canvas-normalised) out of layer `id`. The Background becomes "Layer 0" first.
    /// With `locked` (the Magic Eraser), a pixel layer whose transparent pixels are locked gets that
    /// colour instead; without it (the Background Eraser), the lock doesn't count, as in Photoshop.
    public static func erase(_ area: Mask, opacity: Double = 1, layer id: UUID, locked: RGB? = nil, tool: String,
                             in d: inout PhotonDocument, package: DocumentPackage) throws {
        if let no = refusal(id, tool: tool, in: d) { throw no }
        let o = min(max(opacity, 0), 1)
        if d.layer(id)?.isBackground == true {
            DocumentLayerOps.paintableBackground(id, in: &d)
            DocumentLayerOps.convertBackground(in: &d)
        }
        guard let l = d.layer(id) else { throw Refusal.noLayer }
        if l.locks.transparency, let locked {
            guard case .paint = l.content else { throw Refusal.transparencyLocked(l.name, tool: tool) }
            _ = try DocumentSelection.paintFill(area, color: locked, opacity: o, layer: id, in: &d, package: package, preserveTransparency: true)
            return
        }
        let own = try place(area, in: DocumentMaskSpace(layer: l, in: d, linked: true), canvas: d.size, package: package)
        d.update(id) { l in
            switch l.content {
            case .paint(var p):
                p.items.append(.fill(PaintFill(color: .black, area: own, opacity: o, how: .clear)))
                l.content = .paint(p)
            case .image(var i):
                i.eraseAreas = (i.eraseAreas ?? []) + [EraseArea(area: own, opacity: o)]
                l.content = .image(i)
            default: break
            }
        }
    }

    /// The area in a layer's own space: its raster stays as it is and only its place changes, unless
    /// the layer is bent.
    static func place(_ m: Mask, in space: DocumentMaskSpace, canvas: CGSize, package: DocumentPackage) throws -> Mask {
        guard !space.isCanvas, !space.isBent, m.base == 0 else { return try DocumentSelection.mask(m, in: space, canvas: canvas, package: package) }
        let t = CGAffineTransform(scaleX: canvas.width, y: canvas.height).concatenating(space.fromCanvas)
            .concatenating(CGAffineTransform(scaleX: 1 / max(space.size.width, 1), y: 1 / max(space.size.height, 1)))
        var o = m
        for i in o.items.indices {
            guard case .raster(let id) = o.items[i].shape else { return try DocumentSelection.mask(m, in: space, canvas: canvas, package: package) }
            o.items[i].shape = .raster(id: MaskRasterPlacement.moved(id, by: t))
        }
        return o
    }

    /// A Background Eraser stroke. False when it found nothing to erase.
    @discardableResult
    public static func backgroundErase(_ s: BackgroundEraser.Stroke, options: BackgroundEraser.Options, layer: UUID, selection: Mask?,
                                       in d: inout PhotonDocument, renderer: DocumentRenderer, package: DocumentPackage) throws -> Bool {
        if let no = refusal(layer, tool: "background eraser", in: d) { throw no }
        guard let a = try BackgroundEraser.area(s, options: options, layer: layer, selection: selection, doc: d, renderer: renderer, package: package) else { return false }
        try erase(a, layer: layer, tool: "background eraser", in: &d, package: package)
        return true
    }

    /// A Magic Eraser click at canvas px `p`. False when there was nothing there.
    @discardableResult
    public static func magicErase(at p: CGPoint, options: PaintBucket.Options, opacity: Double = 1, layer: UUID, background: RGB, selection: Mask?,
                                  in d: inout PhotonDocument, renderer: DocumentRenderer, package: DocumentPackage) throws -> Bool {
        if let no = refusal(layer, tool: "magic eraser", in: d) { throw no }
        guard let a = try PaintBucket.area(at: p, layer: layer, selection: selection, options: options, doc: d, renderer: renderer, package: package) else { return false }
        try erase(a, opacity: opacity, layer: layer, locked: background, tool: "magic eraser", in: &d, package: package)
        return true
    }
}
