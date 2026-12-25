import CoreGraphics
import Foundation

// Geometry shared by Move, Free Transform and the Image menu (owner: transform agent).
//
// Everything here is an affine map of canvas px (top-left origin). A layer's `LayerTransform`
// is re-expressed after the map; anything stored in canvas space (unlinked masks, the masks of
// full-canvas layers, unlinked vector masks, Retouch strokes, guides, saved selections) is
// converted once. Linked masks live in the layer's own space and simply follow its transform.

// MARK: - Layer transforms

extension LayerTransform {
    /// The 2×2 part of the placement (rotation × scale), no translation.
    public var linear: CGAffineTransform {
        CGAffineTransform(rotationAngle: rotation * .pi / 180).scaledBy(x: scaleX, y: scaleY)
    }

    /// The placement after the canvas is mapped by `m` (canvas px → canvas px).
    /// Exact for moves, rotations, flips and uniform scales; a non-uniform scale of a rotated
    /// layer would need skew, so the nearest rotate+scale is kept (`applying(_:content:)` is exact).
    public func applying(_ m: CGAffineTransform) -> LayerTransform {
        let c = CGPoint(x: x, y: y).applying(m)
        var lin = m; lin.tx = 0; lin.ty = 0
        let l = linear.concatenating(lin)
        let d = LayerTransform.decompose(l, preferFlipX: scaleX < 0 || (scaleX >= 0 && scaleY >= 0))
        // a distortion and a warp live in the content's own px, so they ride along unchanged
        return LayerTransform(x: Double(c.x), y: Double(c.y), scaleX: d.scaleX, scaleY: d.scaleY, rotation: d.rotation,
                              distortion: distortion, warp: warp)
    }

    /// Splits a 2×2 map into rotation (degrees, −180…180) and scales. With a reflection, one
    /// scale goes negative: the one that keeps the rotation smallest (ties: `preferFlipX`).
    static func decompose(_ l: CGAffineTransform, preferFlipX: Bool) -> (rotation: Double, scaleX: Double, scaleY: Double) {
        let a = Double(l.a), b = Double(l.b), c = Double(l.c), d = Double(l.d)
        let h = max((a * a + b * b).squareRoot(), 1e-12)
        let det = a * d - b * c
        func norm(_ deg: Double) -> Double {
            var r = deg.truncatingRemainder(dividingBy: 360)
            if r <= -180 { r += 360 }
            if r > 180 { r -= 360 }
            return abs(r) < 1e-9 ? 0 : r
        }
        if det >= 0 {
            return (norm(atan2(b, a) * 180 / .pi), h, det / h)
        }
        // Reflection: flip x (col1 = −h·dir) or flip y.
        let flipX = (rotation: norm(atan2(-b, -a) * 180 / .pi), scaleX: -h, scaleY: -det / h)
        let flipY = (rotation: norm(atan2(b, a) * 180 / .pi), scaleX: h, scaleY: det / h)
        if abs(abs(flipX.rotation) - abs(flipY.rotation)) < 1e-6 { return preferFlipX ? flipX : flipY }
        return abs(flipX.rotation) < abs(flipY.rotation) ? flipX : flipY
    }
}

// MARK: - Canvas remaps

/// A change of the canvas: old canvas px → new canvas px, and the new canvas size.
/// Used by Canvas Size, Crop, Rotate Canvas, Reveal All and Image Size.
public struct CanvasRemap: Equatable, Sendable {
    public var map: CGAffineTransform
    public var oldSize: CGSize
    public var newSize: CGSize

    public init(map: CGAffineTransform, oldSize: CGSize, newSize: CGSize) {
        self.map = map; self.oldSize = oldSize; self.newSize = newSize
    }

    /// Old canvas-normalised (0…1) → new canvas-normalised.
    public var normalised: CGAffineTransform {
        CGAffineTransform(scaleX: oldSize.width, y: oldSize.height)
            .concatenating(map)
            .concatenating(CGAffineTransform(scaleX: 1 / max(newSize.width, 1), y: 1 / max(newSize.height, 1)))
    }

