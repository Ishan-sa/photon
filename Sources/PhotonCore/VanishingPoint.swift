import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import simd

/// Filter ▸ Vanishing Point: a picture and its planes, and Photoshop's tools working on them. The window
/// and `doc vanishing-point` drive this one. Points are canvas px, y down. What changes comes back as a
/// box of the canvas.
public final class VanishingPoint: @unchecked Sendable {
    public struct Brush: Equatable, Sendable {
        /// Flat px: the size it has where the first plane is as big as its picture.
        public var diameter: Double, hardness: Double, opacity: Double
        public var heal: PlaneHeal
        public init(diameter: Double = 100, hardness: Double = 50, opacity: Double = 100, heal: PlaneHeal = .off) {
            self.diameter = diameter; self.hardness = hardness; self.opacity = opacity; self.heal = heal
        }
        public static let diameters = 1.0...2500.0
    }

    /// The Marquee tool's selection: a rectangle on a set's flat sheet.
    public struct Marquee: Equatable, Sendable {
        public var root: UUID?
        public var rect: CGRect
        /// The plane it was started on (it stays there with Allow Multi-Surface Operations off).
        public var plane: Int
        public init(root: UUID?, rect: CGRect, plane: Int) { self.root = root; self.rect = rect; self.plane = plane }
    }

    /// A piece of picture not put down yet: a copied selection or a pasted image.
    public struct Piece: Sendable {
        var pixels: PlanePatch
        var from: PerspectiveSet
        /// What part of the source's flat sheet it is.
        public internal(set) var rect: CGRect
        /// Source flat → flat where it is.
        public internal(set) var place: CGAffineTransform
        public internal(set) var root: UUID?
        var plane: Int
        var under: PlanePatch?
        public internal(set) var pasted: Bool
    }

    public enum Ink: Equatable, Sendable { case stamp, color(RGB) }

    public let size: CGSize
    public let format: DocPixelFormat
    private let W: Int, H: Int
    private var now: PlanePatch
    /// As `now`, but for the stroke being made.
    private var before: PlanePatch
    private var limit: [UInt8]?
    public var planes: [PerspectivePlane] { didSet { if planes != oldValue { sets = PerspectiveSet.all(planes, canvas: size) } } }
    public private(set) var sets: [PerspectiveSet]
    private let sheet: PerspectiveSet

    /// Clip Operations to Surface Edges, and Allow Multi-Surface Operations.
    public var clip = true, multi = true
    public var marquee: Marquee?
    public var piece: Piece?
    /// The marquee's own settings; a piece shows them as they change (`refresh`).
    public var feather = 1.0, opacity = 100.0, heal = PlaneHeal.off
    public private(set) var changed = false
    /// The camera's lens, when the photo says (`PhotonDocument.photoLens`): new planes start with it.
    public var lens: (length: Double, centre: CGPoint?)?

    /// `picture`: what's worked on (Core Image, the canvas's size). `selection`: grey, what may change.
    public init(_ picture: CIImage, canvas: DocCanvas, planes: [PerspectivePlane] = [], selection: CIImage? = nil) {
        W = canvas.width; H = canvas.height; format = canvas.pixelFormat
        size = CGSize(width: W, height: H)
        let all = CGRect(x: 0, y: 0, width: W, height: H)
        now = PlanePatch(picture, rect: all, height: CGFloat(H), format: format)
        now.touched = [UInt8](repeating: 0, count: W * H)
        before = now
        self.planes = planes
        sets = PerspectiveSet.all(planes, canvas: size)
        sheet = .canvas(size)
        if let selection {
            var g = [UInt8](repeating: 0, count: W * H)
            CAImage.context.render(selection, toBitmap: &g, rowBytes: W, bounds: all, format: .R8, colorSpace: nil)
            limit = g
        }
    }

    // MARK: Where things are

    /// The set whose first plane is `root`; nil: the canvas itself.
    public func set(_ root: UUID?) -> PerspectiveSet { sets.first { $0.root == root } ?? sheet }

    /// The set seen at a point (the last made on top) and which of its planes.
    public func plane(at q: CGPoint) -> (set: PerspectiveSet, plane: Int)? {
        for s in sets.reversed() { if let i = s.face(at: q) { return (s, i) } }
        return nil
    }

