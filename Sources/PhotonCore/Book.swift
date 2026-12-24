import CoreGraphics
import Foundation

// Lightroom Classic's Book module: a photo book page by page, made into a PDF or JPEGs for whoever
// prints it. Lengths are points (72 an inch) unless they say otherwise; boxes count from a page's
// top left corner after it's trimmed.

public struct Book: ModuleSettings {
    public typealias RGB = Slideshow.RGB

    /// The sizes Lightroom has.
    public enum Size: String, Codable, CaseIterable, Sendable {
        case smallSquare, standardPortrait, standardLandscape, largeLandscape, largeSquare
        /// Inches.
        public var inches: CGSize {
            switch self {
            case .smallSquare: .init(width: 7, height: 7); case .standardPortrait: .init(width: 8, height: 10); case .standardLandscape: .init(width: 10, height: 8)
            case .largeLandscape: .init(width: 13, height: 11); case .largeSquare: .init(width: 12, height: 12)
            }
        }
        public var label: String {
            let n = switch self {
            case .smallSquare: "Small Square"; case .standardPortrait: "Standard Portrait"; case .standardLandscape: "Standard Landscape"
            case .largeLandscape: "Large Landscape"; case .largeSquare: "Large Square"
            }
            return "\(n), \(Int(inches.width)) × \(Int(inches.height)) in"
        }
    }

    /// How a page is divided.
    public enum Layout: String, Codable, CaseIterable, Sendable {
        case full, title, one, oneText, twoAcross, twoDown, oneLeftTwo, oneTopTwo, four, six, nine, text, blank
        public var label: String {
            switch self {
            case .full: "Full Page"; case .title: "Full Page, Title"; case .one: "One Photo"; case .oneText: "One Photo, Text"
            case .twoAcross: "Two Across"; case .twoDown: "Two Down"; case .oneLeftTwo: "One and Two Beside"; case .oneTopTwo: "One and Two Below"
            case .four: "Four"; case .six: "Six"; case .nine: "Nine"; case .text: "Text Only"; case .blank: "Blank"
            }
        }
        /// The photos it holds.
        public var count: Int {
            switch self {
            case .full, .title, .one, .oneText: 1; case .twoAcross, .twoDown: 2; case .oneLeftTwo, .oneTopTwo: 3
            case .four: 4; case .six: 6; case .nine: 9; case .text, .blank: 0
            }
        }
        public var hasText: Bool { [.title, .oneText, .text].contains(self) }
        /// Its photo runs off the page's edges.
        public var isFull: Bool { self == .full || self == .title }

        static let margin = 36.0, gap = 12.0

