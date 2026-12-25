import CoreGraphics
import CoreImage
import Foundation

/// Edit ▸ Auto-Blend Layers…: each selected layer gets a mask that shows it only where it is the
/// best of them. Panorama leads the edge between two pictures along where they differ least (Photo
/// Merge's seams, PhotoMergePano.swift); Stack Images shows the sharpest layer at each place
/// (AutoBlendFocus.swift). Nothing is thrown away: the masks can be painted on or deleted.
///
/// Seamless Tones and Colors changes pixels, as in Photoshop: the layers' brightness and colour are
/// evened out so that the edges disappear (AutoBlendTones.swift). Layers that already match are left alone.
public enum AutoBlend {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case panorama, stack
        public var label: String { self == .panorama ? "Panorama" : "Stack Images" }
    }

    public struct Options: Codable, Equatable, Sendable {
        public var method: Method
        public var seamlessTones = true
        public var fill = false
        public init(method: Method = .panorama, seamlessTones: Bool = true, fill: Bool = false) {
            self.method = method; self.seamlessTones = seamlessTones; self.fill = fill
        }
    }

    public struct Result: Sendable {
        /// The layers that got a mask, bottom first.
        public var masked: [UUID] = []
        /// Those whose pixels were changed to match.
        public var toned: [UUID] = []
        /// The merged layer with the transparent areas filled, if there were any.
        public var filled: UUID?
        /// What was filled, for the selection it leaves.
        public var selection: Mask?
    }

    public static func refusal(_ ids: [UUID], in doc: PhotonDocument) -> String? {
        if let no = AutoAlign.modeRefusal(doc.canvas, "Auto-Blend Layers") { return no }
        let ls = ids.compactMap { doc.layer($0) }
        guard ls.count > 1 else { return "Select two or more layers to blend." }
        for l in ls {
            switch l.content {
            case .paint, .image: if l.isArtboard { return "“\(l.name)” is an artboard; Auto-Blend Layers works on pixel layers and smart objects." }
            default: return "“\(l.name)” isn't a pixel layer or a smart object, so there is no picture in it to blend."
            }
            if l.isBackground { return "The Background can't have a mask. Double-click it to make it a layer first." }
            if !l.locks.canPaint { return "“\(l.name)” is locked." }
        }
        return nil
    }

    /// What the dialog starts with: Stack Images when the layers lie on top of each other, else Panorama.
    public static func suggested(_ ids: [UUID], in doc: PhotonDocument) -> Method {
        let b = ids.compactMap { doc.layer($0) }.compactMap { doc.bounds(of: $0) }
        guard let first = b.first, let small = b.map({ $0.width * $0.height }).min(), small > 0 else { return .panorama }
        let all = b.reduce(first) { $0.intersection($1) }
        return !all.isNull && all.width * all.height > 0.8 * small ? .stack : .panorama
    }

    /// Longest edge the masks are worked out at; past it their edges are drawn smooth at full size.
    static let planEdge: CGFloat = 2048

    @discardableResult
    public static func blend(_ ids: [UUID], options o: Options, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                             cancelled: () -> Bool = { false }) throws -> Result {
        if let no = refusal(ids, in: doc) { throw AutoAlign.Failure(no) }
        var d = doc, out = Result()
        let set = Set(ids), layers = d.allLayers.filter { set.contains($0.id) }             // bottom first
        var frame = layers.compactMap { d.bounds(of: $0) }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: 0.001, dy: 0.001).integral
        guard !frame.isNull, frame.width >= 2, frame.height >= 2, frame.width.isFinite, frame.height.isFinite else {
            throw AutoAlign.Failure("There is nothing in the layers to blend.")
        }
        // whole cells of f × f px, so nothing is resampled on the way down when it fits
        let f = max(1, Int((max(frame.width, frame.height) / planEdge).rounded(.up)))
        let w = max(1, Int((frame.width / CGFloat(f)).rounded(.up))), h = max(1, Int((frame.height / CGFloat(f)).rounded(.up)))

        frame.size = CGSize(width: w * f, height: h * f)

        // each layer alone: its pixels and where it has any, its own mask counted
        func picture(_ l: DocLayer, _ scale: CGFloat) -> CIImage {
            var s = l.ownPixels(filters: true)
            s.mask = l.mask; s.vectorMask = l.vectorMask
            return renderer.render(d.holding([s]).canvas(on: frame), layers: [s.id], scale: scale)
        }
        var planes: [PanoMerge.Plane] = [], small: [MergePixels] = []
        let cells = CGRect(x: 0, y: 0, width: w, height: h)
        let toneScale = min(1, AutoBlendTones.edge / CGFloat(max(w, h)))
        for l in layers {
            if cancelled() { throw CancellationError() }
            autoreleasepool {
                let p = MergePixels(picture(l, 1 / CGFloat(f)).composited(over: CIImage(color: .clear)).cropped(to: cells))
                planes.append(PanoMerge.plane(p))
                if o.seamlessTones { small.append(toneScale < 1 ? AutoBlendTones.reduced(p, to: toneScale) : p) }
            }
        }
        guard planes.contains(where: { $0.valid.contains(true) }) else { throw AutoAlign.Failure("There is nothing in the layers to blend.") }

        // who shows where
        var label: [Int]
        switch o.method {
        case .panorama:
            label = PanoMerge.initialLabels(planes, w: w, h: h)
            _ = PanoMerge.refineSeams(&label, planes, gains: PanoMerge.exposureGains(planes), w: w, h: h)
        case .stack:
            label = try AutoBlendFocus.labels(planes, w: w, h: h, cell: f, frame: frame, cancelled: cancelled) { picture(layers[$0], 1) }
        }
        // cells next to the end of the very layer that shows there
        var ends = [Bool](repeating: false, count: w * h)
        for (i, p) in planes.enumerated() {
            let near = CAMask.dilate(p.valid.map { !$0 }, width: w, height: h, radius: 3)
            for k in ends.indices where label[k] == i && near[k] { ends[k] = true }
        }
        planes = []
        spread(&label, w: w, h: h)
        if cancelled() { throw CancellationError() }

        // even tones first: the masks are the same whatever the pixels are
        if o.seamlessTones {
            let gw = small[0].w, gh = small[0].h
            var l2 = [Int](repeating: 0, count: gw * gh)
            for y in 0..<gh { for x in 0..<gw { l2[y * gw + x] = label[min(h - 1, (y * h + h / 2) / gh) * w + min(w - 1, (x * w + w / 2) / gw)] } }
            let tones = AutoBlendTones.solve(small, label: l2)
            small = []
            for (l, t) in zip(layers, tones) {
                guard let t else { continue }
                if cancelled() { throw CancellationError() }
                try AutoBlendTones.apply(t, to: l, frame: frame, cellsOver: CGSize(width: CGFloat(w * f), height: CGFloat(h * f)), in: &d, renderer: renderer)
                out.toned.append(l.id)
            }
        }

        for (i, l) in layers.enumerated() {
            if cancelled() { throw CancellationError() }
            try autoreleasepool {
                let grey = shape(label, i, ends: ends, w: w, h: h)
                try addMask(grey, w: w, h: h, cell: f, frame: frame, to: l.id, in: &d, package: renderer.package)
            }
            out.masked.append(l.id)
        }

        if o.fill, let f = try fillTransparent(ids, in: &d, renderer: renderer) { out.filled = f.layer; out.selection = f.selection }
        doc = d
        return out
    }

    // MARK: Masks

    /// Cells no layer covers go to the nearest that has a layer: a picture's own edge isn't cut by its mask.
    static func spread(_ label: inout [Int], w: Int, h: Int) {
        guard label.contains(-1), label.contains(where: { $0 >= 0 }) else { return }
        var d = label.map { $0 >= 0 ? Int32(0) : Int32(1 << 28) }
        label.withUnsafeMutableBufferPointer { l in d.withUnsafeMutableBufferPointer { d in
            func take(_ i: Int, _ j: Int, _ c: Int32) { if d[j] + c < d[i] { d[i] = d[j] + c; l[i] = l[j] } }
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                if x > 0 { take(i, i - 1, 3) }
                if y > 0 { take(i, i - w, 3); if x > 0 { take(i, i - w - 1, 4) }; if x + 1 < w { take(i, i - w + 1, 4) } }
            } }
            for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                if x + 1 < w { take(i, i + 1, 3) }
                if y + 1 < h { take(i, i + w, 3); if x + 1 < w { take(i, i + w + 1, 4) }; if x > 0 { take(i, i + w - 1, 4) } }
            } }
        } }
    }

    /// Layer `i`'s mask: its own cells, and three more under the layers above it, so that along the
    /// edge, where the upper one is part see-through, the lower one is there in full. Where the lower
    /// one ends there (`ends`) and can't be, the upper one goes three further.
    static func shape(_ label: [Int], _ i: Int, ends: [Bool], w: Int, h: Int) -> [Float] {
        let mine = label.map { $0 == i }
        let near = CAMask.dilate(mine, width: w, height: h, radius: 3)
        var m = [Float](repeating: 0, count: w * h)
        for k in m.indices where mine[k] || (near[k] && (label[k] > i || ends[k])) { m[k] = 1 }
        // ¼ ½ ¼ both ways; made steep again at full size
        var t = m
        for y in 0..<h { for x in 0..<w { let k = y * w + x; t[k] = 0.5 * m[k] + 0.25 * (m[x > 0 ? k - 1 : k] + m[x + 1 < w ? k + 1 : k]) } }
        for y in 0..<h { for x in 0..<w { let k = y * w + x; m[k] = 0.5 * t[k] + 0.25 * (t[y > 0 ? k - w : k] + t[y + 1 < h ? k + w : k]) } }
        return m
    }

    /// A picture of cells laid over `frame` on the canvas (Core Image, y up), its edge carried on outwards.
    static func onCanvas(_ img: CIImage, size: CGSize, frame: CGRect, canvasHeight H: CGFloat) -> CIImage {
        img.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: size.width / img.extent.width, y: size.height / img.extent.height))
            .transformed(by: CGAffineTransform(translationX: frame.minX, y: H - frame.minY - size.height))
            .cropped(to: CGRect(x: frame.minX, y: H - frame.maxY, width: frame.width, height: frame.height).insetBy(dx: -64, dy: -64))
    }

    static func addMask(_ m: [Float], w: Int, h: Int, cell f: Int, frame: CGRect, to id: UUID, in d: inout PhotonDocument, package: DocumentPackage) throws {
        guard let l = d.layer(id) else { return }
        var kept = l.mask
        if kept?.enabled == false { kept = nil }                                            // a switched off mask counts for nothing
        let space = DocumentMaskSpace(layer: l, in: d, linked: kept?.linked ?? true), H = CGFloat(d.canvas.height)
        let cells = PanoMerge.maskImage(m, w: w, h: h, to: CGSize(width: w, height: h))
        let onCanvas = onCanvas(cells, size: CGSize(width: w * f, height: h * f), frame: frame, canvasHeight: H)
        let rect = CGRect(x: 0, y: 0, width: max(1, space.size.width.rounded()), height: max(1, space.size.height.rounded()))
        let there = space.pull(onCanvas, canvasHeight: H, scale: 1, k: 1, rect: rect)
        guard let hard = kernels.steep.apply(extent: rect, arguments: [there, Float(1.5) * Float(f)]) else { return }
        let item = MaskShape.raster(id: try package.freezeMask(hard.cropped(to: rect)))
        d.update(id) { x in
            if var had = kept {                                                             // what is in both
                had.mask.items.append(MaskItem(.subtract, item, inverted: true))
                x.mask = had
            } else {
                x.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, item)]), linked: true)
            }
        }
    }

    // MARK: Content Aware Fill Transparent Areas

    /// The layers merged into a new one above them with the canvas's transparent areas filled; the
    /// layers themselves stay. nil when there is nothing to fill.
    static func fillTransparent(_ ids: [UUID], in d: inout PhotonDocument, renderer: DocumentRenderer) throws -> (layer: UUID, selection: Mask)? {
        let set = Set(ids)
        guard let top = d.allLayers.last(where: { set.contains($0.id) }), let (img, hole) = filled(ids: set, in: d, renderer: renderer) else { return nil }
        let layer = try ContentAwareDocument.bitmapLayer(img, name: top.name + " (merged)", in: d, renderer: renderer)
        d.insert(layer, above: top.id)
        return (layer.id, Mask(base: 0, items: [MaskItem(.add, .raster(id: try renderer.package.freezeMask(hole)))]))
    }

    /// The layers together with their transparent areas filled, and those areas (white); nil when there are none.
    static func filled(ids: Set<UUID>, in d: PhotonDocument, renderer: DocumentRenderer) -> (CIImage, CIImage)? {
        let canvas = d.canvasRect, img = renderer.render(d, layers: ids, scale: 1).cropped(to: canvas)
        let k = min(1, 1600 / max(canvas.width, canvas.height))
        let lw = max(1, Int((canvas.width * k).rounded())), lh = max(1, Int((canvas.height * k).rounded()))
        let low = MergePixels(renderer.render(d, layers: ids, scale: k).composited(over: CIImage(color: .clear)).cropped(to: CGRect(x: 0, y: 0, width: lw, height: lh)))
        let valid = PanoMerge.plane(low).valid, holes = valid.lazy.filter { !$0 }.count
        guard holes > max(4, valid.count / 100_000), holes < valid.count else { return nil }
        let out = PanoMerge.fillEdges(img, valid: valid, lw: lw, lh: lh, canvas: canvas.size)
        let hole = PanoMerge.maskImage(valid.map { $0 ? 0 : 1 }, w: lw, h: lh, to: canvas.size)
        return (out, kernels.steep.apply(extent: canvas, arguments: [hole, Float(2)]) ?? hole)
    }

    // MARK: Kernels

    struct Kernels { let steep: CIColorKernel, tone: CIColorKernel }
    static let kernels: Kernels = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // a soft edge made steep about its middle
        [[stitchable]] float4 blendSteep(coreimage::sample_t m, float gain) {
            float v = clamp((m.r - 0.5) * gain + 0.5, 0.0, 1.0);
            return float4(v, v, v, 1.0);
        }
        // light times the layer's gain, then the correction field in perceptual values
        [[stitchable]] float4 blendTone(coreimage::sample_t s, coreimage::sample_t field, float3 gain) {
            if (s.a < 1e-5) { return s; }
            float3 v = s.rgb / s.a * gain;
            v = sign(v) * pow(abs(v), float3(1.0 / 2.2)) + field.rgb;
            v = sign(v) * pow(abs(v), float3(2.2));
            return float4(v * s.a, s.a);
        }
        """
        let ks = try! CIKernel.kernels(withMetalString: src)
        func k(_ n: String) -> CIColorKernel { ks.first { $0.name == n } as! CIColorKernel }
        return Kernels(steep: k("blendSteep"), tone: k("blendTone"))
    }()
}