    /// The box round some canvas shapes, in whole pixels, a little over.
    private func box(_ outlines: [[CGPoint]]) -> CGRect {
        var r = CGRect.null
        for o in outlines { for p in o { r = r.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) } }
        guard !r.isNull else { return .null }
        return r.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(origin: .zero, size: size))
    }

    /// The planes an operation begun on `plane` may reach.
    private func reach(_ s: PerspectiveSet, _ plane: Int) -> (only: Int, home: Int) {
        (multi || s.faces.count == 1 ? -1 : plane, clip && s.root != nil ? -1 : min(plane, s.faces.count - 1))
    }

    private func outlines(_ poly: [CGPoint], on s: PerspectiveSet, _ plane: Int) -> [[CGPoint]] {
        let r = reach(s, plane)
        return s.faces.indices.filter { r.only < 0 || r.only == $0 }.compactMap { i in
            let p = s.piece(poly, on: i, past: r.home == i ? 4 : 0)
            return p.count > 2 ? p : nil
        }
    }

    // MARK: Laying

    /// `inks` (what is laid: as it looks, then in each of the document's planes) over `under` within
    /// `box`, as much as `cover` says (a place on the flat sheet, the pixel's size there, its index in the box).
    private func lay(_ inks: [PlaneInk], on s: PerspectiveSet, _ plane: Int, box b: CGRect, over under: PlanePatch, opacity: Double, heal: PlaneHeal,
                     cover: @escaping (SIMD2<Double>, Double, Int) -> Float) {
        lay(inks[0], onto: &now, on: s, plane, box: b, over: under, opacity: opacity, heal: heal, clip: !format.wide, cover: cover)
        guard !now.inks.isEmpty else { return }
        var own = now.inks
        now.inks = []
        for i in own.indices where i < under.inks.count && i + 1 < inks.count {
            lay(inks[i + 1], onto: &own[i], on: s, plane, box: b, over: under.inks[i], opacity: opacity, heal: heal, clip: true, cover: cover)
        }
        now.inks = own
    }

    private func lay(_ ink: PlaneInk, onto now: inout PlanePatch, on s: PerspectiveSet, _ plane: Int, box b: CGRect, over under: PlanePatch, opacity: Double, heal: PlaneHeal,
                     clip: Bool, cover: @escaping (SIMD2<Double>, Double, Int) -> Float) {
        guard !b.isNull, b.width >= 1, b.height >= 1 else { return }
        let x0 = Int(b.minX), y0 = Int(b.minY), w = Int(b.width), h = Int(b.height), W = W, op = Float(min(max(opacity, 0), 100) / 100)
        let faces = PlaneFaces(s), (only, home) = reach(s, plane)
        func base(_ x: Int, _ y: Int) -> Int { (y0 + y - under.y) * under.width + x0 + x - under.x }
        var add: [SIMD4<Float>]?, past = ink
        past.picture?.carries = true
        if heal != .off {
            var cov = [Bool](repeating: false, count: w * h), patch = [SIMD4<Float>](repeating: .zero, count: w * h), here = patch, known = cov
            cov.withUnsafeMutableBufferPointer { cov in patch.withUnsafeMutableBufferPointer { patch in here.withUnsafeMutableBufferPointer { here in known.withUnsafeMutableBufferPointer { known in
                let c = SendablePointer(cov.baseAddress!), p = SendablePointer(patch.baseAddress!), g = SendablePointer(here.baseAddress!), k = SendablePointer(known.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        let i = y * w + x
                        guard let q = faces.spot(Double(x0 + x) + 0.5, Double(y0 + y) + 0.5, only: only, home: home) else { continue }
                        c.p[i] = cover(q.w, q.px, i) * q.share > 0.01
                        g.p[i] = SIMD4<Float>(under.px[base(x, y)])
                    }
                }
                // what would be laid just past its edge, to compare with what's there
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w {
                        let i = y * w + x
                        guard !c.p[i], (x > 0 && c.p[i - 1]) || (x < w - 1 && c.p[i + 1]) || (y > 0 && c.p[i - w]) || (y < h - 1 && c.p[i + w]),
                              let q = faces.spot(Double(x0 + x) + 0.5, Double(y0 + y) + 0.5, only: only, home: home) else { continue }
                        p.p[i] = past.at(q); k.p[i] = true
                    }
                }
            } } } }
            add = PlaneBlend.correction(patch: patch, base: here, inside: cov, known: known, w: w, h: h, luminance: heal == .luminance)
        }
        var marks = now.touched.isEmpty ? [UInt8](repeating: 0, count: now.px.count) : now.touched
        now.touched = []
        now.px.withUnsafeMutableBufferPointer { px in marks.withUnsafeMutableBufferPointer { touched in
            let out = SendablePointer(px.baseAddress!), t = SendablePointer(touched.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let i = y * w + x, o = (y0 + y) * W + x0 + x
                    guard let q = faces.spot(Double(x0 + x) + 0.5, Double(y0 + y) + 0.5, only: only, home: home) else { continue }
                    var a = cover(q.w, q.px, i) * q.share * op
                    if let limit = self.limit { a *= Float(limit[o]) / 255 }
                    guard a > 0.0005 else { continue }
                    var c = ink.at(q)
                    guard c.w > 0 else { continue }
                    if let add { c += add[i] * c.w; c = simd_max(c, .zero); if clip { c = simd_min(c, SIMD4(repeating: c.w)) } }
                    let was = SIMD4<Float>(under.px[base(x, y)])
                    out.p[o] = PlanePixel(c * a + was * (1 - c.w * a))
                    t.p[o] = 1
                }
            }
        } }
        now.touched = marks
        changed = true
    }

    // MARK: Strokes (Stamp, Brush)

    private struct Stroke {
        var ink: Ink, brush: Brush, root: UUID?, plane: Int
        var from: PerspectiveSet?, shift = CGAffineTransform.identity
        var last: CGPoint, mask: [Float16], box: CGRect
    }
    private var stroke: Stroke?
    /// Stamp's source (⌥-click), and with Aligned the shift the first stroke since set.
    public private(set) var source: (root: UUID?, flat: CGPoint)?
    private var aligned: (root: UUID?, shift: CGAffineTransform)?

    /// ⌥-click with the Stamp tool.
    public func setSource(_ q: CGPoint) {
        aligned = nil
        if let (s, _) = plane(at: q), let w = s.flat(q) { source = (s.root, w) } else { source = (nil, q) }
    }

    /// Where the Stamp takes from while it's at `q` (for the window's preview).
    public func stampSource(for q: CGPoint, aligned keep: Bool) -> CGPoint? {
        guard let source else { return nil }
        let (s, w) = spot(q), from = set(source.root)
        if let stroke, stroke.ink == .stamp { return from.canvas(w.applying(stroke.shift)) }
        if keep, let a = aligned, a.root == s.root { return from.canvas(w.applying(a.shift)) }
        return from.canvas(source.flat)
    }

    /// A canvas point on the sheet of the set it's on (off every plane: the canvas).
    private func spot(_ q: CGPoint) -> (PerspectiveSet, CGPoint) {
        if let (s, _) = plane(at: q), let w = s.flat(q) { return (s, w) }
        return (sheet, q)
    }

    public var canStamp: Bool { source != nil }

    @discardableResult
    public func beginStroke(_ ink: Ink, brush: Brush, at q: CGPoint, aligned keep: Bool = true) -> CGRect {
        guard stroke == nil else { return .null }
        let on = plane(at: q), s = on?.set ?? sheet, w = on.flatMap { $0.set.flat(q) } ?? q
        var st = Stroke(ink: ink, brush: brush, root: s.root, plane: on?.plane ?? 0, last: w, mask: [], box: .null)
        if ink == .stamp {
            guard let source else { return .null }
            st.from = set(source.root)
            if keep, let a = aligned, a.root == s.root { st.shift = a.shift } else {
                st.shift = CGAffineTransform(translationX: source.flat.x - w.x, y: source.flat.y - w.y)
                aligned = (s.root, st.shift)
            }
        }
        open()
        st.mask = [Float16](repeating: 0, count: W * H)
        stroke = st
        return dab(to: w)
    }

    @discardableResult
    public func moveStroke(to q: CGPoint) -> CGRect {
        guard let st = stroke else { return .null }
        // still on the same set, or carried on past it
        let s = set(st.root)
        guard let w = s.flat(q, past: st.plane) else { return .null }
        return dab(to: w)
    }

    private func dab(to w: CGPoint) -> CGRect {
        guard var st = stroke else { return .null }
        let r = max(st.brush.diameter, 1) / 2, a = SIMD2(st.last), b = SIMD2(w), s = set(st.root)
        let f = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -r - 1, dy: -r - 1)
        let bx = box(outlines([CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY), CGPoint(x: f.maxX, y: f.maxY), CGPoint(x: f.minX, y: f.maxY)], on: s, st.plane))
        st.last = w; st.box = st.box.union(bx)
        guard !bx.isNull else { stroke = st; return .null }
        let core = r * min(max(st.brush.hardness, 0), 100) / 100, along = b - a, len = simd_length_squared(along), W = W, x0 = Int(bx.minX), y0 = Int(bx.minY), bw = Int(bx.width)
        var mask = st.mask
        st.mask = []; stroke = nil                                        // the one copy, written in place
        mask.withUnsafeMutableBufferPointer { m in
            let m = SendablePointer(m.baseAddress!)
            with(st) { lay($0, on: s, st.plane, box: bx, over: before, opacity: st.brush.opacity, heal: .off) { p, px, i in
                let t = len > 0 ? min(max(simd_dot(p - a, along) / len, 0), 1) : 0, d = simd_length(p - a - along * t)
                // a soft edge from the core out; never sharper than a pixel
                let soft = max(r - core, px), u = min(max((d - (r - soft)) / soft, 0), 1), k = Float16(1 - u * u * (3 - 2 * u))
                let o = (y0 + i / bw) * W + x0 + i % bw
                if k > m.p[o] { m.p[o] = k }
                return Float(m.p[o])
            } }
        }
        st.mask = mask
        stroke = st
        return bx
    }

    private func with(_ st: Stroke, _ body: ([PlaneInk]) -> Void) {
        switch st.ink {
        case .stamp:
            let faces = PlaneFaces(st.from ?? sheet)
            Self.pixels(before) { body($0.map { PlaneInk(picture: $0, faces: faces, map: st.shift) }) }
        case .color(let c):
            func flat(_ n: RGB) -> PlaneInk { PlaneInk(color: SIMD4(Float(n.r), Float(n.g), Float(n.b), 1)) }
            let own = format.space.ink.map { p in (p.isLab ? [InkPlane.cmy] : [.cmy, .k]).map { flat($0.numbers(p.ink(c))) } } ?? []
            body([flat(DocumentPixels.documentNumbers(c, in: format.space))] + own)
        }
    }

    /// Samplers of a patch: how it looks, then its planes.
    private static func pixels(_ p: PlanePatch, carries: Bool = false, _ body: ([PlaneSampler]) -> Void) {
        func next(_ rest: ArraySlice<PlanePatch>, _ so: [PlaneSampler]) {
            guard let q = rest.first else { return body(so) }
            q.px.withUnsafeBufferPointer { next(rest.dropFirst(), so + [PlaneSampler(px: $0.baseAddress!, x: q.x, y: q.y, w: q.width, h: q.height, carries: carries)]) }
        }
        next(([p] + p.inks)[...], [])
    }

    @discardableResult
    public func endStroke() -> CGRect {
        guard let st = stroke else { return .null }
        stroke = nil
        if st.brush.heal != .off, !st.box.isNull {
            // healed once the whole stroke is there: from how it was, all over again
            put(before.cropped(st.box))
            let W = W, x0 = Int(st.box.minX), y0 = Int(st.box.minY), bw = Int(st.box.width)
            st.mask.withUnsafeBufferPointer { m in
                let m = SendablePointer(UnsafeMutablePointer(mutating: m.baseAddress!))
                with(st) { lay($0, on: set(st.root), st.plane, box: st.box, over: before, opacity: st.brush.opacity, heal: st.brush.heal) { _, _, i in
                    Float(m.p[(y0 + i / bw) * W + x0 + i % bw])
                } }
            }
        }
        close(st.box)
        return st.box
    }

    // MARK: The marquee and what floats

    /// The marquee, dragged from one canvas point to another on the plane the first is on.
    public func select(from a: CGPoint, to b: CGPoint) {
        guard let (s, i) = plane(at: a), let p = s.flat(a), let q = s.flat(b, past: i) else { marquee = nil; return }
        var r = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
        if !multi { r = r.intersection(sheetRect(s, i)) }
        marquee = r.isNull || r.width < 0.5 || r.height < 0.5 ? nil : Marquee(root: s.root, rect: r, plane: i)
    }

    /// Double-click with the Marquee tool: the whole plane.
    public func selectPlane(at q: CGPoint) {
        guard let (s, i) = plane(at: q) else { return }
        marquee = Marquee(root: s.root, rect: sheetRect(s, i), plane: i)
    }

    private func sheetRect(_ s: PerspectiveSet, _ i: Int) -> CGRect {
        let f = s.faces[i], a = f.flat(.zero), b = f.flat(SIMD2(f.width, f.height))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The marquee's outline (or the piece's), on the canvas.
    public var selectionOutlines: [[CGPoint]] {
        if let p = piece { return outlines(Self.corners(p.rect, p.place), on: set(p.root), p.plane) }
        if let m = marquee { return outlines(Self.corners(m.rect, .identity), on: set(m.root), m.plane) }
        return []
    }

    static func corners(_ r: CGRect, _ t: CGAffineTransform) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(t) }
    }

    /// Whether a canvas point is in the marquee or the piece.
    public func isSelected(_ q: CGPoint) -> Bool {
        let (root, rect, place, plane) = piece.map { ($0.root, $0.rect, $0.place, $0.plane) } ?? marquee.map { ($0.root, $0.rect, .identity, $0.plane) } ?? (nil, .null, .identity, 0)
        let s = set(root)
        guard !rect.isNull, root == nil || s.face(at: q) != nil || !clip, let w = s.flat(q, past: min(plane, s.faces.count - 1)) else { return false }
        return rect.contains(w.applying(place.inverted()))
    }

    private func pixels(of r: CGRect, on s: PerspectiveSet, _ plane: Int) -> PlanePatch? {
        let b = box(outlines(Self.corners(r, .identity), on: s, plane)).insetBy(dx: -8, dy: -8).intersection(CGRect(origin: .zero, size: size))
        return b.isNull || b.width < 1 || b.height < 1 ? nil : now.cropped(b)
    }

    /// ⌥-drag: a copy of what's in the marquee, floating where it is.
    @discardableResult
    public func float() -> Bool {
        guard piece == nil, let m = marquee else { return false }
        let s = set(m.root)
        guard let p = pixels(of: m.rect, on: s, m.plane) else { return false }
        remember()
        piece = Piece(pixels: p, from: s, rect: m.rect, place: .identity, root: m.root, plane: m.plane, under: nil, pasted: false)
        return true
    }

    /// ⌘-drag (Move Mode: Source): fills the marquee with what is where it's dragged to.
    @discardableResult
    public func fill(from q: CGPoint, grabbed a: CGPoint) -> CGRect {
        guard let m = marquee else { return .null }
        let s = set(m.root)
        guard let p = s.flat(a, past: m.plane), let w = s.flat(q, past: m.plane) else { return .null }
        let d = CGPoint(x: w.x - p.x, y: w.y - p.y), old = lift()
        if piece == nil { remember() }
        let r = m.rect.offsetBy(dx: d.x, dy: d.y)
        guard let px = pixels(of: r, on: s, m.plane) else { return old }
        piece = Piece(pixels: px, from: s, rect: r, place: CGAffineTransform(translationX: -d.x, y: -d.y), root: m.root, plane: m.plane, under: nil, pasted: false)
        return old.union(refresh())
    }

    /// ⌘V: an image, floating at the top left (or with its top left at `at`), not on a plane yet.
    @discardableResult
    public func paste(_ image: CGImage, at: CGPoint = .zero) -> CGRect {
        let old = drop(), s = CGSize(width: image.width, height: image.height)
        remember()
        let px = PlanePatch(image.ciKeepingInk(), rect: CGRect(origin: .zero, size: s), height: s.height, format: format)
        piece = Piece(pixels: px, from: .canvas(s), rect: CGRect(origin: .zero, size: s), place: CGAffineTransform(translationX: at.x, y: at.y), root: nil, plane: 0, under: nil, pasted: true)
        marquee = nil
        return old.union(refresh())
    }

    /// Drags the piece: what was under `a` when it was at `start` goes under `q`, on the plane there.
    @discardableResult
    public func movePiece(from start: Piece, grabbed a: CGPoint, to q: CGPoint, straight: Bool = false) -> CGRect {
        guard piece != nil, let p = set(start.root).flat(a, past: start.plane) else { return .null }
        let grab = p.applying(start.place.inverted())
        // onto the plane under the pointer; over none, on along the one it's on
        let on = plane(at: q).flatMap { multi || start.root == nil || ($0.set.root == start.root && $0.plane == start.plane) ? $0 : nil }
        let root = on?.set.root ?? piece!.root, i = on?.plane ?? piece!.plane, s = set(root)
        guard var w = on?.set.flat(q) ?? s.flat(q, past: min(i, s.faces.count - 1)) else { return .null }
        if straight, root == start.root { if abs(w.x - p.x) > abs(w.y - p.y) { w.y = p.y } else { w.x = p.x } }
        var t = start.place
        t.tx = 0; t.ty = 0
        let g = grab.applying(t)
        t.tx = w.x - g.x; t.ty = w.y - g.y
        return setPiece(t, root: root, plane: i)
    }

    /// The piece put elsewhere, turned or sized (the Transform tool). Flat px.
    @discardableResult
    public func setPiece(_ t: CGAffineTransform, root: UUID?? = nil, plane: Int? = nil) -> CGRect {
        guard piece != nil, abs(t.a * t.d - t.b * t.c) > 1e-8 else { return .null }
        let old = lift()
        piece!.place = t
        if let root { piece!.root = root }
        if let plane { piece!.plane = plane }
        return old.union(refresh())
    }

    /// Flip (left to right) and Flop (top to bottom).
    @discardableResult
    public func flip(horizontal: Bool) -> CGRect {
        guard let p = piece else { return .null }
        let c = CGPoint(x: p.rect.midX, y: p.rect.midY)
        remember()
        let m = CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: horizontal ? -1 : 1, y: horizontal ? 1 : -1).translatedBy(x: -c.x, y: -c.y)
        return setPiece(m.concatenating(p.place))
    }

    /// Takes the piece off the picture (it's still floating).
    private func lift() -> CGRect {
        guard let u = piece?.under else { return .null }
        put(u)
        piece!.under = nil
        return u.box
    }

    /// The piece drawn again, with the settings as they are now.
    @discardableResult
    public func refresh() -> CGRect {
        guard piece != nil else { return .null }
        let old = lift(), p = piece!, s = set(p.root), b = box(outlines(Self.corners(p.rect, p.place), on: s, p.plane))
        guard !b.isNull, b.width >= 1, b.height >= 1 else { return old }
        let under = now.cropped(b), inv = p.place.inverted(), r = p.rect
        let k = max(hypot(inv.a, inv.b), hypot(inv.c, inv.d)), mid = SIMD2(Double(r.midX), Double(r.midY)), half = SIMD2(Double(r.width / 2), Double(r.height / 2)), soft = feather > 1 ? feather : 0
        // the inside of the feather's edge, so a pasted picture has pixels wherever it shows
        let faces = PlaneFaces(p.from)
        Self.pixels(p.pixels, carries: true) { samplers in
            lay(samplers.map { PlaneInk(picture: $0, faces: faces, map: inv) }, on: s, p.plane, box: b, over: under, opacity: opacity, heal: heal) { w, one, _ in
                let q = SIMD2(inv.a * w.x + inv.c * w.y + inv.tx, inv.b * w.x + inv.d * w.y + inv.ty), d = simd_abs(q - mid) - half
                let e = max(d.x, d.y)                                      // below 0 inside
                if soft > 0 { let u = min(max(-e / soft, 0), 1); return Float(u * u * (3 - 2 * u)) }
                return Float(min(max(0.5 - e / (one * k), 0), 1))
            }
        }
        piece!.under = under
        return old.union(b)
    }

    /// Puts the piece down for good; the marquee goes.
    @discardableResult
    public func drop() -> CGRect {
        guard let p = piece else { marquee = nil; return .null }
        if let u = p.under {
            var s = state
            s.pixels = u; s.piece?.under = nil
            past.append(s); future = []
            before.paste(now.cropped(u.box))
        }
        piece = nil; marquee = nil
        return p.under?.box ?? .null
    }

    /// Delete: throws the piece away.
    @discardableResult
    public func discardPiece() -> CGRect {
        guard piece != nil else { return .null }
        remember()
        let b = lift()
        piece = nil; marquee = nil
        return b
    }

    private func put(_ p: PlanePatch) { now.paste(p) }

    // MARK: Measuring

    /// Canvas points measured along their plane: flat px and degrees (0 along its first edge, up to 90 either way… 180). Nil off the planes.
    public func measure(_ a: CGPoint, _ b: CGPoint) -> (length: Double, angle: Double)? {
        guard let (s, i) = plane(at: a), let p = s.flat(a), let q = s.flat(b, past: i) else { return nil }
        let d = CGPoint(x: q.x - p.x, y: q.y - p.y)
        return (hypot(d.x, d.y), atan2(-d.y, d.x) * 180 / .pi)
    }

    /// The picture's colour at a point (the Eyedropper).
    public func color(at q: CGPoint) -> RGB? {
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down))
        guard x >= 0, y >= 0, x < W, y < H else { return nil }
        let c = SIMD4<Float>(now.px[y * W + x])
        guard c.w > 0 else { return nil }
        return DocumentPixels.compositorColor(RGB(Double(c.x / c.w), Double(c.y / c.w), Double(c.z / c.w)), from: format.space)
    }

    // MARK: Undo

    private struct State { var planes: [PerspectivePlane], marquee: Marquee?, piece: Piece?, changed: Bool, pixels: PlanePatch? }
    private var past: [State] = [], future: [State] = []
    private var opened: State?
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    private var state: State { State(planes: planes, marquee: marquee, piece: piece, changed: changed, pixels: nil) }

    /// Call before a change of the planes, the marquee or the piece.
    public func remember() {
        past.append(state); future = []
        if past.count > 100 { past.removeFirst() }
    }

    func dropLastStep() { _ = past.popLast() }

    private func open() { drop(); opened = state }

    /// A stroke is over: how its box was goes on the list.
    private func close(_ b: CGRect) {
        guard var s = opened else { return }
        opened = nil
        guard !b.isNull else { return }
        s.pixels = before.cropped(b)
        before.paste(now.cropped(b))
        past.append(s); future = []
        if past.count > 100 { past.removeFirst() }
    }

    @discardableResult public func undo() -> CGRect { step(&past, &future) }
    @discardableResult public func redo() -> CGRect { step(&future, &past) }

    private func step(_ from: inout [State], _ to: inout [State]) -> CGRect {
        guard stroke == nil, let s = from.popLast() else { return .null }
        // the piece off first, so what's under it is what the steps are about
        var here = state, b = piece?.under?.box ?? .null
        if piece != nil { _ = lift() }
        if let p = s.pixels { here.pixels = now.cropped(p.box); put(p); before.paste(p); b = b.union(p.box) }
        to.append(here)
        planes = s.planes; marquee = s.marquee; piece = s.piece; changed = s.changed
        piece?.under = nil
        return b.union(refresh())
    }

    // MARK: The result

    /// The picture as it is now, `box` of it made `k` times the size (for the window).
    public func image(_ b: CGRect? = nil) -> CGImage? {
        let all = CGRect(origin: .zero, size: size), r = (b ?? all).integral.intersection(all)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        return Self.image(now.cropped(r), format)
    }

    static func image(_ p: PlanePatch, _ f: DocPixelFormat) -> CGImage? {
        let d = p.px.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: d as CFData) else { return nil }
        let out = CGImage(width: p.width, height: p.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: p.width * 8, space: f.space.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric)
        if let profile = f.space.ink, let a = p.inks.first, let b = p.inks.last {
            func straight(_ q: PlanePatch, _ i: Int, _ c: Int) -> Int {
                let v = SIMD4<Float>(q.px[i])
                return v.w <= 0 ? 0 : Int((65535 * (1 - min(max(v[c] / v.w, 0), 1))).rounded())
            }
            var own = InkBitmap.make(p.width, p.height, bits: 16, ink: { i, c in c == 3 ? straight(b, i, 0) : straight(a, i, c) },
                                     alpha: { Int((65535 * min(max(Float(a.px[$0].w), 0), 1)).rounded()) }, lab: profile.isLab)
            own?.profile = profile
            out?.carriedInk = own
        }
        return out
    }

    /// The pixels that changed, the rest clear, and their box; nil when nothing did.
    func result() -> (image: CGImage, mask: CIImage, box: CGRect)? {
        var x0 = W, y0 = H, x1 = -1, y1 = -1
        for y in 0..<H { for x in 0..<W where now.touched[y * W + x] != 0 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0 else { return nil }
        let b = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        var p = now.cropped(b)
        for i in p.px.indices where p.touched[i] == 0 {
            p.px[i] = .zero
            for k in p.inks.indices { p.inks[k].px[i] = .zero }
        }
        let grey = CIImage(bitmapData: Data(p.touched.map { $0 == 0 ? 0 : 255 }), bytesPerRow: p.width, size: b.size, format: .R8, colorSpace: nil)
            .applyingFilter("CIColorMatrix", parameters: ["inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0)])
        return Self.image(p, format).map { ($0, grey, b) }
    }

    /// Whether the result can go into `l` itself: a pixel layer that shows just as its pixels are.
    public static func writesInto(_ l: DocLayer) -> Bool {
        guard case .paint = l.content, l.locks.canPaint || l.isBackground && !l.locks.pixels, l.visible, !l.clipped else { return false }
        return l.opacity == 1 && l.fill == 1 && l.blend == .normal && l.mask == nil && l.vectorMask == nil && l.styles.isEmpty && l.filters.isEmpty
            && l.blendIf == nil && l.advancedBlending == nil
    }

    /// What the tools work on: the picture up to the active layer, as it shows.
    public convenience init(_ d: PhotonDocument, active: UUID?, renderer: DocumentRenderer, selection: Mask? = nil) {
        self.init(ContentAwareDocument.composite(d, upTo: active, renderer: renderer), canvas: d.canvas, planes: d.planes,
                  selection: selection.map { ContentAwareDocument.selectionImage($0, doc: d, package: renderer.package) })
        lens = d.photoLens(renderer.package)
    }

    /// OK: the planes are kept in the document, and what changed goes into the active pixel layer, or on a
    /// new one above it when that isn't one. Returns the layer; nil when no pixel changed.
    @discardableResult
    public func commit(to d: inout PhotonDocument, active: UUID?, renderer: DocumentRenderer) throws -> UUID? {
        drop()
        d.planes = planes
        guard let r = result() else { return nil }
        let pkg = renderer.package, patch = r.image.ciKeepingInk()
        if let a = active, let l = d.layer(a), Self.writesInto(l) {
            let frame = LayerBaking.frame(of: [l], in: d), ext = CGRect(origin: .zero, size: frame.size)
            let own = DocumentPixelMove.layerPixels([l], frame: frame, in: d, renderer: renderer)
            let at = CGAffineTransform(translationX: r.box.minX - frame.minX, y: frame.maxY - r.box.maxY)
            let clear = CIImage(color: .clear).cropped(to: ext), black = CIImage(color: .black).cropped(to: ext)
            let mixed = own.keepingInk(with: patch.keepingInk { $0.transformed(by: at) }) { own, patch in
                patch.composited(over: clear)
                    .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: own.composited(over: clear),
                                                                    kCIInputMaskImageKey: r.mask.transformed(by: at).composited(over: black)]).cropped(to: ext)
            }
            guard let cg = renderer.cgImage(mixed, format: d.canvas.pixelFormat) else { throw DocumentError.unreadable(pkg.directory, "couldn't render the result") }
            let n = try DocumentPixelMove.replacingContent(l, with: LayerBaking.content(try pkg.addAsset(image: cg, format: d.canvas.pixelFormat), frame), in: d, package: pkg)
            d.update(a) { $0 = n }
            return a
        }
        let on = patch.keepingInk { $0.transformed(by: CGAffineTransform(translationX: r.box.minX, y: CGFloat(H) - r.box.maxY)) }
        let layer = try ContentAwareDocument.bitmapLayer(on, name: "Vanishing Point", in: d, renderer: renderer)
        d.insert(layer, above: active)
        return layer.id
    }
}

