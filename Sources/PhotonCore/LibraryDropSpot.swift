import CoreGraphics
import Foundation

/// Where a drag in the Grid or the filmstrip will drop (Lightroom's insertion bar while you drag to
/// set User Order): on the left or the right side of a cell. The pointer over a cell's left half is
/// before it, over its right half after it; past the last cell of a row is after that cell, and
/// below the last row is after the last photo.
public struct LibraryDropSpot: Equatable, Sendable {
    /// The cell (its index in the order shown) the bar is drawn beside.
    public var cell: Int
    /// The bar is on the cell's right side (the photos go after it), not its left.
    public var after: Bool

    public init(cell: Int, after: Bool) { self.cell = cell; self.after = after }

    /// The gap the photos go into: 0 before the first photo shown, `count` after the last.
    public var gap: Int { after ? cell + 1 : cell }

    /// The spot for the pointer at `p`. `cells` holds the frames of the cells laid out (index in the
    /// order shown → frame, in the same space as `p`; a lazy grid lays out only some), `count` is how
    /// many photos are shown. Cells whose tops are within half a cell of each other make one row.
    /// `wraps` is false for the filmstrip's single row (below it is still that row, not the end).
    public static func at(_ p: CGPoint, cells: [Int: CGRect], count: Int, wraps: Bool = true) -> LibraryDropSpot? {
        let laid = cells.filter { $0.key >= 0 && $0.key < count && !$0.value.isEmpty }
        guard !laid.isEmpty else { return nil }
        // rows, top to bottom, each left to right
        var rows: [[(index: Int, frame: CGRect)]] = []
        for c in laid.sorted(by: { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }) {
            if let last = rows.last?.first, abs(last.frame.minY - c.value.minY) < max(1, last.frame.height / 2) {
                rows[rows.count - 1].append((c.key, c.value))
            } else {
                rows.append([(c.key, c.value)])
            }
        }
        for i in rows.indices { rows[i].sort { $0.frame.minX < $1.frame.minX } }
        // below the grid's last row: after the last photo
        if wraps, let last = rows.last, p.y > last.map(\.frame.maxY).max()!, last.contains(where: { $0.index == count - 1 }) {
            return LibraryDropSpot(cell: count - 1, after: true)
        }
        // the row the pointer is in, or the nearest
        func dy(_ r: [(index: Int, frame: CGRect)]) -> CGFloat {
            let top = r.map(\.frame.minY).min()!, bottom = r.map(\.frame.maxY).max()!
            return p.y < top ? top - p.y : p.y > bottom ? p.y - bottom : 0
        }
        let row = rows.min { dy($0) < dy($1) }!
        // the cell the pointer is over, or the nearest in the row; its half decides the side
        func dx(_ f: CGRect) -> CGFloat { p.x < f.minX ? f.minX - p.x : p.x > f.maxX ? p.x - f.maxX : 0 }
        let c = row.min { dx($0.frame) < dx($1.frame) }!
        return LibraryDropSpot(cell: c.index, after: p.x >= c.frame.midX)
    }

    /// The insertion bar: `width` wide, as tall as the cell, centred in the gap at the cell's side
    /// (`spacing` is the gap between cells). nil when the cell isn't laid out.
    public func bar(cells: [Int: CGRect], spacing: CGFloat, width: CGFloat = 3) -> CGRect? {
        guard let f = cells[cell] else { return nil }
        let x = after ? f.maxX + spacing / 2 : f.minX - spacing / 2
        return CGRect(x: x - width / 2, y: f.minY, width: width, height: f.height)
    }

    /// The photo the dragged ones go just before (nil: the end): the first photo shown at or after
    /// `gap` that isn't one of those moving (a drop beside a dragged photo leaves the run in place).
    public static func target(gap: Int, shown: [URL], moving: [URL]) -> URL? {
        guard gap < shown.count else { return nil }
        return shown[max(0, gap)...].first { s in !moving.contains { LibrarySort.same($0, s) } }
    }

    /// User Order after dropping `moving` into `gap` of the photos shown (ids, in their order).
    public static func order(dropping moving: [URL], at gap: Int, in shown: [URL]) -> [URL] {
        LibrarySort.moving(moving, before: target(gap: gap, shown: shown, moving: moving), in: shown)
    }
}
