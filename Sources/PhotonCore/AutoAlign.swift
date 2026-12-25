import CoreGraphics
import CoreImage
import Foundation

/// Edit ▸ Auto-Align Layers…: moves, turns and bends layers so that what they have in common lies
/// on top of itself. AutoAlignMatch.swift finds the common points, AutoAlignSolve.swift where each
/// layer goes, and this puts it there with the layer's own placement: Free Transform's distortion for
/// a flat map, a split Warp for a cylinder or sphere. No pixel is changed, so it can be undone or
/// altered by hand, and a layer moved by whole pixels only stays exactly as sharp as it was.
public enum AutoAlign {
    /// The dialog's Projection.
    public enum Projection: String, Codable, CaseIterable, Sendable {
        case auto, perspective, cylindrical, spherical, collage, reposition
        public var label: String { rawValue.capitalized }
        /// The dialog's line under it.
        public var note: String {
            switch self {
            case .auto: "Perspective, or Cylindrical when the layers show a very wide view."
            case .perspective: "One layer is the reference; the others are stretched and skewed to meet it."
            case .cylindrical: "The layers as if on an unrolled cylinder, without Perspective's bow tie. Best for wide panoramas."
            case .spherical: "The layers as if on the inside of a sphere. Best for panoramas of more than one row."
            case .collage: "The layers are moved, turned and resized, and keep their shape."
            case .reposition: "The layers are only moved."
            }
        }
    }

    public struct Failure: Error, LocalizedError, Equatable {
        public var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    public struct Result: Sendable {
        /// What Auto came to, or the projection asked for.
        public var projection: Projection
        /// The layer the others were lined up with.
        public var reference: UUID
        public var aligned: [UUID]
        /// Those with nothing in common with the rest: they are where they were.
        public var unaligned: [UUID]
        /// How far apart shared points still are (root mean square, canvas px).
        public var apart: Double
        /// Canvas px before → after: the canvas grows to hold the layers.
        public var moved: Matrix3
    }

    // MARK: What can be aligned

    /// Why these layers can't be aligned, or nil.
    public static func refusal(_ ids: [UUID], in doc: PhotonDocument) -> String? {
        if let no = modeRefusal(doc.canvas, "Auto-Align Layers") { return no }
        let ls = ids.compactMap { doc.layer($0) }
        guard ls.count > 1 else { return "Select two or more layers to align." }
        for l in ls {
            switch l.content {
            case .paint, .image: if l.isArtboard { return "“\(l.name)” is an artboard; Auto-Align Layers lines up pixel layers and smart objects." }
            default: return "“\(l.name)” isn't a pixel layer or a smart object, so there is no picture in it to line up."
            }
        }
        if ls.filter({ !$0.locks.canMove && !$0.isBackground }).count > 1 { return "Only one of the layers can have its position locked: that one stays, and the others are lined up with it." }
        return nil
    }

    static func modeRefusal(_ c: DocCanvas, _ name: String) -> String? {
        guard c.special != nil || !(c.isRGB || c.isGray) || c.isFloat else { return nil }
        if c.special == nil, !c.isFloat { return NeedsColor(name, in: c.colorSpace).localizedDescription }
        return "\(name) works on RGB and Grayscale documents of 8 or 16 bits; this one is \(c.modeLabel)."
    }

    // MARK: Aligning