// MARK: - The planes, by hand

extension VanishingPoint {
    /// A plane through four canvas points in order; nil when they can't be one.
    @discardableResult
    public func addPlane(_ corners: [CGPoint]) -> UUID? {
        guard PerspectiveSet.isConvex(corners) else { return nil }
        var p = PerspectivePlane(corners)
        p.lens = lens?.length; p.centre = lens?.centre
        planes.append(p)
        return p.id
    }

    /// The set a plane belongs to, and which of its planes it is.
    public func place(of id: UUID) -> (set: PerspectiveSet, plane: Int)? {
        for s in sets { if let i = s.faces.firstIndex(where: { $0.id == id }) { return (s, i) } }
        return nil
    }

    /// A plane's corners on the canvas (of one that isn't a plane just now, too).
    public func corners(of id: UUID) -> [CGPoint] {
        if let (s, i) = place(of: id) { return s.faces[i].quad }
        return planes.first { $0.id == id }?.corners ?? []
    }

    public func quality(of id: UUID) -> PerspectivePlane.Quality { place(of: id)?.set.quality ?? .invalid }

    /// ⌘-drag from the middle of an edge: a new plane square to `parent`, out to the pointer.
    @discardableResult
    public func tearOff(_ parent: UUID, edge: Int, to q: CGPoint) -> UUID? {
        guard let (s, _) = place(of: parent), let f = s.fold(from: parent, edge: edge, to: q) else { return nil }
        let p = PerspectivePlane(f)
        planes.append(p)
        return p.id
    }

