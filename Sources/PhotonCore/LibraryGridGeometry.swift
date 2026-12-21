import CoreGraphics

/// Where the Library Grid's and the filmstrip's cells go: cells of one size in rows (the Grid: as
/// many columns as fit, the rows centred, as SwiftUI's adaptive grid placed them) or in one row
/// (the filmstrip, centred in its height). Works out a cell's frame and the cells in an area
/// without going over the others, so a view of thousands of photos lays out only what it shows.
/// Coordinates are top-down (y grows downwards).
public struct LibraryGridGeometry: Equatable, Sendable {
    public var itemSize: CGSize
    public var spacing: CGFloat
    /// Space round the cells: top, left, bottom, right.
    public var inset: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat)
    /// One row (the filmstrip) rather than rows that wrap.
    public var horizontal: Bool
    public private(set) var count = 0
    public private(set) var columns = 1
    /// The first cell's top left corner.
    public private(set) var origin = CGPoint.zero
    /// The scrolling content's size (at least the viewport).
    public private(set) var contentSize = CGSize.zero

    public init(itemSize: CGSize, spacing: CGFloat, inset: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat), horizontal: Bool) {
        self.itemSize = itemSize; self.spacing = spacing; self.inset = inset; self.horizontal = horizontal
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.itemSize == b.itemSize && a.spacing == b.spacing && a.horizontal == b.horizontal && a.count == b.count
            && a.inset.top == b.inset.top && a.inset.left == b.inset.left && a.inset.bottom == b.inset.bottom && a.inset.right == b.inset.right
            && a.contentSize == b.contentSize
    }

    /// Lays out `count` cells in a viewport of `viewport`.
    public mutating func layout(count: Int, viewport v: CGSize) {
        self.count = max(0, count)
        let step = CGSize(width: itemSize.width + spacing, height: itemSize.height + spacing)
        if horizontal {
            columns = max(1, self.count)
            let w = inset.left + CGFloat(self.count) * step.width - (self.count > 0 ? spacing : 0) + inset.right
            contentSize = CGSize(width: max(w, v.width), height: v.height)
            origin = CGPoint(x: inset.left, y: max(0, (v.height - itemSize.height) / 2))
        } else {
            let avail = v.width - inset.left - inset.right
            columns = max(1, Int((avail + spacing) / step.width))
            let rowWidth = CGFloat(columns) * step.width - spacing
            let rows = (self.count + columns - 1) / columns
            let h = inset.top + CGFloat(rows) * step.height - (rows > 0 ? spacing : 0) + inset.bottom
            contentSize = CGSize(width: v.width, height: max(h, v.height))
            origin = CGPoint(x: inset.left + max(0, (avail - rowWidth) / 2), y: inset.top)
        }
    }

    /// Cell `i`'s frame.
    public func frame(_ i: Int) -> CGRect {
        let c = horizontal ? i : i % columns, r = horizontal ? 0 : i / columns
        return CGRect(x: origin.x + CGFloat(c) * (itemSize.width + spacing), y: origin.y + CGFloat(r) * (itemSize.height + spacing),
                      width: itemSize.width, height: itemSize.height)
    }

    /// The cells whose frames meet `rect` (and in the Grid, the rest of their rows).
    public func indices(in rect: CGRect) -> Range<Int> {
        guard count > 0, !rect.isNull else { return 0..<0 }
        let lo: Int, hi: Int
        if horizontal {
            let step = itemSize.width + spacing
            lo = Int(floor((rect.minX - origin.x) / step))
            hi = Int(floor((rect.maxX - origin.x) / step)) + 1
        } else {
            let step = itemSize.height + spacing
            lo = Int(floor((rect.minY - origin.y) / step)) * columns
            hi = (Int(floor((rect.maxY - origin.y) / step)) + 1) * columns
        }
        let a = max(0, lo), b = min(count, hi)
        return a < b ? a..<b : 0..<0
    }
}
