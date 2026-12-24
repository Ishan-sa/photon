import CoreGraphics
import Foundation

// Lightroom Classic's Print module: where photos go on a page. PrintRenderer.swift draws the pages,
// PrintExport.swift makes files of them.

public struct PrintLayout: ModuleSettings {
    public typealias RGB = Slideshow.RGB

    /// Lightroom's Layout Style.
    public enum Style: String, Codable, CaseIterable, Sendable {
        /// A grid of cells, a photo in each.
        case grid
        /// One photo in many sizes.
        case picture
        /// Cells anywhere, each with its own photo.
        case custom
        public var label: String { self == .grid ? "Single Image / Contact Sheet" : self == .picture ? "Picture Package" : "Custom Package" }
    }

    /// Zoom to Fill: which part of a photo its cell shows. On the photo as it stands upright, so Rotate
    /// to Fit and other cell sizes keep it: x −1 is its left end, 1 its right; y −1 its top, 1 its bottom; 0 the middle.
    public struct Offset: Codable, Equatable, Sendable {
        /// A photo's path; nil: every photo without one of its own.
        public var photo: String?
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double, photo: String? = nil) { self.x = x; self.y = y; self.photo = photo }
        public init(from d: any Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            self.init(try c.decodeIfPresent(Double.self, forKey: .x) ?? 0, try c.decodeIfPresent(Double.self, forKey: .y) ?? 0, photo: try c.decodeIfPresent(String.self, forKey: .photo))
        }
        public var point: CGPoint { CGPoint(x: x, y: y) }
    }

    /// A cell of a package. Inches from the page's top left.
    public struct Cell: Codable, Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        /// From 1.
        public var page: Int
        /// Custom Package: this photo and no other (a path). Without one it takes the next photo.
        public var photo: String?
        /// Where photos sit in this cell; those not here go by the layout's `offsets`.
        public var offsets: [Offset] = []
        public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double, page: Int = 1, photo: String? = nil, offsets: [Offset] = []) {
            self.x = x; self.y = y; self.width = width; self.height = height; self.page = page; self.photo = photo; self.offsets = offsets
        }
        public init(from d: any Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            self.init(try c.decodeIfPresent(Double.self, forKey: .x) ?? 0, try c.decodeIfPresent(Double.self, forKey: .y) ?? 0, try c.decode(Double.self, forKey: .width),
                      try c.decode(Double.self, forKey: .height), page: try c.decodeIfPresent(Int.self, forKey: .page) ?? 1, photo: try c.decodeIfPresent(String.self, forKey: .photo),
                      offsets: try c.decodeIfPresent([Offset].self, forKey: .offsets) ?? [])
        }
        public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    public enum CutGuides: String, Codable, CaseIterable, Sendable {
        case off, lines, crops
        public var label: String { self == .off ? "Off" : self == .lines ? "Lines" : "Crop Marks" }
    }

    /// Lightroom's Identity Plate, as styled text.
    public struct IdentityPlate: Codable, Equatable, Sendable {
        public var on = false
        public var text = ""
        public var color = RGB.black
        /// Points.
        public var size = 24.0
        public var anchor = Slideshow.Anchor.bottom
        /// 0, 90, 180 or 270, clockwise.
        public var angle = 0
        public var opacity = 100.0
        /// Render behind image, render on every image.
        public var behind = false
        public var everyImage = false
        public init() {}
    }

    public enum Sharpening: String, Codable, CaseIterable, Sendable {
        case off, low, standard, high
        public var label: String { rawValue.capitalized }
    }
    public enum Media: String, Codable, CaseIterable, Sendable {
        case glossy, matte
        public var label: String { rawValue.capitalized }
    }

    public var style = Style.grid
    /// Inches, as the page is turned.
    public var paperWidth = 8.5, paperHeight = 11.0
    // Image Settings
    public var zoomToFill = false
    /// Zoom to Fill: where each photo sits in its cells.
    public var offsets: [Offset] = []
    public var rotateToFit = false
    /// Repeat One Photo per Page.
    public var repeatOne = false
    /// Stroke Border (Inner Stroke in a package). Widths in points.
    public var stroke = false
    public var strokeColor = RGB.black
    public var strokeWidth = 1.0
    /// Photo Border: paper left around the photo inside its cell, in a package.
    public var photoBorder = 0.0
    // Layout (grid). Inches.
    public var marginLeft = 0.5, marginRight = 0.5, marginTop = 0.5, marginBottom = 0.5
    public var rows = 1, columns = 1
    public var spacingVertical = 0.0, spacingHorizontal = 0.0
    /// Cell Size. Left out, cells are as big as the spacing lets them be; given, the spacing follows.
    public var cellWidth: Double?, cellHeight: Double?
    public var keepSquare = false
    // Cells (packages)
    public var cells: [Cell] = []
    public var cutGuides = CutGuides.off
    // Page
    public var pageColor = false
    public var background = RGB.white
    public var identityPlate = IdentityPlate()
    public var watermark: WatermarkStyle?
    public var pageNumbers = false
    public var pageInfo = false
    public var cropMarks = false
    public var caption = Slideshow.Caption.none
    public var customText = ""
    /// Points.
    public var captionSize = 10.0
    // Print Job
    public var draft = false
    /// Pixels per inch; off = each photo's own, held to 72…720.
    public var resolutionOn = true
    public var resolution = 240.0
    public var sharpening = Sharpening.low
    public var media = Media.glossy
    public var sixteenBit = false
    /// "printer" (Managed by Printer), "sRGB", "displayP3", "adobeRGB", or an ICC file's path.
    public var profile = "printer"
    public var intent = ProofIntent.relative
    /// Print Adjustment, −100…100.
    public var brightness = 0.0, contrast = 0.0

    public init() {}

    public static let what = "print", templateFolder = "Print Templates"
    public static let optionals: Set<String> = ["watermark", "cellWidth", "cellHeight"]
    public static let papers = 1.0...60.0, counts = 1...15, resolutions = 72.0...1440.0
    /// The smallest cell, inches.
    public static let smallest = 0.25

    public var paper: CGSize { CGSize(width: paperWidth, height: paperHeight) }

    public var problem: String? {
        if let p = Self.outside([
            ("paperWidth", paperWidth, Self.papers), ("paperHeight", paperHeight, Self.papers), ("strokeWidth", strokeWidth, 0...72), ("photoBorder", photoBorder, 0...72),
            ("marginLeft", marginLeft, 0...30), ("marginRight", marginRight, 0...30), ("marginTop", marginTop, 0...30), ("marginBottom", marginBottom, 0...30),
            ("rows", Double(rows), 1...15), ("columns", Double(columns), 1...15), ("spacingVertical", spacingVertical, 0...30), ("spacingHorizontal", spacingHorizontal, 0...30),
            ("cellWidth", cellWidth ?? 1, Self.smallest...60), ("cellHeight", cellHeight ?? 1, Self.smallest...60),
            ("identityPlate.size", identityPlate.size, 4...500), ("identityPlate.opacity", identityPlate.opacity, 0...100), ("captionSize", captionSize, 4...72),
            ("resolution", resolution, Self.resolutions), ("brightness", brightness, -100...100), ("contrast", contrast, -100...100),
        ]) { return p }
        guard [0, 90, 180, 270].contains(identityPlate.angle) else { return "identityPlate.angle is 0, 90, 180 or 270." }
        if style == .grid {
            let c = grid.cell.size                  // (a CGRect's own width is never negative)
            guard c.width >= Self.smallest - 1e-6, c.height >= Self.smallest - 1e-6 else { return "There's no room for the photos: use fewer rows or columns, or smaller margins and spacing." }
        }
        for o in offsets + cells.flatMap(\.offsets) where !(-1...1).contains(o.x) || !(-1...1).contains(o.y) { return "An offset's x and y are -1…1." }
        guard cells.count <= 200 else { return "A package has 200 cells at most." }
        for c in cells {
            guard c.width >= Self.smallest, c.height >= Self.smallest, [c.x, c.y, c.width, c.height].allSatisfy(\.isFinite) else { return "A cell is \(Self.smallest.formatted()) in or more each way." }
            guard (1...50).contains(c.page) else { return "A cell's page is 1…50." }
            guard c.x >= -1e-6, c.y >= -1e-6, c.rect.maxX <= paperWidth + 1e-6, c.rect.maxY <= paperHeight + 1e-6 else {
                return "A cell of \(c.width.formatted()) × \(c.height.formatted()) in goes over the page's edge."
            }
        }
        return nil
    }

    // MARK: The grid

    /// The first cell and the steps to the next ones, inches.
    var grid: (cell: CGRect, stepX: Double, stepY: Double) {
        func line(_ total: Double, _ n: Int, _ gap: Double, _ size: Double?) -> (size: Double, step: Double, start: Double) {
            guard let s = size.map({ min($0, total / Double(n)) }) else {
                let s = (total - gap * Double(n - 1)) / Double(n)
                return (s, s + gap, 0)
            }
            return n == 1 ? (s, s, (total - s) / 2) : (s, s + (total - s * Double(n)) / Double(n - 1), 0)
        }
        let w = paperWidth - marginLeft - marginRight, h = paperHeight - marginTop - marginBottom
        var x = line(w, columns, spacingHorizontal, cellWidth), y = line(h, rows, spacingVertical, cellHeight)
        if keepSquare {
            let side = min(x.size, y.size)
            x = line(w, columns, spacingHorizontal, side); y = line(h, rows, spacingVertical, side)
        }
        return (CGRect(x: marginLeft + x.start, y: marginTop + y.start, width: x.size, height: y.size), x.step, y.step)
    }
    public var cellSize: CGSize { grid.cell.size }
    /// Between cells, inches, as they come out.
    public var gaps: CGSize { let g = grid; return CGSize(width: columns > 1 ? g.stepX - g.cell.width : 0, height: rows > 1 ? g.stepY - g.cell.height : 0) }

    // MARK: Guides

    /// A line of the grid that can be dragged on the page.
    public enum Guide: Hashable, Sendable {
        case left, right, top, bottom
        /// The space after a column or row, held by the side that's next to it, or by its `far` one.
        case columnSpace(Int, far: Bool), rowSpace(Int, far: Bool)
        /// A column's left side or its `far` one; a row's top or its `far` one.
        case cellWidth(Int, far: Bool), cellHeight(Int, far: Bool)

        /// It's dragged left and right.
        public var isVertical: Bool {
            switch self { case .left, .right, .columnSpace, .cellWidth: true; default: false }
        }
        /// The slider that it moves.
        public var label: String {
            switch self {
            case .left: "Left Margin"; case .right: "Right Margin"; case .top: "Top Margin"; case .bottom: "Bottom Margin"
            case .columnSpace: "Horizontal Cell Spacing"; case .rowSpace: "Vertical Cell Spacing"
            case .cellWidth: "Cell Width"; case .cellHeight: "Cell Height"
            }
        }
    }

    /// One way of the grid: across, or down.
    private struct Axis {
        var n: Int, paper: Double, before: Double, after: Double, start: Double, size: Double, step: Double, given: Bool, spacing: Double
        var room: Double { paper - before - after }
        /// How far a cell's side goes when the cell gets an inch bigger: the outer cells stay on the margins, one cell in the middle.
        func pull(_ i: Int, far: Bool) -> Double { n == 1 ? (far ? 0.5 : -0.5) : far ? 1 - Double(i) / Double(n - 1) : -Double(i) / Double(n - 1) }
        func side(_ i: Int, far: Bool) -> Double { start + Double(i) * step + (far ? size : 0) }
    }
    private func axis(across: Bool) -> Axis {
        let g = grid
        return across ? Axis(n: columns, paper: paperWidth, before: marginLeft, after: marginRight, start: g.cell.minX, size: g.cell.width, step: g.stepX, given: cellWidth != nil, spacing: spacingHorizontal)
            : Axis(n: rows, paper: paperHeight, before: marginTop, after: marginBottom, start: g.cell.minY, size: g.cell.height, step: g.stepY, given: cellHeight != nil, spacing: spacingVertical)
    }

    /// Where a guide is, inches from the page's left or top.
    public func position(of g: Guide) -> Double {
        let a = axis(across: g.isVertical)
        switch g {
        case .left, .top: return a.before
        case .right, .bottom: return a.paper - a.after
        case .columnSpace(let i, let far), .rowSpace(let i, let far): return a.side(far ? i + 1 : i, far: !far)
        case .cellWidth(let i, let far), .cellHeight(let i, let far): return a.side(i, far: far)
        }
    }

    /// Its slider's value, inches.
    public func value(of g: Guide) -> Double {
        switch g {
        case .left: marginLeft; case .right: marginRight; case .top: marginTop; case .bottom: marginBottom
        case .columnSpace: gaps.width; case .rowSpace: gaps.height
        case .cellWidth: cellSize.width; case .cellHeight: cellSize.height
        }
    }

    /// The guide at `p` (inches from the page's top left), no further than `near`. On a cell's side and
    /// outside it that's the margin or the spacing (`margins`), just inside it the cell's size (`cells`).
    public func guide(at p: CGPoint, near: Double, margins: Bool = true, cells: Bool = true) -> Guide? {
        guard style == .grid else { return nil }
        var best: (Guide, Double)?
        // (`over`: of two as near, this one. Between cells that touch, that's the cell the pointer is in.)
        func look(_ g: Guide, _ away: Double, _ reach: ClosedRange<Double>, over: Bool = false) {
            if reach.contains(away), best == nil || abs(away) < best!.1 + (over ? 1e-9 : -1e-9) { best = (g, abs(away)) }
        }
        for across in [true, false] {
            let a = axis(across: across), v = across ? p.x : p.y, along = across ? p.y : p.x
            let other = axis(across: !across), inside = (other.before - near...max(other.before, other.paper - other.after) + near).contains(along)
            for far in [false, true] {
                // (away: how far outside the cells the pointer is)
                let away = far ? v - (a.paper - a.after) : a.before - v
                let shared = cells && inside && a.n == 1 && abs(a.side(0, far: far) - (far ? a.paper - a.after : a.before)) < 1e-6
                if margins { look(across ? far ? .right : .left : far ? .bottom : .top, away, (shared ? -near * 0.35 : -near)...near) }
            }
            guard inside else { continue }
            for i in 0..<a.n {
                for far in [false, true] where abs(a.pull(i, far: far)) > 1e-6 {
                    let away = far ? v - a.side(i, far: true) : a.side(i, far: false) - v, spaced = margins && a.n > 1
                    if spaced { look(across ? .columnSpace(far ? i : i - 1, far: !far) : .rowSpace(far ? i : i - 1, far: !far), away, (cells ? -near * 0.35 : -near)...near) }
                    guard cells else { continue }
                    let shared = margins && (a.n > 1 || abs(a.side(0, far: far) - (far ? a.paper - a.after : a.before)) < 1e-6)
                    if !shared || away < -near * 0.35 { look(across ? .cellWidth(i, far: far) : .cellHeight(i, far: far), away, -near...(shared ? 0 : near), over: true) }
                }
            }
        }
        return best?.0
    }

    /// The layout with a guide dragged by `d` inches (right or down), within its slider's limits and as far
    /// as there's room for the photos. `step`: the slider's own steps, inches.
    public func dragging(_ g: Guide, by d: Double, step: Double = 0) -> PrintLayout {
        var l = self
        let a = axis(across: g.isVertical), n = Double(a.n), was = value(of: g)
        func held(_ v: Double, _ low: Double, _ high: Double) -> Double { min(max(step > 0 ? (v / step).rounded() * step : v, low), max(low, high)) }
        func margin(_ other: Double) -> (Double, Double) { (0, max(was, min(a.paper / 2, a.paper - other - Self.smallest * n - (a.given ? 0 : a.spacing * (n - 1))))) }
        switch g {
        case .left, .top:
            let (low, high) = margin(a.after), v = held(was + d, low, high)
            if g == .left { l.marginLeft = v } else { l.marginTop = v }
        case .right, .bottom:
            let (low, high) = margin(a.before), v = held(was - d, low, high)
            if g == .right { l.marginRight = v } else { l.marginBottom = v }
        case .columnSpace(let i, let far), .rowSpace(let i, let far):
            // the side held stays under the pointer: what the cells lose is shared out between them
            var more = -d / a.pull(far ? i + 1 : i, far: !far) * n / (n - 1)
            if was < 1e-6 { more = abs(more) }                      // cells that touch can only be pulled apart
            let v = held(was + more, 0, max(was, min(a.paper / 4, (a.room - Self.smallest * n) / (n - 1))))
            if g.isVertical { l.spacingHorizontal = v; l.cellWidth = nil } else { l.spacingVertical = v; l.cellHeight = nil }
            l.keepSquare = false
        case .cellWidth(let i, let far), .cellHeight(let i, let far):
            let v = held(was + d / a.pull(i, far: far), Self.smallest, a.room / n)
            if g.isVertical || keepSquare { l.cellWidth = v }
            if !g.isVertical || keepSquare { l.cellHeight = v }
        }
        return l.problem == nil ? l : self
    }

    // MARK: Pages

    public enum Source: Equatable, Sendable { case photo(Int), pinned(String) }
    public struct Place: Equatable, Sendable {
        /// Points from the page's top left.
        public var rect: CGRect
        /// Which of `cells` (or of the grid) it is.
        public var cell: Int
        /// Nil: an empty cell.
        public var source: Source?
    }

    /// Pages a package itself has.
    public var packagePages: Int { cells.map(\.page).max() ?? 1 }

    /// How many pages `count` photos take. (An empty page still shows.)
    public func pages(for count: Int) -> Int {
        switch style {
        case .grid: return max(1, repeatOne ? count : (count + rows * columns - 1) / (rows * columns))
        case .picture: return max(1, count) * packagePages
        case .custom:
            let open = cells.count { $0.photo == nil }
            return packagePages * (open == 0 ? 1 : max(1, (count + open - 1) / open))
        }
    }

    /// What's on page `page` (from 0).
    public func places(page: Int, count: Int) -> [Place] {
        func points(_ r: CGRect) -> CGRect { CGRect(x: r.minX * 72, y: r.minY * 72, width: r.width * 72, height: r.height * 72) }
        switch style {
        case .grid:
            let g = grid, n = rows * columns
            return (0..<n).map { i in
                let at = repeatOne ? page : page * n + i
                return Place(rect: points(g.cell.offsetBy(dx: Double(i % columns) * g.stepX, dy: Double(i / columns) * g.stepY)), cell: i, source: at < count ? .photo(at) : nil)
            }
        case .picture:
            let at = page / packagePages, on = page % packagePages + 1
            return cells.enumerated().filter { $0.element.page == on }.map { Place(rect: points($0.element.rect), cell: $0.offset, source: at < count ? .photo(at) : nil) }
        case .custom:
            let round = page / packagePages, on = page % packagePages + 1, open = cells.count { $0.photo == nil }
            var next = round * open, out: [Place] = []
            for (i, c) in cells.enumerated().sorted(by: { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }) {
                var s: Source?
                if let p = c.photo { s = .pinned(p) } else { s = next < count ? .photo(next) : nil; next += 1 }
                if c.page == on { out.append(Place(rect: points(c.rect), cell: i, source: s)) }
            }
            return out
        }
    }

    /// Cells of a Picture Package that lie over one another (Lightroom's warning mark).
    public var overlaps: Bool {
        for (i, a) in cells.enumerated() {
            for b in cells[(i + 1)...] where a.page == b.page {
                let r = a.rect.intersection(b.rect)
                if r.width > 0.005, r.height > 0.005 { return true }
            }
        }
        return false
    }

    // MARK: Photos in their cells

    /// Which part of `photo` cell `cell` shows. A grid keeps it with the photo, a package with the cell too.
    public func offset(of photo: String, cell: Int) -> CGPoint {
        for all in [style != .grid && cells.indices.contains(cell) ? cells[cell].offsets : [], offsets] {
            if let o = all.last(where: { $0.photo == photo }) ?? all.last(where: { $0.photo == nil }) { return o.point }
        }
        return .zero
    }

    public mutating func setOffset(_ p: CGPoint, of photo: String, cell: Int) {
        func side(_ v: Double) -> Double { (min(max(v, -1), 1) * 10_000).rounded() / 10_000 }
        func put(_ all: inout [Offset]) {
            all.removeAll { $0.photo == photo }
            all.append(Offset(side(p.x), side(p.y), photo: photo))
            // the photos moved longest ago go, so that the settings don't grow for ever
            if all.count > Self.offsetsKept, let i = all.firstIndex(where: { $0.photo != nil }) { all.remove(at: i) }
        }
        if style == .grid { put(&offsets) } else if cells.indices.contains(cell) { put(&cells[cell].offsets) }
    }
    static let offsetsKept = 500

    /// What a template keeps: not where the photos of this job sit, but for those that cells have of their own.
    public var forTemplate: PrintLayout {
        var l = self
        l.offsets.removeAll { $0.photo != nil }
        for i in cells.indices { l.cells[i].offsets.removeAll { $0.photo != nil && (style != .custom || $0.photo != cells[i].photo) } }
        return l
    }

    // MARK: Packages

    /// Lightroom's "Add to Package" buttons, inches.
    public static let packageSizes: [(Double, Double)] = [(2, 2.5), (2.5, 3.5), (4, 6), (5, 7), (8, 10), (2, 3)]

    /// Kept clear at the page's edges by Add and Auto Layout: printers don't reach them.
    static let edge = 0.25

    /// Adds a cell where there's room for it, on a new page if there's none. False: it's bigger than the page.
    @discardableResult
    public mutating func add(_ w: Double, _ h: Double) -> Bool { add(w, h, .tiles) }

    /// How a place is chosen: where most of this size would fit side by side, or where least is left over.
    private enum Packing { case tiles, snug, upright }

    private mutating func add(_ w: Double, _ h: Double, _ how: Packing) -> Bool {
        for p in 1...max(1, packagePages) {
            if let r = Self.fit(w, h, free: free(page: p), how) { cells.append(Cell(r.minX, r.minY, r.width, r.height, page: p)); return true }
        }
        guard packagePages < 50, let r = Self.fit(w, h, free: [sheet(for: w, h)], how) else { return false }
        cells.append(Cell(r.minX, r.minY, r.width, r.height, page: cells.isEmpty ? 1 : packagePages + 1))
        return true
    }

    /// Auto Layout: all the cells again, largest first, on as few pages as they need.
    public mutating func autoLayout() {
        var best: [Cell]?, pages = Int.max
        for how in [Packing.tiles, .snug, .upright] {
            var s = self
            s.cells = []
            for c in cells.sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
                let n = s.cells.count
                if s.add(c.width, c.height, how) { s.cells[n].photo = c.photo; s.cells[n].offsets = c.offsets } else { s.cells.append(c) }
            }
            if s.packagePages < pages { best = s.cells; pages = s.packagePages }
        }
        cells = best ?? cells
    }

    /// Another paper: what no longer fits is laid out again (a package) or gets smaller margins, then fewer rows and columns (a grid).
    public mutating func setPaper(_ w: Double, _ h: Double) {
        let old = paper
        (paperWidth, paperHeight) = (min(max(w, Self.papers.lowerBound), Self.papers.upperBound), min(max(h, Self.papers.lowerBound), Self.papers.upperBound))
        switch style {
        case .grid:
            guard problem != nil else { return }
            let k = min(paperWidth / old.width, paperHeight / old.height, 1)
            marginLeft *= k; marginRight *= k; marginTop *= k; marginBottom *= k
            if problem != nil { spacingHorizontal = 0; spacingVertical = 0 }
            if problem != nil { marginLeft = 0; marginRight = 0; marginTop = 0; marginBottom = 0 }
            if problem != nil {
                // (a hair of slack: 1 ÷ 0.25 has to give 4)
                rows = min(rows, max(1, Int(paperHeight / Self.smallest + 1e-6))); columns = min(columns, max(1, Int(paperWidth / Self.smallest + 1e-6)))
                cellWidth = nil; cellHeight = nil
            }
        case .picture: autoLayout()
        case .custom:
            guard cells.contains(where: { $0.rect.maxX > paperWidth || $0.rect.maxY > paperHeight }) else { return }
            let k = min(paperWidth / old.width, paperHeight / old.height)
            for i in cells.indices { cells[i].x *= k; cells[i].y *= k; cells[i].width *= k; cells[i].height *= k }
        }
        // a cell too large for the new page at any angle
        let fit = CGRect(origin: .zero, size: paper)
        for i in cells.indices where !fit.insetBy(dx: -1e-6, dy: -1e-6).contains(cells[i].rect) {
            let k = min(1, paperWidth / cells[i].width, paperHeight / cells[i].height)
            cells[i].width *= k; cells[i].height *= k
            cells[i].x = min(max(cells[i].x, 0), paperWidth - cells[i].width); cells[i].y = min(max(cells[i].y, 0), paperHeight - cells[i].height)
        }
    }

    /// The page without its edges, or all of it for a cell that needs that.
    private func sheet(for w: Double, _ h: Double) -> CGRect {
        let whole = CGRect(origin: .zero, size: paper), in_ = whole.insetBy(dx: Self.edge, dy: Self.edge)
        return Self.fit(w, h, free: [in_], .snug) != nil ? in_ : whole
    }

    /// The largest empty rectangles of a page.
    private func free(page: Int) -> [CGRect] {
        var out = [CGRect(origin: .zero, size: paper).insetBy(dx: Self.edge, dy: Self.edge)]
        for c in cells where c.page == page {
            let r = c.rect
            var next: [CGRect] = []
            for f in out {
                guard f.intersection(r).width > 1e-6, f.intersection(r).height > 1e-6 else { next.append(f); continue }
                if r.minX > f.minX { next.append(CGRect(x: f.minX, y: f.minY, width: r.minX - f.minX, height: f.height)) }
                if r.maxX < f.maxX { next.append(CGRect(x: r.maxX, y: f.minY, width: f.maxX - r.maxX, height: f.height)) }
                if r.minY > f.minY { next.append(CGRect(x: f.minX, y: f.minY, width: f.width, height: r.minY - f.minY)) }
                if r.maxY < f.maxY { next.append(CGRect(x: f.minX, y: r.maxY, width: f.width, height: f.maxY - r.maxY)) }
            }
            out = next.enumerated().filter { i, a in !next.enumerated().contains { j, b in i != j && b.contains(a) && (a != b || j < i) } }.map(\.element)
        }
        return out
    }

    /// The place for w × h, turned if that's better; of equals the highest, then the leftmost.
    private static func fit(_ w: Double, _ h: Double, free: [CGRect], _ how: Packing) -> CGRect? {
        var best: (CGRect, [Double])?
        for f in free {
            for (a, b) in w == h ? [(w, h)] : [(w, h), (h, w)] where a <= f.width + 1e-6 && b <= f.height + 1e-6 {
                let spare = [f.width - a, f.height - b]
                let first = how == .tiles ? -((f.width + 1e-6) / a).rounded(.down) * ((f.height + 1e-6) / b).rounded(.down) : how == .upright ? (a > b ? 1 : 0) : 0
                let score = [first, spare.min()!, spare.max()!, f.minY, f.minX].map { ($0 * 1000).rounded() }
                if best == nil || score.lexicographicallyPrecedes(best!.1) { best = (CGRect(x: f.minX, y: f.minY, width: a, height: b), score) }
            }
        }
        return best?.0
    }

    // MARK: Templates

    /// After Lightroom's, on US Letter.
    public static let builtIns: [ModuleTemplate<PrintLayout>] = {
        func t(_ n: String, _ f: (inout PrintLayout) -> Void) -> ModuleTemplate<PrintLayout> { var s = PrintLayout(); f(&s); return .init(name: n, settings: s, isBuiltIn: true) }
        func margins(_ s: inout PrintLayout, _ v: Double) { s.marginLeft = v; s.marginRight = v; s.marginTop = v; s.marginBottom = v }
        func package(_ s: inout PrintLayout, _ sizes: [(Int, Double, Double)]) {
            s.style = .picture; s.zoomToFill = true; s.rotateToFit = true
            for (n, w, h) in sizes { for _ in 0..<n { s.add(w, h) } }
            s.autoLayout()
        }
        func sheet(_ s: inout PrintLayout, _ c: Int, _ r: Int) { s.columns = c; s.rows = r; s.spacingHorizontal = 0.15; s.spacingVertical = 0.15; s.caption = .filename; s.captionSize = 8 }
        func custom(_ s: inout PrintLayout, _ cells: [Cell]) { s.style = .custom; s.zoomToFill = true; s.cells = cells }
        return [
            t("(1) 4x6, (6) 2x3") { package(&$0, [(1, 4, 6), (6, 2, 3)]) },
            t("(1) 7x5, (4) 2.5x3.5") { package(&$0, [(1, 7, 5), (4, 2.5, 3.5)]) },
            t("(2) 7x5") { package(&$0, [(2, 7, 5)]) },
            t("(2) 7x5 Centered") { $0.style = .picture; $0.zoomToFill = true; $0.rotateToFit = true; $0.cells = [Cell(0.75, 0.4, 7, 5), Cell(0.75, 5.6, 7, 5)] },
            t("2x2 Cells") { $0.rows = 2; $0.columns = 2; $0.spacingHorizontal = 0.25; $0.spacingVertical = 0.25; $0.zoomToFill = true },
            t("4x5 Contact Sheet") { sheet(&$0, 4, 5) },
            t("5x8 Contact Sheet") { sheet(&$0, 5, 8) },
            t("Custom (3) Landscape") { custom(&$0, [Cell(1.25, 0.5, 6, 3.2), Cell(1.25, 3.9, 6, 3.2), Cell(1.25, 7.3, 6, 3.2)]) },
            t("Custom Overlap x 3") {
                custom(&$0, [Cell(0.5, 0.5, 5.5, 4), Cell(2.5, 3.5, 5.5, 4), Cell(0.5, 6.5, 5.5, 4)])
                $0.photoBorder = 6; $0.stroke = true; $0.strokeWidth = 0.5
            },
            t("Custom Square") { custom(&$0, [Cell(1.25, 0.75, 6, 6), Cell(1.25, 7, 2.9, 2.9), Cell(4.35, 7, 2.9, 2.9)]) },
            t("Fine Art Mat") { $0.marginLeft = 1.5; $0.marginRight = 1.5; $0.marginTop = 1.5; $0.marginBottom = 3; $0.stroke = true; $0.strokeWidth = 0.5 },
            t("Maximize Size") { margins(&$0, 0.25); $0.rotateToFit = true },
            t("Triptych") { $0.columns = 3; $0.spacingHorizontal = 0.25; $0.marginTop = 2.5; $0.marginBottom = 2.5; $0.zoomToFill = true },
        ]
    }()
}
