import CoreGraphics
import Foundation

// View ▸ New Guide Layout… and New Guides From Shape: guides for columns, rows and margins over the
// canvas, an artboard or the selected layers, and guides round what a layer shows.

public struct GuideLayout: Codable, Equatable, Hashable, Sendable {
    /// Columns, or rows. What is nil is worked out from the rest.
    public struct Bands: Codable, Equatable, Hashable, Sendable {
        /// How many (nil: as many of `size` as fit).
        public var number: Int?
        /// Each one's width or height, px (nil: they share the room evenly).
        public var size: Double?
        /// The gap between two, px.
        public var gutter: Double?
        public init(number: Int? = nil, size: Double? = nil, gutter: Double? = nil) { self.number = number; self.size = size; self.gutter = gutter }

        /// Where the bands start and end inside `from ... to`.
        func edges(_ from: Double, _ to: Double, centred: Bool = false) -> [Double] {
            let room = to - from, gap = max(0, gutter ?? 0)
            guard room > 0 else { return [] }
            let n: Int, one: Double
            switch (number.map { max(0, $0) }, size.flatMap { $0 > 0 ? $0 : nil }) {
            case (nil, nil): return []
            case (let k?, nil): n = k; one = (room - gap * Double(k - 1)) / Double(max(k, 1))
            case (nil, let w?): n = Int(((room + gap) / (w + gap) + 1e-9).rounded(.down)); one = w
            case (let k?, let w?): n = k; one = w
            }
            guard n > 0, n <= GuideLayout.most, one > 0 else { return [] }
            let all = one * Double(n) + gap * Double(n - 1), start = centred ? from + (room - all) / 2 : from
            return (0..<n).flatMap { i -> [Double] in let a = start + Double(i) * (one + gap); return [a, a + one] }
        }
    }

    /// Distances from the edges, px; nil has no guide.
    public struct Margin: Codable, Equatable, Hashable, Sendable {
        public var top: Double?, left: Double?, bottom: Double?, right: Double?
        public init(top: Double? = nil, left: Double? = nil, bottom: Double? = nil, right: Double? = nil) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
    }

    static let most = 1000

    public var columns: Bands?
    public var rows: Bands?
    public var margin: Margin?
    public var centerColumns = false
    /// Clear Existing Guides.
    public var clears = false

    public init(columns: Bands? = nil, rows: Bands? = nil, margin: Margin? = nil, centerColumns: Bool = false, clears: Bool = false) {
        self.columns = columns; self.rows = rows; self.margin = margin; self.centerColumns = centerColumns; self.clears = clears
    }

    /// The Preset menu: Photoshop's column counts, 20 px apart.
    public static let presets: [(name: String, layout: GuideLayout)] =
        [("Default", 8), ("8 Column", 8), ("12 Column", 12), ("16 Column", 16), ("24 Column", 24)].map { ($0.0, GuideLayout(columns: Bands(number: $0.1, gutter: 20))) }

    public static func preset(_ name: String) -> GuideLayout? { presets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.layout }

    /// The guides over one area (canvas px).
    public func guides(in r: CGRect) -> [DocGuide] {
        var x = [Double](), y = [Double]()
        var left = Double(r.minX), right = Double(r.maxX), top = Double(r.minY), bottom = Double(r.maxY)
        if let m = margin {
            if let v = m.left { left += v; x.append(left) }
            if let v = m.right { right -= v; x.append(right) }
            if let v = m.top { top += v; y.append(top) }
            if let v = m.bottom { bottom -= v; y.append(bottom) }
        }
        x += columns?.edges(left, right, centred: centerColumns) ?? []
        y += rows?.edges(top, bottom) ?? []
        return Self.unique(x.map { DocGuide(vertical: true, position: $0) } + y.map { DocGuide(vertical: false, position: $0) }, beside: [])
    }

    /// Adds the layout's guides over each area to the document, as one change.
    public func apply(to doc: inout PhotonDocument, over areas: [CGRect]) {
        if clears { doc.guides.removeAll() }
        doc.guides += Self.unique(areas.flatMap(guides), beside: doc.guides)
    }

    /// New Guides From Shape: the four sides of what each layer shows.
    public static func round(_ boxes: [CGRect]) -> [DocGuide] {
        func guide(_ v: Bool, _ p: CGFloat) -> DocGuide { DocGuide(vertical: v, position: (Double(p) * 1000).rounded() / 1000) }      // 99.99999999 is 100
        return unique(boxes.flatMap { b in [guide(true, b.minX), guide(true, b.maxX), guide(false, b.minY), guide(false, b.maxY)] }, beside: [])
    }

    public static func add(_ guides: [DocGuide], to doc: inout PhotonDocument) { doc.guides += unique(guides, beside: doc.guides) }

    /// Without the ones that lie where another does.
    static func unique(_ guides: [DocGuide], beside: [DocGuide]) -> [DocGuide] {
        var seen = Set(beside.map(Self.place)), out: [DocGuide] = []
        for g in guides where g.position.isFinite && seen.insert(place(g)).inserted { out.append(g) }
        return out
    }
    private static func place(_ g: DocGuide) -> [Int] { [g.vertical ? 1 : 0, Int((min(max(g.position, -1e9), 1e9) * 100).rounded())] }
}