        /// Its photos' cells and its text's box.
        public func boxes(_ page: CGSize) -> (photos: [CGRect], text: CGRect?) {
            let m = Self.margin, g = Self.gap, all = CGRect(origin: .zero, size: page), r = all.insetBy(dx: m, dy: m)
            func grid(_ r: CGRect, _ across: Int, _ down: Int) -> [CGRect] {
                let w = (r.width - g * Double(across - 1)) / Double(across), h = (r.height - g * Double(down - 1)) / Double(down)
                return (0..<down).flatMap { y in (0..<across).map { CGRect(x: r.minX + Double($0) * (w + g), y: r.minY + Double(y) * (h + g), width: w, height: h) } }
            }
            let wide = page.width >= page.height
            switch self {
            case .blank: return ([], nil)
            case .text: return ([], r)
            case .full: return ([all], nil)
            case .title: return ([all], r)
            case .one: return ([r], nil)
            case .oneText:
                let h = (r.height * 0.2).rounded()
                return ([CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - h - g)], CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h))
            case .twoAcross: return (grid(r, 2, 1), nil)
            case .twoDown: return (grid(r, 1, 2), nil)
            case .oneLeftTwo:
                let w = ((r.width - g) * 0.64).rounded()
                return ([CGRect(x: r.minX, y: r.minY, width: w, height: r.height)] + grid(CGRect(x: r.minX + w + g, y: r.minY, width: r.width - w - g, height: r.height), 1, 2), nil)
            case .oneTopTwo:
                let h = ((r.height - g) * 0.6).rounded()
                return ([CGRect(x: r.minX, y: r.minY, width: r.width, height: h)] + grid(CGRect(x: r.minX, y: r.minY + h + g, width: r.width, height: r.height - h - g), 2, 1), nil)
            case .four: return (grid(r, 2, 2), nil)
            case .six: return (wide ? grid(r, 3, 2) : grid(r, 2, 3), nil)
            case .nine: return (grid(r, 3, 3), nil)
            }
        }
    }

    public struct Cell: Codable, Equatable, Sendable {
        /// Its photo's path; nil: empty.
        public var photo: String?
        /// 1 just fills the cell; less shows more of the photo until all of it does; more goes in closer.
        public var zoom: Double
        /// Which part shows when some is hidden: x −1 the left end, 1 the right; y −1 the top, 1 the bottom.
        public var x: Double, y: Double
        /// Words below the photo, in place of the book's Photo Text.
        public var caption: String?
        public static let zooms = 0.1...4.0
        public init(_ photo: String? = nil, zoom: Double = 1, x: Double = 0, y: Double = 0, caption: String? = nil) { self.photo = photo; self.zoom = zoom; self.x = x; self.y = y; self.caption = caption }
        public init(from d: any Decoder) throws {
            // a path alone will do
            if let p = try? d.singleValueContainer().decode(String.self) { self.init(p); return }
            let c = try d.container(keyedBy: CodingKeys.self)
            self.init(try c.decodeIfPresent(String.self, forKey: .photo), zoom: try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1, x: try c.decodeIfPresent(Double.self, forKey: .x) ?? 0,
                      y: try c.decodeIfPresent(Double.self, forKey: .y) ?? 0, caption: try c.decodeIfPresent(String.self, forKey: .caption))
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        public private(set) var layout: Layout
        /// As many as the layout holds.
        public var cells: [Cell]
        public var text: String
        public var textSize: Double
        public var anchor: Slideshow.Anchor
        /// This page's own, in place of the book's.
        public var background: RGB?
        public static let textSizes = 6.0...200.0

        public init(_ l: Layout, _ photos: [String] = [], text: String = "", textSize: Double? = nil, anchor: Slideshow.Anchor? = nil, background: RGB? = nil) {
            layout = l; self.text = text; self.background = background
            self.textSize = textSize ?? (l == .title ? 40 : 14); self.anchor = anchor ?? (l == .oneText ? .topLeft : .center)
            cells = photos.map { Cell($0) }
            fit()
        }
        public init(from d: any Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            self.init(try c.decode(Layout.self, forKey: .layout), text: try c.decodeIfPresent(String.self, forKey: .text) ?? "", textSize: try c.decodeIfPresent(Double.self, forKey: .textSize),
                      anchor: try c.decodeIfPresent(Slideshow.Anchor.self, forKey: .anchor), background: try c.decodeIfPresent(RGB.self, forKey: .background))
            cells = try c.decodeIfPresent([Cell].self, forKey: .cells) ?? []
            fit()
        }
        private mutating func fit() {
            while cells.count < layout.count { cells.append(Cell()) }
            // photos move up into the cells that are left
            while cells.count > layout.count { cells.remove(at: cells.lastIndex { $0.photo == nil } ?? cells.count - 1) }
        }
        /// Divides it another way; its photos stay, as many as fit.
        public mutating func setLayout(_ l: Layout) {
            guard l != layout else { return }
            if l == .title, layout != .title { textSize = 40; anchor = .center } else if layout == .title { textSize = 14; anchor = l == .oneText ? .topLeft : .center }
            layout = l
            fit()
        }
    }

    public enum Numbers: String, Codable, CaseIterable, Sendable {
        case off, corner, center
        public var label: String { self == .off ? "Off" : self == .corner ? "Outer Corner" : "Centre" }
    }

    // Book Settings
    public var size = Size.standardLandscape
    /// The first page is the front cover and the last the back.
    public var cover = true
    /// Inches past the trimmed page on every side, for the printer to cut off.
    public var bleed = 0.125
    // Text
    public var photoText = Slideshow.Caption.none
    public var photoTextSize = 9.0
    public var pageNumbers = Numbers.off
    // Background
    public var background = RGB.white
    // Output
    /// Pixels per inch.
    public var resolution = 300.0
    public var quality = 90.0
    public var sharpening = PrintLayout.Sharpening.standard
    public var media = PrintLayout.Media.glossy
    public var pages: [Page] = []

    public init() {}

    public static let what = "book", optionals: Set<String> = [], templateFolder = "Books"
    public static let builtIns: [ModuleTemplate<Book>] = []
    public static let bleeds = 0.0...0.5, resolutions = 72.0...600.0, mostPages = 500

    public var problem: String? {
        if let p = Self.outside([("bleed", bleed, Self.bleeds), ("photoTextSize", photoTextSize, 4...72), ("resolution", resolution, Self.resolutions), ("quality", quality, 1...100),
                                 ("pages", Double(pages.count), 0...Double(Self.mostPages))]) { return p }
        for (i, p) in pages.enumerated() {
            if let w = Self.outside([("textSize", p.textSize, Page.textSizes)]) { return "Page \(i + 1): \(w)" }
            for c in p.cells { if let w = Self.outside([("zoom", c.zoom, Cell.zooms), ("x", c.x, -1...1), ("y", c.y, -1...1)]) { return "Page \(i + 1): \(w)" } }
        }
        return nil
    }

    /// Points.
    public var pageSize: CGSize { CGSize(width: size.inches.width * 72, height: size.inches.height * 72) }

    // MARK: Pages

    public func isCover(_ i: Int) -> Bool { cover && pages.count >= 2 && (i == 0 || i == pages.count - 1) }
    /// What's printed on it: covers have none, and the first page inside is 1.
    public func number(_ i: Int) -> Int? { isCover(i) ? nil : cover && pages.count >= 2 ? i : i + 1 }
    public func name(_ i: Int) -> String { number(i).map { "Page \($0)" } ?? (i == 0 ? "Front Cover" : "Back Cover") }
    /// Pages that lie side by side when the book's open. Page 1 is on the right.
    public var spreads: [(left: Int?, right: Int?)] {
        guard !pages.isEmpty else { return [] }
        var inside = Array(pages.indices), out: [(Int?, Int?)] = []
        let covered = isCover(0)
        if covered { inside.removeFirst(); inside.removeLast(); out.append((nil, 0)) }
        if !inside.isEmpty { out.append((nil, inside.removeFirst())) }
        while !inside.isEmpty { let l = inside.removeFirst(); out.append((l, inside.isEmpty ? nil : inside.removeFirst())) }
        if covered { out.append((pages.count - 1, nil)) }
        return out
    }
    /// Every photo in it, each once, in order.
    public var photos: [String] { var seen = Set<String>(); return pages.flatMap(\.cells).compactMap(\.photo).filter { seen.insert($0).inserted } }

    /// Where new pages go: after `i`, never past the back cover.
    @discardableResult
    public mutating func insert(_ p: Page, after i: Int?) -> Int {
        let last = isCover(pages.count - 1) ? pages.count - 1 : pages.count, first = isCover(0) ? 1 : 0
        let at = min(max((i ?? last - 1) + 1, first), last)
        pages.insert(p, at: at)
        return at
    }

    /// Covers stay where they are.
    public func canMove(_ i: Int, by d: Int) -> Bool { pages.indices.contains(i) && pages.indices.contains(i + d) && !isCover(i) && !isCover(i + d) }
    public mutating func move(_ i: Int, by d: Int) { if canMove(i, by: d) { pages.insert(pages.remove(at: i), at: i + d) } }

    public struct Place: Hashable, Sendable {
        public var page: Int, cell: Int
        public init(_ page: Int, _ cell: Int) { self.page = page; self.cell = cell }
    }
    public subscript(_ p: Place) -> Cell? {
        get { pages.indices.contains(p.page) && pages[p.page].cells.indices.contains(p.cell) ? pages[p.page].cells[p.cell] : nil }
        set { if self[p] != nil, let v = newValue { pages[p.page].cells[p.cell] = v } }
    }
    /// The photos of two cells change places, each filling its new one.
    public mutating func swap(_ a: Place, _ b: Place) {
        guard a != b, let x = self[a], let y = self[b] else { return }
        self[a] = Cell(y.photo, caption: y.caption); self[b] = Cell(x.photo, caption: x.caption)
    }

    // MARK: Auto Layout

    public enum Auto: String, Codable, CaseIterable, Sendable {
        case onePerPage, fullPages, leftBlank, leftText, twoPerPage, mixed
        public var label: String {
            switch self {
            case .onePerPage: "One Photo per Page"; case .fullPages: "One Photo per Page, Full Page"; case .leftBlank: "Left Blank, Right One Photo"
            case .leftText: "Left Text, Right One Photo"; case .twoPerPage: "Two Photos per Page"; case .mixed: "Mixed"
            }
        }
    }

    /// Makes the pages for these photos. The covers get the first and the last; `title` goes on the front.
    /// `tall`: whether a photo is higher than wide.
    public mutating func autoLayout(_ list: [String], _ auto: Auto, title: String = "", tall: (String) -> Bool = { _ in false }) {
        var out: [Page] = []
        switch auto {
        case .onePerPage: out = list.map { Page(.one, [$0]) }
        case .fullPages: out = list.map { Page(.full, [$0]) }
        // page 1 is on the right
        case .leftBlank: out = Array(list.flatMap { [Page(.blank), Page(.one, [$0])] }.dropFirst())
        case .leftText: out = Array(list.flatMap { [Page(.text), Page(.one, [$0])] }.dropFirst())
        case .twoPerPage:
            out = stride(from: 0, to: list.count, by: 2).map { i in
                let two = Array(list[i..<min(i + 2, list.count)])
                return two.count == 1 ? Page(.one, two) : Page(two.allSatisfy(tall) || pageSize.width > pageSize.height ? .twoAcross : .twoDown, two)
            }
        case .mixed:
            let order: [Layout] = [.full, .twoAcross, .one, .oneLeftTwo, .full, .four, .one, .oneTopTwo]
            var i = 0, k = 0
            while i < list.count {
                var l = order[k % order.count], n = list.count - i
                if l.count > n { l = n == 1 ? .one : n == 2 ? .twoAcross : .oneLeftTwo }
                n = l.count
                out.append(Page(l, Array(list[i..<i + n])))
                i += n; k += 1
            }
        }
        if cover, let first = list.first, let last = list.last { out = [Page(.title, [first], text: title)] + out + [Page(.full, [last])] }
        pages = Array(out.prefix(Self.mostPages))
    }
}