    /// `reference`: the layer that stays (the one whose position is locked, else the one with most in common with the rest).
    /// `allWays`: Auto may choose Spherical too (Photomerge). `cancelled` is asked now and then.
    @discardableResult
    public static func align(_ ids: [UUID], projection asked: Projection = .auto, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                             reference: UUID? = nil, allWays: Bool = false, focal35: Double? = nil, growing: Bool = true,
                             cancelled: () -> Bool = { false }) throws -> Result {
        if let no = refusal(ids, in: doc) { throw Failure(no) }
        var d = doc
        if let bg = DocumentLayerOps.background(of: d), ids.contains(bg.id) {
            DocumentLayerOps.convertBackground(in: &d)
            try DocumentLayerOps.settleBackgroundFills(in: &d, renderer: renderer)
        }
        let layers = ids.compactMap { d.layer($0) }
        let locked = reference ?? layers.first { !$0.locks.canMove }?.id
        let pics = try pictures(layers, in: d, renderer: renderer, cancelled: cancelled)
        let empty = zip(layers, pics).filter { $0.1 == nil }.map(\.0.id)
        let live = zip(layers, pics).compactMap { l, p in p.map { (l, $0) } }
        guard live.count > 1 else { throw Failure("There is nothing in the layers to line up.") }

        let solver = AlignSolver(boxes: live.map(\.1.box), pairs: try match(live.map(\.1), cancelled: cancelled))
        let ref = locked.flatMap { id in live.firstIndex { $0.0.id == id } } ?? solver.bestReference()
        let group = solver.group(of: ref)
        guard group.count > 1 else {
            throw Failure("The layers couldn't be aligned: too little of what they show is the same. They need to overlap by about 40%.")
        }
        if cancelled() { throw CancellationError() }

        let (projection, maps) = try solution(solver, ref, live, d, asked, allWays: allWays, focal35: focal35)
        var boxes: [CGRect] = []
        for (i, m) in maps.enumerated() {
            guard let m else { continue }
            let l = live[i].0
            guard let t = l.content.transform else { continue }
            let size = DocumentRenderer.contentSize(of: l, in: d)
            let new = try placement(t, size, m, box: live[i].1.box)
            d.setTransforms([l.id: new.transform])
            boxes.append(new.box)
        }
        var moved = Matrix3.identity
        if growing, let r = growth(d.canvasRect, boxes) {
            moved = Matrix3(r.map)
            d = r.apply(to: d)
        }
        let apart = solver.apart { i, p in maps[i]?.point(p) }
        doc = d
        return Result(projection: projection, reference: live[ref].0.id, aligned: group.sorted().map { live[$0].0.id },
                      unaligned: live.indices.filter { !group.contains($0) }.map { live[$0].0.id } + empty, apart: apart, moved: moved)
    }

    /// The canvas with every box on it, or nil if they are. A sliver of a pixel isn't worth a row.
    static func growth(_ canvas: CGRect, _ boxes: [CGRect], keeping: Bool = true) -> CanvasRemap? {
        let r = boxes.reduce(keeping ? canvas : CGRect.null) { u, b in
            let x0 = (b.minX + 0.25).rounded(.down), y0 = (b.minY + 0.25).rounded(.down)
            return u.union(CGRect(x: x0, y: y0, width: (b.maxX - 0.25).rounded(.up) - x0, height: (b.maxY - 0.25).rounded(.up) - y0))
        }
        guard !r.isNull, r != canvas, r.width >= 1, r.height >= 1 else { return nil }
        return CanvasRemap(map: CGAffineTransform(translationX: -r.minX, y: -r.minY), oldSize: canvas.size, newSize: r.size)
    }

    // MARK: Pictures and pairs

    /// The layers as the matching sees them: their own pixels, without masks, styles or blending. nil for an empty one.
    static func pictures(_ layers: [DocLayer], in d: PhotonDocument, renderer: DocumentRenderer, cancelled: () -> Bool) throws -> [AlignPicture?] {
        let frames = layers.map { (d.bounds(of: $0) ?? .null).integral }
        let edge = frames.map { max($0.width, $0.height) }.max() ?? 0, area = frames.reduce(0) { $0 + $1.width * $1.height }
        guard edge.isFinite, edge > 0 else { throw Failure("There is nothing in the layers to line up.") }
        // one scale for all, so that sizes compare; whole pixels up to 4096 px and 200 million in all
        var scale = min(1, 4096 / edge, (2e8 / max(area, 1)).squareRoot())
        if edge < 500 { scale = 2 }                                                                     // small pictures have too few pixels for the corners
        return try zip(layers, frames).map { l, f in
            if cancelled() { throw CancellationError() }
            guard f.width >= 8, f.height >= 8 else { return nil }
            return autoreleasepool {
                let solo = l.ownPixels(filters: true)
                let img = renderer.render(d.holding([solo]).canvas(on: f), layers: [solo.id], scale: scale)
                return AlignPicture(img, scale: Double(scale), origin: f.origin)
            }
        }
    }

    static func match(_ p: [AlignPicture], cancelled: () -> Bool) throws -> [AlignMatcher.Pair] {
        var out: [AlignMatcher.Pair] = []
        for i in p.indices { for j in (i + 1)..<p.count {
            if cancelled() { throw CancellationError() }
            if let m = AlignMatcher.pair(p[i], p[j], i, j) { out.append(m) }
        } }
        // those left over, turned and resized, against those that did find something (or the first)
        func group() -> Set<Int> { let s = AlignSolver(boxes: p.map(\.box), pairs: out); return s.group(of: s.bestReference()) }
        var inside = group()
        for i in p.indices where !inside.contains(i) {
            for j in inside.sorted() {
                if cancelled() { throw CancellationError() }
                if let m = AlignMatcher.pair(p[i], p[j], i, j, turned: true) { out.append(m); inside = group(); break }
            }
        }
        return out
    }