    /// The angle of a plane that hangs on another; the planes stay as they are if it can't be seen so.
    @discardableResult
    public func setAngle(_ id: UUID, _ angle: Double) -> Bool {
        guard let i = planes.firstIndex(where: { $0.id == id }), planes[i].fold != nil else { return false }
        let was = planes
        planes[i].fold!.angle = angle
        if place(of: id) == nil { planes = was; return false }
        return true
    }

    /// The angle that takes a hanging plane's far edge nearest to `q` (⌥-drag on that edge's middle).
    public func angle(of id: UUID, toward q: CGPoint) -> Double? {
        guard let f = planes.first(where: { $0.id == id })?.fold, let (s, _) = place(of: id), let on = s.faces.first(where: { $0.id == f.parent }) else { return nil }
        var best: (Double, Double)?
        func look(_ a: Double) {
            var g = f; g.angle = a
            guard let h = s.hung(id, g, on: on) else { return }
            let m = h.toCanvas.apply(h.width / 2, h.height), d = hypot(m.x - q.x, m.y - q.y)
            if best == nil || d < best!.1 { best = (a, d) }
        }
        for k in 0..<180 { look(Double(k) * 2) }
        if let b = best { for k in -20...20 { look(b.0 + Double(k) / 10) } }
        return best.map { (($0.0 * 10).rounded() / 10 + 360).truncatingRemainder(dividingBy: 360) }
    }

