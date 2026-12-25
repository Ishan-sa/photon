import CoreGraphics
import CoreImage
import Foundation

/// The Perspective Crop tool: four corners marked on something that's really a rectangle (a
/// painting, a screen, a façade) become the canvas, squared up. Layers keep their content and are
/// placed in perspective, so what's past the edges is still there. The app and `photon doc crop
/// --corners` share this.
public struct PerspectiveCrop: Sendable {
    /// Top-left, top-right, bottom-right, bottom-left (canvas px); they may be off the canvas.
    public var quad: [CGPoint]
    /// The options bar's width, height and resolution (`CropSpec.Mode.size`); empty = the area's own size.
    public var spec: CropSpec

    public init(_ quad: [CGPoint], spec: CropSpec = CropSpec(.size)) { self.quad = quad; self.spec = spec }

    public enum Failure: LocalizedError, Equatable {
        case shape, artboards
        case drawing(String)
        public var errorDescription: String? {
            switch self {
            case .shape: "The four corners have to make a shape without a dent or a crossing, at least a pixel a side."
            case .artboards: "Perspective Crop doesn't work on a document with artboards."
            case .drawing(let n): "“\(n)” couldn't be drawn in perspective."
            }
        }
    }

    // MARK: Geometry

    /// Four points marked in any order, as top-left, top-right, bottom-right, bottom-left. Nil when
    /// they don't make a convex shape.
    public static func ordered(_ p: [CGPoint]) -> [CGPoint]? {
        guard p.count == 4 else { return nil }
        let c = CGPoint(x: p.map(\.x).reduce(0, +) / 4, y: p.map(\.y).reduce(0, +) / 4)
        // clockwise on screen, from the corner that's most up and to the left
        let round = p.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }
        let first = round.indices.min { (round[$0].x - c.x) + (round[$0].y - c.y) < (round[$1].x - c.x) + (round[$1].y - c.y) } ?? 0
        let q = (0..<4).map { round[(first + $0) % 4] }
        return isUsable(q) ? q : nil
    }

    public static func isUsable(_ q: [CGPoint]) -> Bool {
        guard q.count == 4, q.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), Quad.isConvex(q) else { return false }
        return (0..<4).allSatisfy { hypot(q[$0].x - q[($0 + 1) % 4].x, q[$0].y - q[($0 + 1) % 4].y) >= 1 }
    }

    /// The size the area comes out at with the fields empty: the longer of each two facing sides, so
    /// nothing in it gets fewer pixels than it had.
    public static func naturalSize(_ q: [CGPoint]) -> CGSize {
        func side(_ a: Int, _ b: Int) -> CGFloat { hypot(q[a].x - q[b].x, q[a].y - q[b].y) }
        return CGSize(width: max(1, max(side(0, 1), side(3, 2)).rounded()), height: max(1, max(side(0, 3), side(1, 2)).rounded()))
    }

    public func output(ppi: Double) -> CropSpec.Output {
        let n = Self.naturalSize(quad)
        return spec.output(boxWidth: Double(n.width), boxHeight: Double(n.height), ppi: ppi)
    }

    /// Canvas px → px of a `size` canvas the area fills; w is above 0 on the area's side of the horizon.
    static func map(_ quad: [CGPoint], to size: CGSize) -> Matrix3? {
        guard isUsable(quad), let back = Matrix3.rect(CGRect(origin: .zero, size: size), to: quad) else { return nil }
        let H = back.inverse()
        guard H.m.allSatisfy(\.isFinite) else { return nil }
        let c = CGPoint(x: quad.map(\.x).reduce(0, +) / 4, y: quad.map(\.y).reduce(0, +) / 4)
        return H.apply(Double(c.x), Double(c.y)).w < 0 ? Matrix3(H.m.map { -$0 }) : H
    }

    /// The quad with side `i` (0 top, 1 right, 2 bottom, 3 left) moved so it goes through `p`: its
    /// ends slide along the sides beside it, so the perspective stays. Nil when it would fold.
    public static func movingSide(_ i: Int, of q: [CGPoint], through p: CGPoint) -> [CGPoint]? {
        let a = i % 4, b = (i + 1) % 4, before = (i + 3) % 4, after = (i + 2) % 4
        guard let H = map(q, to: CGSize(width: 1, height: 1)), let at = H.map(p) else { return nil }
        // in the squared-up plane the side stays level or upright
        var ends = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        if i % 2 == 0 { ends[a].y = at.y; ends[b].y = at.y } else { ends[a].x = at.x; ends[b].x = at.x }
        let back = H.inverse()
        guard let x = back.map(ends[a]), let y = back.map(ends[b]) else { return nil }
        var out = q
        out[a] = x; out[b] = y; out[before] = q[before]; out[after] = q[after]
        // not past the side across from it
        guard isUsable(out), cross(out) * cross(q) > 0 else { return nil }
        return out
    }

    private static func cross(_ q: [CGPoint]) -> CGFloat { (q[1].x - q[0].x) * (q[2].y - q[1].y) - (q[1].y - q[0].y) * (q[2].x - q[1].x) }

    // MARK: Cropping

    public struct Result: Sendable {
        public var doc: PhotonDocument
        /// Old canvas px → new canvas px.
        public var map: Matrix3
        /// Layers that had to become pixels: Healing and Clone layers, and ones reaching past the horizon.
        public var rasterized: [UUID] = []
        fileprivate var natural: Matrix3
        fileprivate var old: PhotonDocument
        fileprivate var size: CGSize

        /// A selection of the old canvas on the new one; nil when nothing of it is left.
        public func selection(_ m: Mask, package: DocumentPackage) throws -> Mask? {
            let n = try Carrier(old: old, H: natural, size: size, renderer: DocumentRenderer(package: package)).mask(LayerMask(m, linked: false)).mask
            return DocumentSelection.bounds(n, canvas: doc.size, rasters: DocumentSelection.rasters(package)) == nil ? nil : n
        }
    }

    public func apply(to doc: PhotonDocument, renderer: DocumentRenderer) throws -> Result {
        guard !doc.hasArtboards else { throw Failure.artboards }
        let size = Self.naturalSize(quad)
        guard let H = Self.map(quad, to: size) else { throw Failure.shape }
        var c = Carrier(old: doc, H: H, size: size, renderer: renderer)
        var d = try c.document()
        let out = output(ppi: doc.canvas.ppi)
        if !spec.isEmpty {
            d = DocumentOps.resizeImage(d, width: out.width, height: out.height)
            d.canvas.ppi = out.ppi
        }
        let k = Matrix3.scale(Double(d.size.width / size.width), Double(d.size.height / size.height))
        return Result(doc: d, map: k * H, rasterized: c.rasterized, natural: H, old: doc, size: size)
    }

    /// Everything on the old canvas, placed on the new one.
    private struct Carrier {
        let old: PhotonDocument
        let H: Matrix3
        let size: CGSize
        let renderer: DocumentRenderer
        var rasterized: [UUID] = []

        init(old: PhotonDocument, H: Matrix3, size: CGSize, renderer: DocumentRenderer) {
            self.old = old; self.H = H; self.size = size; self.renderer = renderer
        }

        private var canvas: DocCanvas { var c = old.canvas; c.width = Int(size.width); c.height = Int(size.height); return c }
        /// The affine map nearest to the crop in the middle of the area, for things that can only turn.
        private var nearest: CanvasRemap {
            let c = H.inverse().map(CGPoint(x: size.width / 2, y: size.height / 2)) ?? .zero
            return CanvasRemap(map: H.tangent(at: c), oldSize: old.size, newSize: size)
        }

        mutating func document() throws -> PhotonDocument {
            var d = old
            d.canvas = canvas
            d.layers = []
            for l in old.layers { d.layers.append(try layer(l)) }
            d.guides = []                                         // straight guides don't fit a picture that was tilted
            d.savedSelections = try old.savedSelections.map { var s = $0; s.mask = try mask(LayerMask($0.mask, linked: false)).mask; return s }
            d.slices = old.slices.compactMap { s in
                let r = s.rect, q = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].compactMap { H.map($0) }
                let b = q.count == 4 ? Quad.bounds(q).intersection(CGRect(origin: .zero, size: size)).integral : .null
                guard !b.isNull, b.width >= 1, b.height >= 1 else { return nil }
                var t = s; t.rect = b; return t
            }
            d.moveRemarks { p in H.map(p).flatMap { CGRect(origin: .zero, size: size).contains($0) ? $0 : nil } }
            d.movePlanes(from: old.size) { H.map($0) }
            d.paths = old.paths.map { var p = $0; p.path = path(p.path); return p }
            d.workPath = old.workPath.map(path)
            // where the comps had the layers was on the picture before it was tilted
            d.comps = old.comps.map { var c = $0; c.capture(d, .position); c.position = false; return c }
            d.lastState = nil; d.compLook = nil
            // where the keyframes had them too: they stay as they are now
            d.video = old.video
            for i in (d.video?.tracks ?? []).indices { d.video!.tracks[i].transform = [] }
            if var a = old.animation {
                let now = LayerComp(name: "", of: d)
                for i in a.frames.indices { var c = LayerComp(states: a.frames[i].layers); c.capture(d, .position); a.frames[i].layers = i == a.currentIndex ? now.layers : c.layers }
                d.animation = a
            }
            return d
        }

        private mutating func layer(_ l: DocLayer) throws -> DocLayer {
            var n = l
            var placed = false
            if let t = l.content.transform {
                placed = true
                if let u = placement(t, content: DocumentRenderer.contentSize(of: l, in: old)) { n.content.transform = u } else { return try pixels(of: l) }
            }
            switch l.content {
            case .group(var g):
                g.children = try g.children.map { try layer($0) }
                n.content = .group(g)
            case .adjustment(.retouch(let r)):
                return try healed(l, r)
            case .fill(var f):
                if case .gradient(var gr) = f.kind { gr.angle = nearest.apply(gradientAngle: gr.angle); f.kind = .gradient(gr) }
                n.content = .fill(f)
            default: break
            }
            // linked masks of placed layers are in the layer's own space; the rest are on the canvas
            if let m = l.mask, !(placed && m.linked) { n.mask = try mask(m) }
            if let m = l.filterMask, !(placed && m.linked) { n.filterMask = try mask(m) }
            if var v = l.vectorMask, !(placed && v.linked) { v.path = path(v.path); n.vectorMask = v }
            return n
        }

        /// The placement in perspective; nil when part of the layer is past the horizon, or so near it
        /// that it would be drawn enormous.
        private func placement(_ t: LayerTransform, content: CGSize) -> LayerTransform? {
            guard content.width > 0, content.height > 0 else { return t.applying(nearest.map) }
            let q = t.corners(content: content).compactMap { H.map($0) }
            guard q.count == 4, Quad.isConvex(q) else { return nil }
            let b = Quad.bounds(q), most = 40 * max(size.width, size.height)
            guard b.width <= most, b.height <= most else { return nil }
            let u = t.applying(H, content: content)
            // settled where it should be (a placement that can't be made comes back unchanged)
            return zip(u.corners(content: content), q).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.5 } ? u : nil
        }

        func mask(_ m: LayerMask) throws -> LayerMask {
            try DocumentMaskOps.convert(m, from: DocumentMaskSpace(size: old.size, projective: H, near: nearest.map), to: DocumentMaskSpace(canvas: canvas),
                                        canvas: size, package: renderer.package)
        }

        /// Points past the horizon are pulled back to just before it, along the way to the middle of the area.
        private func path(_ v: VectorPath) -> VectorPath {
            let c = H.inverse().map(CGPoint(x: size.width / 2, y: size.height / 2)) ?? .zero
            let wc = H.apply(Double(c.x), Double(c.y)).w, least = wc * 0.02
            func near(_ p: CGPoint) -> CGPoint {
                let w = H.apply(Double(p.x), Double(p.y)).w
                guard w < least else { return p }
                let t = CGFloat((wc - least) / (wc - w))           // w changes evenly along a line
                return CGPoint(x: c.x + (p.x - c.x) * t, y: c.y + (p.y - c.y) * t)
            }
            var out = v
            for i in out.subpaths.indices {
                for j in out.subpaths[i].nodes.indices {
                    let n = out.subpaths[i].nodes[j]
                    out.subpaths[i].nodes[j].anchor = near(n.anchor)
                    out.subpaths[i].nodes[j].inHandle = near(n.inHandle)
                    out.subpaths[i].nodes[j].outHandle = near(n.outHandle)
                }
            }
            return out.applying(H)
        }

        // MARK: As pixels

        /// `img` (the old canvas, y up) as a bitmap covering the new canvas.
        private func content(_ img: CIImage, name: String) throws -> LayerContent {
            let toCI = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
            let fromCI = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: old.size.height)
            let ext = CGRect(origin: .zero, size: size)
            let warped = img.keepingInk {
                DocWarp.apply($0, Matrix3(toCI) * H * Matrix3(fromCI), extent: ext, sourceRect: CGRect(origin: .zero, size: old.size))
                    .composited(over: CIImage(color: .clear).cropped(to: ext)).cropped(to: ext)
            }
            guard let cg = renderer.cgImage(warped, format: old.canvas.pixelFormat) else {
                throw Failure.drawing(name)
            }
            return LayerBaking.content(try renderer.package.addAsset(image: cg, format: old.canvas.pixelFormat), ext)
        }

        private mutating func pixels(of l: DocLayer) throws -> DocLayer {
            let px = DocumentPixelMove.layerPixels([l], frame: old.canvasRect, in: old, renderer: renderer)
            // its masks first where the canvas is, then through the crop
            var n = try DocumentPixelMove.replacingContent(l, with: LayerBaking.content("", old.canvasRect), in: old, package: renderer.package)
            if let m = n.mask { n.mask = try mask(m) }
            if let m = n.filterMask { n.filterMask = try mask(m) }
            if var v = n.vectorMask { v.path = path(v.path); n.vectorMask = v }
            n.content = try content(px, name: l.name)
            rasterized.append(l.id)
            return n
        }

        /// A Healing, Clone or Remove layer copies from one place to another, which perspective would
        /// pull apart: what it changed becomes pixels.
        private mutating func healed(_ l: DocLayer, _ r: Retouch) throws -> DocLayer {
            guard let at = old.location(of: l.id) else { return l }
            var ids = Set(old.children(of: at.parent)[0...at.index].map(\.id))
            ids.insert(l.id)
            var d = old
            d.update(l.id) { $0.visible = true }
            let ext = CGRect(origin: .zero, size: old.size)
            var area = r.strokes.map { s -> MaskItem in
                var b = s.stroke
                b.hardness = 1; b.flow = 1; b.opacity = 1; b.size *= 1.05
                return MaskItem(.add, .stroke(b))
            }
            area += r.fills.map { f in MaskItem(.add, .path(.rectangle(CGRect(x: f.x, y: f.y, width: f.w, height: f.h)))) }
            let where_ = MaskRenderer.render(Mask(base: 0, items: area), base: CIImage(color: .black).cropped(to: ext), subject: nil, rasters: nil)
            let px = renderer.render(d, layers: ids, scale: 1).keepingInk {
                $0.composited(over: CIImage(color: .clear).cropped(to: ext)).cropped(to: ext)
                    .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: ext), kCIInputMaskImageKey: where_])
            }
            var n = l.ownPixels(filters: false)                   // its opacity, blending and masks are in the pixels
            n.visible = l.visible; n.clipped = l.clipped; n.link = l.link
            n.content = try content(px, name: l.name)
            rasterized.append(l.id)
            return n
        }
    }
}