    // MARK: Where they go

    /// Where a layer goes: canvas px → canvas px.
    enum Move {
        case flat(Matrix3)
        case bent((CGPoint) -> CGPoint?)
        func point(_ p: CGPoint) -> CGPoint? { switch self { case .flat(let H): H.map(p); case .bent(let f): f(p) } }
    }

    private static func solution(_ s: AlignSolver, _ ref: Int, _ live: [(DocLayer, AlignPicture)], _ d: PhotonDocument, _ asked: Projection,
                                 allWays: Bool, focal35: Double?) throws -> (Projection, [Move?]) {
        func flats(_ m: [Matrix3?]) -> [Move?] { m.enumerated().map { i, h in h.map { .flat(snapped($0, live[i].1.box)) } } }
        switch asked {
        case .reposition: return (.reposition, s.rigid(to: ref, similar: false).map { h in h.map { .flat(Matrix3.translate($0.m[2].rounded(), $0.m[5].rounded())) } })
        case .collage: return (.collage, flats(s.rigid(to: ref, similar: true)))
        case .auto, .perspective, .cylindrical, .spherical: break
        }
        func unroll(_ way: Projection) throws -> [Move?] {
            // the horizon is made level unless a layer has to stay as it is
            guard let c = s.cameras(ref: ref, focal35: focal35, straightened: true) else { throw Failure("The layers couldn't be aligned as a panorama: they weren't taken from one place.") }
            return live.indices.map { i in c.unrolled(i, cylinder: way == .cylindrical).map { .bent($0) } }
        }
        if asked == .cylindrical || asked == .spherical { return (asked, try unroll(asked)) }

        let free = s.flat(to: ref)
        let freeApart = s.apart { i, p in free[i]?.map(p) }
        var best = free
        let camera = s.cameras(ref: ref, focal35: focal35, straightened: false)
        // pictures of a turned camera: when they share only a part, and its model fits them as well
        let shared = s.pairs.map(\.overlap).max() ?? 1
        var wide = false
        if let c = camera, shared < 0.85 {
            let turned = live.indices.map { c.flat($0) }
            if s.apart({ i, p in turned[i]?.map(p) }) <= max(0.35, 1.5 * freeApart) {
                best = turned
                let v = PanoMerge.angularSpans(c.cams.compactMap { $0 }), pitch = v.pitch
                if asked == .auto, v.maxOffAxis > 75 || v.yaw > 110 || pitch > 75 {
                    let way: Projection = allWays && (pitch > 70 || v.yaw > 200) ? .spherical : .cylindrical
                    return (way, try unroll(way))
                }
            }
        }
        // too wide a view for a flat picture: its edge would be far away, or behind the camera
        let size = max(1, live.map { max($0.1.box.width, $0.1.box.height) }.max()!)
        for (i, h) in best.enumerated() {
            guard let h else { continue }
            let t = live[i].0.content.transform!, c = t.corners(content: DocumentRenderer.contentSize(of: live[i].0, in: d))
            let q = c.compactMap { h.map($0) }
            if q.count < 4 || !Quad.isConvex(q) || Quad.bounds(q).width > 6 * size || Quad.bounds(q).height > 6 * size { wide = true }
        }
        if wide {
            if asked == .auto, camera != nil { return (.cylindrical, try unroll(.cylindrical)) }
            throw Failure("The layers show too wide a view for Perspective. Use Cylindrical or Spherical.")
        }
        return (.perspective, flats(best))
    }

    /// A map that only moves the picture, by whole pixels to within a tenth of one, does just that: nothing is resampled then.
    static func snapped(_ H: Matrix3, _ box: CGRect) -> Matrix3 {
        let c = AlignSolver.corners(box).map { p -> (Double, Double) in let q = H.apply(p.0, p.1); return (q.x - p.0, q.y - p.1) }
        let dx = (c.reduce(0) { $0 + $1.0 } / 4).rounded(), dy = (c.reduce(0) { $0 + $1.1 } / 4).rounded()
        return c.allSatisfy { abs($0.0 - dx) < 0.1 && abs($0.1 - dy) < 0.1 } ? Matrix3.translate(dx, dy) : H
    }

    // MARK: The layer's placement