    /// Moves a corner of a first plane; of a hanging one, the two edges that meet there.
    public func moveCorner(_ id: UUID, _ c: Int, to q: CGPoint) {
        guard let i = planes.firstIndex(where: { $0.id == id }) else { return }
        if planes[i].fold == nil {
            guard planes[i].corners.indices.contains(c) else { return }
            planes[i].corners[c] = q
            return
        }
        guard let (s, k) = place(of: id), let l = s.seen(k, q) else { return }
        let f = s.faces[k]
        var r = CGRect(x: 0, y: 0, width: f.width, height: f.height)
        if c == 0 || c == 3 { r = CGRect(x: min(l.x, f.width - 1), y: 0, width: max(f.width - l.x, 1), height: r.height) } else { r.size.width = max(l.x, 1) }
        if c > 1 { r.size.height = max(l.y, 1) }
        planes.resize(id, to: r, canvas: size)
    }

    /// Pulls edge `e` (0 between corners 0 and 1…) to the pointer, along the perspective.
    public func moveEdge(_ id: UUID, _ e: Int, to q: CGPoint) {
        guard let (s, k) = place(of: id), let l = s.seen(k, q) else { return }
        let f = s.faces[k]
        var r = CGRect(x: 0, y: 0, width: f.width, height: f.height)
        switch e & 3 {
        case 0: let y = min(l.y, f.height - 1); r.origin.y = y; r.size.height = f.height - y
        case 1: r.size.width = max(l.x, 1)
        case 2: r.size.height = max(l.y, 1)
        default: let x = min(l.x, f.width - 1); r.origin.x = x; r.size.width = f.width - x
        }
        if planes.first(where: { $0.id == id })?.fold != nil, e & 3 == 0 { return }             // its hinge
        planes.resize(id, to: r, canvas: size)
    }

