import CoreGraphics

/// Survey view's grid: the column count that shows `count` photos as large as possible.
public struct SurveyGrid: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    /// Size of one cell (photo plus its caption), in points.
    public var cell: CGSize

    public init(columns: Int, rows: Int, cell: CGSize) {
        self.columns = columns; self.rows = rows; self.cell = cell
    }

    /// Tries every column count and keeps the one whose photos come out biggest.
    /// `aspect` = typical photo width / height; `caption` = height each cell keeps under its photo.
    public static func fit(count: Int, in size: CGSize, aspect: CGFloat = 1.5, spacing: CGFloat = 8, caption: CGFloat = 0) -> SurveyGrid {
        guard count > 0, size.width > 0, size.height > 0 else { return SurveyGrid(columns: 0, rows: 0, cell: .zero) }
        let a = aspect > 0 ? aspect : 1.5
        var best = SurveyGrid(columns: 1, rows: count, cell: .zero)
        var bestWidth: CGFloat = -1
        for cols in 1...count {
            let rows = (count + cols - 1) / cols
            // a column count that leaves a whole row empty is never better than one fewer
            if cols > 1, (cols - 1) * rows >= count { continue }
            let w = (size.width - CGFloat(cols - 1) * spacing) / CGFloat(cols)
            let h = (size.height - CGFloat(rows - 1) * spacing) / CGFloat(rows)
            guard w > 0, h > caption else { continue }
            let photoWidth = min(w, (h - caption) * a)
            if photoWidth > bestWidth + 0.5 {
                bestWidth = photoWidth
                best = SurveyGrid(columns: cols, rows: rows, cell: CGSize(width: w, height: h))
            }
        }
        if bestWidth < 0 { best.cell = CGSize(width: max(0, size.width), height: max(0, size.height / CGFloat(count))) }
        return best
    }

    /// The indices on each row, top first (the last row may be short).
    public func rowRanges(count: Int) -> [Range<Int>] {
        guard columns > 0 else { return [] }
        return stride(from: 0, to: count, by: columns).map { $0..<min($0 + columns, count) }
    }
}

/// Compare view's candidate: which photos it steps through and where it goes next.
public enum CompareCycle {
    /// The photos the candidate can be: the other selected photos when two or more are
    /// selected, otherwise every photo, in filmstrip order, never the select itself.
    public static func pool<ID: Hashable>(items: [ID], selection: Set<ID>, select: ID?) -> [ID] {
        let picked = items.filter { selection.contains($0) && $0 != select }
        return picked.isEmpty ? items.filter { $0 != select } : picked
    }

    /// The candidate to show when none is set (or the set one is gone): the first photo of the
    /// pool after the select in filmstrip order, wrapping round.
    public static func defaultCandidate<ID: Hashable>(items: [ID], selection: Set<ID>, select: ID?) -> ID? {
        let p = pool(items: items, selection: selection, select: select)
        guard let s = select, let i = items.firstIndex(of: s) else { return p.first }
        let after = items[(i + 1)...] + items[..<i]
        return after.first(where: p.contains) ?? p.first
    }

    /// The next (`delta` > 0) or previous candidate in the pool, wrapping round.
    public static func step<ID: Hashable>(_ candidate: ID?, by delta: Int, items: [ID], selection: Set<ID>, select: ID?) -> ID? {
        let p = pool(items: items, selection: selection, select: select)
        guard !p.isEmpty else { return nil }
        guard let c = candidate, let i = p.firstIndex(of: c) else {
            // not in the pool (e.g. it just became the select): continue from its place in the filmstrip
            if let c = candidate, let at = items.firstIndex(of: c) {
                let ordered = delta > 0 ? Array(items[(at + 1)...] + items[..<at]) : Array((items[..<at]).reversed() + items[(at + 1)...].reversed())
                return ordered.first(where: p.contains) ?? p.first
            }
            return delta >= 0 ? p.first : p.last
        }
        let n = p.count
        return p[((i + delta) % n + n) % n]
    }
}