    var linearPart: CGAffineTransform { var l = map; l.tx = 0; l.ty = 0; return l }
    /// Length scale of the map (1 for moves, turns, flips and crops).
    var lengthScale: Double { Double(abs(map.a * map.d - map.b * map.c)).squareRoot() }

    /// Only moves (Canvas Size, an upright crop).
    var isTranslation: Bool { map.a == 1 && map.b == 0 && map.c == 0 && map.d == 1 }
    /// Keeps shapes (moves, turns, flips, even scales): every placement maps exactly.
    var isSimilarity: Bool {
        let x = map.a * map.a + map.b * map.b, y = map.c * map.c + map.d * map.d
        return abs(x - y) <= 1e-9 * max(x, y) && abs(map.a * map.c + map.b * map.d) <= 1e-9 * max(x, y)
    }

    public func point(_ p: CGPoint) -> CGPoint { p.applying(map) }

    func normPoint(_ x: Double, _ y: Double) -> (Double, Double) {
        let p = CGPoint(x: x, y: y).applying(normalised)
        return (Double(p.x), Double(p.y))
    }

    /// A length along x in old widths, as new widths.
    func normWidth(_ w: Double) -> Double { w * Double(oldSize.width) * lengthScale / Double(max(newSize.width, 1)) }

    /// A px offset vector (old canvas) after the map.
    func vector(_ dx: Double, _ dy: Double) -> (Double, Double) {
        let v = CGPoint(x: dx, y: dy).applying(linearPart)
        return (Double(v.x), Double(v.y))
    }

    /// Clockwise quarter turns in the map (rounded), for things that can only turn by 90°.
    var quarterTurns: Int {
        let deg = atan2(Double(map.b), Double(map.a)) * 180 / .pi
        return ((Int((deg / 90).rounded()) % 4) + 4) % 4
    }
}

extension CanvasRemap {
    // Canvas-normalised things

    public func apply(to mask: Mask) -> Mask {
        var m = mask
        m.items = mask.items.map { $0.with(apply(to: $0.shape)) }
        return m
    }

    public func apply(to shape: MaskShape) -> MaskShape {
        switch shape {
        case .stroke(let s): return .stroke(apply(to: s))
        case .linear(let x1, let y1, let x2, let y2):
            let a = normPoint(x1, y1), b = normPoint(x2, y2)
            // its lines stay straight but not at right angles to the ends: where it ends across the new ones
            let W = Double(oldSize.width), H = Double(oldSize.height), gx = (x2 - x1) * W, gy = (y2 - y1) * H, l = gx * gx + gy * gy
            let det = Double(map.a * map.d - map.b * map.c)
            guard !isSimilarity, l > 1e-12, abs(det) > 1e-12 else { return .linear(x1: a.0, y1: a.1, x2: b.0, y2: b.1) }
            let nx = (Double(map.d) * gx - Double(map.b) * gy) / (l * det), ny = (Double(map.a) * gy - Double(map.c) * gx) / (l * det), n = nx * nx + ny * ny
            return .linear(x1: a.0, y1: a.1, x2: a.0 + nx / n / Double(max(newSize.width, 1)), y2: a.1 + ny / n / Double(max(newSize.height, 1)))
        case .radial(let cx, let cy, let rx, let ry, let f):
            let c = normPoint(cx, cy)
            // axis radii in px, mapped, then the nearest axis-aligned ellipse
            let ex = vector(rx * Double(oldSize.width), 0), ey = vector(0, ry * Double(oldSize.height))
            let rxp = (ex.0 * ex.0 + ey.0 * ey.0).squareRoot(), ryp = (ex.1 * ex.1 + ey.1 * ey.1).squareRoot()
            return .radial(cx: c.0, cy: c.1, rx: rxp / Double(max(newSize.width, 1)), ry: ryp / Double(max(newSize.height, 1)), feather: f)
        case .object(let x, let y, let w, let h):
            let r = CGRect(x: x, y: y, width: w, height: h).applying(normalised)
            return .object(x: Double(r.minX), y: Double(r.minY), w: Double(r.width), h: Double(r.height))
        case .path(let v):
            return .path(v.applying(normalised))
        case .raster(let id):
            return .raster(id: MaskRasterPlacement.moved(id, by: normalised))
        case .subject, .luminance, .colorRange, .sky, .background, .people:
            return shape                                   // read from the pixels, which move themselves
        }
    }

