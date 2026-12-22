import CoreGraphics
import Foundation

/// Photoshop's Smart Guides: the lines and distances shown while something is moved or drawn next
/// to other layers, and where it snaps. Canvas px, top-left origin.
public struct SmartGuides: Equatable, Sendable {
    /// Edges or centres in line.
    public struct Line: Equatable, Sendable {
        public var vertical: Bool
        public var position: Double
        public var from: Double, to: Double
        public init(vertical: Bool, position: Double, from: Double, to: Double) {
            self.vertical = vertical; self.position = position; self.from = from; self.to = to
        }
    }
    /// A distance, level or upright.
    public struct Gap: Equatable, Sendable {
        public var from: CGPoint, to: CGPoint
        public init(_ from: CGPoint, _ to: CGPoint) { self.from = from; self.to = to }
        public var length: Double { Double(abs(to.x - from.x) + abs(to.y - from.y)) }
        public var vertical: Bool { from.x == to.x }
    }

    public var lines: [Line] = []
    public var gaps: [Gap] = []
    public init(lines: [Line] = [], gaps: [Gap] = []) { self.lines = lines; self.gaps = gaps }
    public var isEmpty: Bool { lines.isEmpty && gaps.isEmpty }

    /// Where a dragged box may land.
    public struct Targets: Sendable {
        /// Guides, grid lines, the canvas's edges and centre: any edge or the centre lands on them.
        public var xs: [Double], ys: [Double]
        /// Other layers: edges land on edges, centres on centres.
        public var boxes: [CGRect]
        /// Also where the distances to the layers on either side come out equal.
        public var spacing: Bool
        public init(xs: [Double] = [], ys: [Double] = [], boxes: [CGRect] = [], spacing: Bool = true) {
            self.xs = xs; self.ys = ys; self.boxes = boxes; self.spacing = spacing
        }
    }

    // MARK: Snapping

    /// A drag of `box` by `d`, moved to the nearest place within `threshold`, across and down
    /// separately. `x` or `y` false: that way stays as it is (⇧ keeps the drag level).
    public static func snap(_ d: CGPoint, box: CGRect, to t: Targets, threshold: Double, x: Bool = true, y: Bool = true) -> CGPoint {
        let b = box.standardized.offsetBy(dx: d.x, dy: d.y)
        return CGPoint(x: Double(d.x) + (x ? adjustment(b, t.xs, t.boxes, t.spacing, threshold) : 0),
                       y: Double(d.y) + (y ? adjustment(flip(b), t.ys, t.boxes.map(flip), t.spacing, threshold) : 0))
    }

    /// How far `b` moves sideways to be in place.
    private static func adjustment(_ b: CGRect, _ xs: [Double], _ boxes: [CGRect], _ spacing: Bool, _ threshold: Double) -> Double {
        var best: Double?
        func offer(_ a: Double, atLeast better: Double = 0) {
            if abs(a) <= threshold, abs(a) + better < abs(best ?? .infinity) { best = a }
        }
        let edges = [Double(b.minX), Double(b.maxX)], mid = Double(b.midX)
        for c in xs { for p in edges + [mid] { offer(c - p) } }
        for o in boxes {
            for e in [Double(o.minX), Double(o.maxX)] { for p in edges { offer(e - p) } }
            offer(Double(o.midX) - mid)
        }
        // in line beats evenly spaced when they're as near
        if spacing { for left in evenlySpaced(b, boxes, slack: threshold) { offer(left - Double(b.minX), atLeast: 0.01) } }
        return best ?? 0
    }

    /// The left edges that space `b` evenly with the boxes in its row.
    private static func evenlySpaced(_ b: CGRect, _ boxes: [CGRect], slack: Double) -> [Double] {
        let row = Row(b, boxes, slack: slack)
        var out: [Double] = []
        if let l = row.left, let r = row.right { out.append(Double(l.maxX + r.minX - b.width) / 2) }
        if let l = row.left, let g = row.leftGap { out.append(Double(l.maxX) + g) }
        if let r = row.right, let g = row.rightGap { out.append(Double(r.minX) - g - Double(b.width)) }
        return out
    }

    /// The boxes beside `b` that it passes when moved sideways: the nearest each way, and the one after.
    private struct Row {
        var left: CGRect?, right: CGRect?, left2: CGRect?, right2: CGRect?
        init(_ b: CGRect, _ boxes: [CGRect], slack: Double) {
            left = Self.next(b, boxes, slack, toLeft: true); right = Self.next(b, boxes, slack, toLeft: false)
            left2 = left.flatMap { Self.next($0, boxes, 0, toLeft: true) }
            right2 = right.flatMap { Self.next($0, boxes, 0, toLeft: false) }
        }
        var leftGap: Double? { if let left, let left2 { Double(left.minX - left2.maxX) } else { nil } }
        var rightGap: Double? { if let right, let right2 { Double(right2.minX - right.maxX) } else { nil } }

        private static func next(_ b: CGRect, _ boxes: [CGRect], _ slack: Double, toLeft: Bool) -> CGRect? {
            let beside = boxes.filter { o in
                guard o != b, min(o.maxY, b.maxY) - max(o.minY, b.minY) > 0 else { return false }
                return toLeft ? Double(o.maxX) <= Double(b.minX) + slack && o.minX < b.minX : Double(o.minX) >= Double(b.maxX) - slack && o.maxX > b.maxX
            }
            return toLeft ? beside.max { $0.maxX < $1.maxX } : beside.min { $0.minX < $1.minX }
        }
    }