    /// `t` after the canvas is mapped by `m`, and where the picture in `box` is then.
    static func placement(_ t: LayerTransform, _ size: CGSize, _ m: Move, box: CGRect) throws -> (transform: LayerTransform, box: CGRect) {
        let lost = Failure("The layers show too wide a view for this projection.")
        var edge: [CGPoint] = []
        for k in 0...32 {
            let f = CGFloat(k) / 32
            for p in [CGPoint(x: box.minX + f * box.width, y: box.minY), CGPoint(x: box.minX + f * box.width, y: box.maxY),
                      CGPoint(x: box.minX, y: box.minY + f * box.height), CGPoint(x: box.maxX, y: box.minY + f * box.height)] {
                guard let q = m.point(p) else { throw lost }
                edge.append(q)
            }
        }
        let there = Quad.bounds(edge)
        switch m {
        case .flat(let H):
            if H.isApproximatelyIdentity() { return (t, there) }
            if let a = H.affine, a.a == 1, a.b == 0, a.c == 0, a.d == 1 {
                var u = t; u.x += Double(a.tx); u.y += Double(a.ty)
                return (u, there)
            }
            return (t.applying(H, content: size), there)
        case .bent(let f):
            guard let u = bent(t, size, f) else { throw lost }
            return (u, there)
        }
    }

    /// A placement with a split Warp that follows `f` (canvas px → canvas px) to within a twentieth of a pixel.
    static func bent(_ t: LayerTransform, _ size: CGSize, _ f: (CGPoint) -> CGPoint?) -> LayerTransform? {
        guard size.width > 0, size.height > 0 else { return nil }
        var base = t.undistorted
        base.warp = nil
        let back = base.affine(content: size).inverted()
        // the content's own (u, v) → where it goes, in the same units
        func to(_ u: Double, _ v: Double) -> CGPoint? {
            guard let q = f(t.toCanvas(CGPoint(x: u * size.width, y: v * size.height), content: size)) else { return nil }
            let c = q.applying(back)
            return CGPoint(x: c.x / size.width, y: c.y / size.height)
        }
        let scale = Double(max(size.width * abs(base.scaleX), size.height * abs(base.scaleY)))
        var made: LayerTransform?
        for n in [2, 3, 4, 6, 8] {
            let wide = size.width >= size.height, short = Double(min(size.width, size.height) / max(size.width, size.height))
            let m = max(2, Int((Double(n) * short).rounded(.up)))
            guard let mesh = fitted(columns: wide ? n : m, rows: wide ? m : n, to) else { return nil }
            var off = 0.0
            for c in 0..<(mesh.columns * 3) { for r in 0..<(mesh.rows * 3) {
                let u = (Double(c) + 0.5) / Double(mesh.columns * 3), v = (Double(r) + 0.5) / Double(mesh.rows * 3)
                guard let a = to(u, v) else { return nil }
                let b = mesh.point(u, v)
                off = max(off, Double(hypot(a.x - b.x, a.y - b.y)) * scale)
            } }
            var x = base
            x.warp = LayerWarp(custom: mesh)
            made = x
            if off < 0.05 { break }
        }
        return made
    }

    /// Bézier patches with `f`'s own positions, slopes and twist at their corners: neighbours meet without a crease.
    static func fitted(columns: Int, rows: Int, _ f: (Double, Double) -> CGPoint?) -> WarpMesh? {
        var mesh = WarpMesh.grid(columns: columns, rows: rows)
        let hu = 1 / Double(columns), hv = 1 / Double(rows), e = 0.02
        for r in 0...rows {
            for c in 0...columns {
                let u = Double(c) * hu, v = Double(r) * hv
                guard let p = f(u, v), let l = f(u - e * hu, v), let rr = f(u + e * hu, v), let a = f(u, v - e * hv), let b = f(u, v + e * hv),
                      let la = f(u - e * hu, v - e * hv), let ra = f(u + e * hu, v - e * hv), let lb = f(u - e * hu, v + e * hv), let rb = f(u + e * hu, v + e * hv)
                else { return nil }
                // slopes per patch
                let du = CGPoint(x: (rr.x - l.x) / (2 * e), y: (rr.y - l.y) / (2 * e)), dv = CGPoint(x: (b.x - a.x) / (2 * e), y: (b.y - a.y) / (2 * e))
                let tw = CGPoint(x: (rb.x - lb.x - ra.x + la.x) / (4 * e * e), y: (rb.y - lb.y - ra.y + la.y) / (4 * e * e))
                for j in -1...1 { for i in -1...1 {
                    let x = 3 * c + i, y = 3 * r + j
                    guard x >= 0, y >= 0, x < mesh.width, y < mesh.height else { continue }
                    let s = CGFloat(i) / 3, t = CGFloat(j) / 3
                    mesh[x, y] = CGPoint(x: p.x + s * du.x + t * dv.x + s * t * tw.x, y: p.y + s * du.y + t * dv.y + s * t * tw.y)
                } }
            }
        }
        return mesh
    }
}