    /// A layer mask in canvas space (its recipes follow its frozen rasters).
    public func apply(to m: LayerMask) -> LayerMask {
        var out = m
        out.mask = apply(to: m.mask)
        out.recipes = [:]
        for (id, r) in m.recipes { out.recipes[MaskRasterPlacement.moved(id, by: normalised)] = apply(to: r) }
        return out
    }

    public func apply(to s: BrushStroke) -> BrushStroke {
        var t = s
        t.points = s.points.map { let p = normPoint($0.x, $0.y); return CurvePoint(p.0, p.1) }
        t.size = normWidth(s.size)
        return t
    }

    public func apply(to r: Retouch) -> Retouch {
        var out = r
        out.strokes = r.strokes.map { s in
            var t = s
            t.stroke = apply(to: s.stroke)
            let v = vector(s.dx * Double(oldSize.width), s.dy * Double(oldSize.height))
            t.dx = v.0 / Double(max(newSize.width, 1)); t.dy = v.1 / Double(max(newSize.height, 1))
            t.from = s.from?.moved(normalised)
            return t
        }
        out.fills = r.fills.map { f in
            var g = f
            let rect = CGRect(x: f.x, y: f.y, width: f.w, height: f.h).applying(normalised)
            g.x = Double(rect.minX); g.y = Double(rect.minY); g.w = Double(rect.width); g.h = Double(rect.height)
            g.turns = (f.turns + quarterTurns) % 4
            return g
        }
        return out
    }

    /// A gradient's angle (Photoshop: degrees counter-clockwise, 90 = bottom to top) after the map.
    public func apply(gradientAngle a: Double) -> Double {
        let r = a * .pi / 180
        let v = vector(cos(r), -sin(r))
        var deg = atan2(-v.1, v.0) * 180 / .pi
        if abs(deg - deg.rounded()) < 1e-9 { deg = deg.rounded() }
        return deg == -0 ? 0 : deg
    }

    public func apply(to g: DocGuide) -> DocGuide? {
        let a = g.vertical ? CGPoint(x: g.position, y: 0) : CGPoint(x: 0, y: g.position)
        let b = g.vertical ? CGPoint(x: g.position, y: 1) : CGPoint(x: 1, y: g.position)
        let p = a.applying(map), q = b.applying(map)
        if abs(p.x - q.x) < 1e-6 { return DocGuide(vertical: true, position: Double(p.x)) }
        if abs(p.y - q.y) < 1e-6 { return DocGuide(vertical: false, position: Double(p.y)) }
        return nil
    }

    // Layers