    // MARK: What to show

    /// The lines and equal distances for `box` where it is now. `canvas`: its centre lines count too.
    public static func marks(for box: CGRect, among boxes: [CGRect], canvas: CGRect? = nil, spacing: Bool = true) -> SmartGuides {
        let b = box.standardized
        var out = SmartGuides()
        out.lines = lines(b, boxes, canvas, vertical: true) + lines(flip(b), boxes.map(flip), canvas.map(flip), vertical: false)
        if spacing {
            out.gaps = equalGaps(b, boxes) + equalGaps(flip(b), boxes.map(flip)).map { Gap(flip($0.from), flip($0.to)) }
        }
        return out
    }

    /// Closer than this counts as in line: half a pixel, what an artboard's whole-pixel moves leave.
    private static let near = 0.5

    private static func lines(_ b: CGRect, _ boxes: [CGRect], _ canvas: CGRect?, vertical: Bool) -> [Line] {
        var out: [Line] = []
        func add(_ at: Double, _ from: CGFloat, _ to: CGFloat) {
            if let i = out.firstIndex(where: { abs($0.position - at) <= near }) {
                out[i].from = min(out[i].from, Double(from)); out[i].to = max(out[i].to, Double(to))
            } else { out.append(Line(vertical: vertical, position: at, from: Double(from), to: Double(to))) }
        }
        if let c = canvas, abs(c.midX - b.midX) <= near { add(Double(c.midX), c.minY, c.maxY) }
        for o in boxes {
            let lo = min(o.minY, b.minY), hi = max(o.maxY, b.maxY)
            for e in [o.minX, o.maxX] where abs(e - b.minX) <= near || abs(e - b.maxX) <= near { add(Double(e), lo, hi) }
            if abs(o.midX - b.midX) <= near { add(Double(o.midX), lo, hi) }
        }
        return out
    }

    private static func equalGaps(_ b: CGRect, _ boxes: [CGRect]) -> [Gap] {
        let row = Row(b, boxes, slack: near)
        func gap(_ a: CGRect, _ c: CGRect) -> Gap {
            let y = (max(a.minY, c.minY) + min(a.maxY, c.maxY)) / 2
            return Gap(CGPoint(x: a.maxX, y: y), CGPoint(x: c.minX, y: y))
        }
        var out: [Gap] = []
        func add(_ a: Gap, _ c: Gap) {
            guard a.length > near, abs(a.length - c.length) <= 2 * near else { return }
            for g in [a, c] where !out.contains(g) { out.append(g) }
        }
        if let l = row.left, let r = row.right { add(gap(l, b), gap(b, r)) }
        if let l = row.left, let l2 = row.left2 { add(gap(l2, l), gap(l, b)) }
        if let r = row.right, let r2 = row.right2 { add(gap(b, r), gap(r, r2)) }
        return out
    }

    // MARK: Distances (⌘ over a layer, ⌥-drag)

    /// How far `a` is from `b`: between the facing sides, or from side to side where they overlap
    /// (`insides` false leaves those out).
    public static func distances(from a: CGRect, to b: CGRect, insides: Bool = true) -> [Gap] {
        let a = a.standardized, b = b.standardized
        let across = between(a, b, insides), down = between(flip(a), flip(b), insides).map { Gap(flip($0.from), flip($0.to)) }
        return (across + down).filter { $0.length > 0 }
    }

    private static func between(_ a: CGRect, _ b: CGRect, _ insides: Bool) -> [Gap] {
        let lo = max(a.minY, b.minY), hi = min(a.maxY, b.maxY), y = hi > lo ? (lo + hi) / 2 : a.midY
        func gap(_ from: CGFloat, _ to: CGFloat) -> Gap { Gap(CGPoint(x: from, y: y), CGPoint(x: to, y: y)) }
        if a.maxX <= b.minX { return [gap(a.maxX, b.minX)] }
        if b.maxX <= a.minX { return [gap(a.minX, b.maxX)] }
        return insides && hi > lo ? [gap(a.minX, b.minX), gap(a.maxX, b.maxX)] : []
    }

    private static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) }
    private static func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.y, y: p.x) }
}

extension PhotonDocument {
    /// The boxes Smart Guides and Snap To ▸ Layers go by: visible placed layers and artboards that
    /// touch the canvas, without the ones in `moving` (or inside a group or artboard in it).
    /// `bounds` measures a layer (the app: by its pixels, VisibleBounds.swift).
    public func smartGuideBoxes(moving: Set<UUID> = [], bounds: ((DocLayer) -> CGRect?)? = nil) -> [CGRect] {
        var out: [CGRect] = []
        func add(_ r: CGRect) { if r.width > 0, r.height > 0, r.intersects(canvasRect), !out.contains(r) { out.append(r) } }
        func visit(_ ls: [DocLayer]) {
            for l in ls where l.visible && !moving.contains(l.id) {
                if let r = l.artboardRect { add(r) }
                if l.isGroup { visit(l.children) } else if let b = bounds.map({ $0(l) }) ?? self.bounds(of: l) { add(b) }
            }
        }
        visit(layers)
        return out
    }
}