    /// Moves a plane along itself, from under one canvas point to under another.
    public func movePlane(_ id: UUID, from a: CGPoint, to q: CGPoint) {
        guard let (s, k) = place(of: id), let l = s.seen(k, a), let m = s.seen(k, q) else { return }
        let f = s.faces[k]
        planes.resize(id, to: CGRect(x: m.x - l.x, y: planes.first { $0.id == id }?.fold == nil ? m.y - l.y : 0, width: f.width, height: f.height), canvas: size)
    }

    /// The lines of a plane's grid, `step` flat px apart.
    public func grid(_ id: UUID, step: Double) -> [(CGPoint, CGPoint)] {
        guard let (s, i) = place(of: id), step >= 1 else { return [] }
        let f = s.faces[i]
        func at(_ x: Double, _ y: Double) -> CGPoint { let q = f.toCanvas.apply(x, y); return CGPoint(x: q.x, y: q.y) }
        let nx = Int(f.width / step), ny = Int(f.height / step)
        guard nx + ny < 2000 else { return [] }
        return (0...max(nx, 0)).dropFirst().map { (at(Double($0) * step, 0), at(Double($0) * step, f.height)) }
            + (0...max(ny, 0)).dropFirst().map { (at(0, Double($0) * step), at(f.width, Double($0) * step)) }
    }