    /// One layer (and its children) after the canvas changes. `size` measures a placed layer's
    /// content: a stretch (an uneven Image Size) skews a turned layer, which needs it.
    public func apply(to layer: DocLayer, size: ((DocLayer) -> CGSize)? = nil) -> DocLayer {
        var l = layer
        let hasPlacement = layer.content.transform != nil
        if let t = layer.content.transform {
            if let size, !isSimilarity, t.isDistorted || abs(t.linear.a * t.linear.b) + abs(t.linear.c * t.linear.d) > 1e-9 {
                l.content.transform = t.applying(map, content: size(layer))
            } else {
                l.content.transform = t.applying(map)
            }
        }
        switch layer.content {
        case .group(var g):
            g.children = g.children.map { apply(to: $0, size: size) }
            if var a = g.artboard { a.rect = a.rect.applying(map); g.artboard = a }     // artboards (Artboards.swift)
            l.content = .group(g)
        case .adjustment(.retouch(let r)):
            l.content = .adjustment(.retouch(apply(to: r)))
        case .fill(var f):
            if case .gradient(var gr) = f.kind { gr.angle = apply(gradientAngle: gr.angle); f.kind = .gradient(gr) }
            // a pattern keeps its place under the picture when the canvas grows or is cropped
            if case .pattern(var p) = f.kind, isTranslation { p.offsetX += Double(map.tx); p.offsetY += Double(map.ty); f.kind = .pattern(p) }
            l.content = .fill(f)
        default: break
        }
        // Linked masks of placed layers live in the layer's space; the rest are canvas space.
        if let m = l.mask, !(hasPlacement && m.linked) { l.mask = apply(to: m) }
        l.backgroundFills = l.backgroundFills?.map { var f = $0; f.area = apply(to: f.area); return f }
        if let m = l.filterMask, !(hasPlacement && m.linked) { l.filterMask = apply(to: m) }
        if var v = l.vectorMask, !(hasPlacement && v.linked) { v.path = v.path.applying(map); l.vectorMask = v }
        return l
    }

    public func apply(to doc: PhotonDocument) -> PhotonDocument {
        if doc.hasLooks { return doc.carryingComps { apply(to: $0) } }     // LayerComps.swift
        var d = doc
        d.canvas.width = max(1, Int(newSize.width.rounded()))
        d.canvas.height = max(1, Int(newSize.height.rounded()))
        let size: (DocLayer) -> CGSize = { DocumentRenderer.contentSize(of: $0, in: doc) }
        d.layers = doc.layers.map { apply(to: $0, size: size) }
        d.guides = doc.guides.compactMap { apply(to: $0) }
        d.savedSelections = doc.savedSelections.map { var s = $0; s.mask = apply(to: s.mask); return s }
        d.slices = doc.slices.map { var s = $0; s.rect = s.rect.applying(map); return s }   // slices (Slices.swift)
        d.moveRemarks { $0.applying(map) }                                                  // notes and counts (DocumentNotes.swift)
        d.movePlanes(from: doc.size) { $0.applying(map) }                                   // Vanishing Point's (PerspectivePlanes.swift)
        d.paths = doc.paths.map { var p = $0; p.path = p.path.applying(map); return p }
        d.workPath = doc.workPath?.applying(map)
        return d
    }
}

// MARK: - Bounds, hit-testing and moving layers

extension PhotonDocument {
    public var canvasRect: CGRect { CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height) }

    /// Where a layer sits on the canvas (axis-aligned), from its transform; a group is the union
    /// of its children. nil for full-canvas kinds (adjustment, fill) and empty groups.
    public func bounds(of layer: DocLayer) -> CGRect? {
        if let t = layer.content.placement {
            let b = t.bounds(content: DocumentRenderer.contentSize(of: layer, in: self))
            return layer.backgroundFills == nil ? b : b.union(canvasRect)
        }
        if layer.isGroup {
            return layer.children.compactMap { bounds(of: $0) }.reduce(nil) { acc, b in acc.map { $0.union(b) } ?? b }
        }
        return nil
    }

    /// The four corners of a placed layer on the canvas.
    public func corners(of layer: DocLayer) -> [CGPoint]? {
        layer.content.transform.map { $0.corners(content: DocumentRenderer.contentSize(of: layer, in: self)) }
    }

    /// Union of the given layers' bounds.
    public func bounds(of ids: [UUID]) -> CGRect? {
        ids.compactMap { layer($0).flatMap { bounds(of: $0) } }.reduce(nil) { acc, b in acc.map { $0.union(b) } ?? b }
    }

    /// The layers a move or transform of `ids` changes: placed layers themselves, and the placed
    /// layers inside groups. Locked positions (and the Background) are left out.
    public func movableLayers(for ids: [UUID]) -> [UUID] {
        var out: [UUID] = [], seen = Set<UUID>()
        func visit(_ l: DocLayer) {
            guard l.locks.canMove, !l.isBackground else { return }
            if l.content.transform != nil, seen.insert(l.id).inserted { out.append(l.id) }
            for c in l.children { visit(c) }
        }
        for id in withLinked(ids) { if let l = layer(id) { visit(l) } }   // linked layers come along (LayerLinks.swift)
        return out
    }

    /// Auto-Select: the topmost visible layer under `p` (canvas px), going into groups.
    /// Placed layers hit inside their (rotated) box; fill layers cover the canvas; adjustment
    /// layers are never picked.
    /// `sees`: whether a layer shows anything at a point of its content (DocumentRenderer.isVisible).
    public func hitTest(_ p: CGPoint, sees: ((DocLayer, CGPoint) -> Bool)? = nil) -> UUID? {
        func hit(_ ls: [DocLayer]) -> UUID? {
            for l in ls.reversed() where l.visible {
                if let r = l.artboardRect {
                    // an artboard: its layers only inside it; its empty area picks the artboard
                    guard r.contains(p) else { continue }
                    if let h = hit(l.children) { return h }
                    return l.id
                }
                if l.isGroup { if let h = hit(l.children) { return h }; continue }
                if let t = l.content.placement {
                    let size = DocumentRenderer.contentSize(of: l, in: self)
                    if t.isDistorted && !t.isWarped {
                        if Quad.contains(t.corners(content: size), p) { return l.id }
                    } else if let q = t.toContent(p, content: size), q.x >= 0, q.y >= 0, q.x <= size.width, q.y <= size.height, sees?(l, q) ?? true {
                        return l.id
                    }
                } else if case .fill = l.content, canvasRect.contains(p) {
                    return l.id
                }
            }
            return nil
        }
        return hit(layers)
    }

    /// Every visible layer under `p`, top first (the Move tool's right-click layer picker); the
    /// same test as `hitTest`, which returns the first of these.
    public func hitTestAll(_ p: CGPoint, sees: ((DocLayer, CGPoint) -> Bool)? = nil) -> [UUID] {
        var out: [UUID] = []
        func hit(_ ls: [DocLayer]) {
            for l in ls.reversed() where l.visible {
                if let r = l.artboardRect {                     // an artboard: inside it only, then itself
                    if r.contains(p) { hit(l.children); out.append(l.id) }
                    continue
                }
                if l.isGroup { hit(l.children); continue }
                if let t = l.content.placement {
                    let size = DocumentRenderer.contentSize(of: l, in: self)
                    if t.isDistorted && !t.isWarped {
                        if Quad.contains(t.corners(content: size), p) { out.append(l.id) }
                    } else if let q = t.toContent(p, content: size), q.x >= 0, q.y >= 0, q.x <= size.width, q.y <= size.height, sees?(l, q) ?? true {
                        out.append(l.id)
                    }
                } else if case .fill = l.content, canvasRect.contains(p) {
                    out.append(l.id)
                }
            }
        }
        hit(layers)
        return out
    }

    /// Re-places layers: `transforms` maps each id to its new placement.
    public mutating func setTransforms(_ transforms: [UUID: LayerTransform]) {
        for (id, t) in transforms { update(id) { $0.content.transform = t } }
    }

    /// Maps the given placed layers by `m` (canvas px → canvas px). Distorted layers are mapped
    /// exactly (their corners follow the map).
    public mutating func transformLayers(_ ids: [UUID], by m: CGAffineTransform) {
        for id in ids {
            guard let l = layer(id), let t = l.content.transform else { continue }
            let u = t.isDistorted ? t.applying(m, content: DocumentRenderer.contentSize(of: l, in: self)) : t.applying(m)
            update(id) { $0.content.transform = u }
        }
    }

    /// Maps the given placed layers by a projective map of the canvas (Free Transform with
    /// Skew / Distort / Perspective, Transform Again).
    public mutating func transformLayers(_ ids: [UUID], by H: Matrix3) {
        for id in ids {
            guard let l = layer(id), let t = l.content.transform else { continue }
            let u = t.applying(H, content: DocumentRenderer.contentSize(of: l, in: self))
            update(id) { $0.content.transform = u }
        }
    }
}