    /// A round brush as it lies at a canvas point.
    public func outline(of diameter: Double, at q: CGPoint) -> [CGPoint] {
        let circle = (0..<48).map { k -> (Double, Double) in let a = Double(k) / 48 * 2 * .pi; return (cos(a) * diameter / 2, sin(a) * diameter / 2) }
        guard let (s, i) = plane(at: q), let w = s.flat(q) else { return circle.map { CGPoint(x: q.x + $0.0, y: q.y + $0.1) } }
        return circle.compactMap { s.canvas(CGPoint(x: w.x + $0.0, y: w.y + $0.1), on: i) }
    }

    // MARK: Pieces, by hand

    /// Takes back a `remember` after which nothing changed.
    public func forget() { dropLastStep() }

    /// ⌥-drag on what floats: that one is put down, and another like it floats.
    public func duplicate() {
        guard var p = piece else { return }
        drop()
        remember()
        p.under = nil
        piece = p
    }

    /// Moves the marquee (not its pixels) from under one canvas point to under another.
    public func moveMarquee(from start: Marquee, grabbed a: CGPoint, to q: CGPoint) {
        let s = set(start.root)
        guard let p = s.flat(a, past: start.plane), let w = s.flat(q, past: start.plane) else { return }
        marquee = start
        marquee!.rect = start.rect.offsetBy(dx: w.x - p.x, dy: w.y - p.y)
    }