// MARK: - Align and distribute

public enum AlignEdge: String, CaseIterable, Sendable {
    case left, horizontalCenter, right, top, verticalCenter, bottom
    public var isHorizontal: Bool { self == .left || self == .horizontalCenter || self == .right }
    func value(_ r: CGRect) -> CGFloat {
        switch self {
        case .left: r.minX
        case .horizontalCenter: r.midX
        case .right: r.maxX
        case .top: r.minY
        case .verticalCenter: r.midY
        case .bottom: r.maxY
        }
    }
}

public enum LayerArrange {
    /// Photoshop's Align: each item's edge to the selection's (or, alone or with `toCanvas`, the
    /// canvas's) edge. Returns a px offset per item.
    public static func align(_ items: [(id: UUID, bounds: CGRect)], to edge: AlignEdge, canvas: CGRect, toCanvas: Bool = false) -> [UUID: CGPoint] {
        guard !items.isEmpty else { return [:] }
        let target = items.count == 1 || toCanvas ? canvas : items.map(\.bounds).reduce(items[0].bounds) { $0.union($1) }
        let goal = edge.value(target)
        var out: [UUID: CGPoint] = [:]
        for it in items {
            let d = goal - edge.value(it.bounds)
            out[it.id] = edge.isHorizontal ? CGPoint(x: d, y: 0) : CGPoint(x: 0, y: d)
        }
        return out
    }

    /// Photoshop's Distribute: the outermost two stay, the edges in between are spaced evenly.
    public static func distribute(_ items: [(id: UUID, bounds: CGRect)], by edge: AlignEdge) -> [UUID: CGPoint] {
        guard items.count >= 3 else { return [:] }
        let sorted = items.sorted { edge.value($0.bounds) < edge.value($1.bounds) }
        let first = edge.value(sorted.first!.bounds), last = edge.value(sorted.last!.bounds)
        let step = (last - first) / CGFloat(sorted.count - 1)
        var out: [UUID: CGPoint] = [:]
        for (i, it) in sorted.enumerated() {
            let d = first + step * CGFloat(i) - edge.value(it.bounds)
            out[it.id] = edge.isHorizontal ? CGPoint(x: d, y: 0) : CGPoint(x: 0, y: d)
        }
        return out
    }

    /// Photoshop's Distribute ▸ Horizontally and Vertically: the outermost two stay, the space
    /// between neighbours comes out the same (they overlap evenly when there isn't room).
    public static func distributeSpacing(_ items: [(id: UUID, bounds: CGRect)], horizontal: Bool) -> [UUID: CGPoint] {
        guard items.count >= 3 else { return [:] }
        func lo(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
        func hi(_ r: CGRect) -> CGFloat { horizontal ? r.maxX : r.maxY }
        func mid(_ r: CGRect) -> CGFloat { horizontal ? r.midX : r.midY }
        let sorted = items.sorted { mid($0.bounds) < mid($1.bounds) }
        let room = hi(sorted.last!.bounds) - lo(sorted.first!.bounds)
        let gap = (room - sorted.reduce(0) { $0 + hi($1.bounds) - lo($1.bounds) }) / CGFloat(sorted.count - 1)
        var out: [UUID: CGPoint] = [:], at = lo(sorted.first!.bounds)
        for it in sorted {
            let d = at - lo(it.bounds)
            out[it.id] = horizontal ? CGPoint(x: d, y: 0) : CGPoint(x: 0, y: d)
            at += hi(it.bounds) - lo(it.bounds) + gap
        }
        out[sorted.last!.id] = .zero                      // it stays: no rounding left over
        return out
    }
}