    /// A canvas point on the sheet the piece lies on.
    public func flat(_ q: CGPoint, for p: Piece) -> CGPoint? { set(p.root).flat(q, past: p.plane) }
    /// The piece's corners on its sheet, and there on the canvas.
    public func corners(of p: Piece) -> [CGPoint] { Self.corners(p.rect, p.place) }
    public func canvas(_ w: CGPoint, for p: Piece) -> CGPoint? { set(p.root).canvas(w) }
}

extension PhotonDocument {
    /// The lens of the photo that fills the canvas, from what the camera wrote in it: its length in canvas px and
    /// the middle of its view. Nil without a photo that says.
    public func photoLens(_ package: DocumentPackage) -> (length: Double, centre: CGPoint?)? {
        for l in allLayers.reversed() where l.visible {
            guard case .image(let c) = l.content, c.transform.distortion == nil, c.transform.warp == nil, abs(abs(c.transform.scaleX) - abs(c.transform.scaleY)) < 0.01 * abs(c.transform.scaleX) else { continue }
            let k = abs(c.transform.scaleX), whole = c.settings.crop == EditSettings().crop
            guard Double(c.pixelWidth) * k > size.width * 0.5, Double(c.pixelHeight) * k > size.height * 0.5 else { continue }
            let url = c.linkedPath.map { URL(fileURLWithPath: $0) } ?? package.assetURL(c.assetID)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
                  let f = Upright.focal(p, width: w, height: h) else { continue }
            return (f * k, whole ? CGPoint(x: c.transform.x, y: c.transform.y) : nil)
        }
        return nil
    }
}
