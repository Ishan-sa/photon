import CoreGraphics
import Foundation

// Photoshop's artboards: a top-level group with its own rectangle on the canvas. Its layers show
// only inside that rectangle, over the artboard's background (white, black, transparent or a
// colour). The canvas grows so every artboard fits on it; what lies outside the artboards is
// still drawn, on the pasteboard. Layer ▸ New ▸ Artboard…, Artboard from Group / from Layers,
// the Artboard tool (V group) and File ▸ Export ▸ Artboards to Files… all go through
// `ArtboardOps`; the renderer clips each artboard (DocumentRenderer.compositeArtboard).

/// Photoshop's artboard background ("Artboard Background Color": White, Black, Transparent, Other).
public enum ArtboardBackgroundKind: String, Codable, CaseIterable, Sendable {
    case white, black, transparent, other

    public var label: String {
        switch self {
        case .white: "White"
        case .black: "Black"
        case .transparent: "Transparent"
        case .other: "Other…"
        }
    }

    /// The `artboardBackgroundType` number Photoshop writes in a PSD's 'artb' block.
    public var psdType: Int {
        switch self {
        case .white: 1
        case .black: 2
        case .transparent: 3
        case .other: 4
        }
    }

    public init(psdType: Int) {
        switch psdType {
        case 2: self = .black
        case 3: self = .transparent
        case 4: self = .other
        default: self = .white
        }
    }
}

/// What makes a group an artboard: its rectangle on the canvas and its background.
public struct Artboard: Codable, Equatable, Hashable, Sendable {
    /// Canvas px, top-left origin.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var background: ArtboardBackgroundKind = .white
    /// The colour when `background` is `.other`.
    public var color: RGB = .white
    /// The preset it was made from ("iPhone 16", "A4"…), for the options bar; nil = custom.
    public var presetName: String?

    public init(rect: CGRect, background: ArtboardBackgroundKind = .white, color: RGB = .white, presetName: String? = nil) {
        let r = rect.standardized
        x = Double(r.minX).within(1e7); y = Double(r.minY).within(1e7)
        width = max(1, Double(r.width).within(300_000)); height = max(1, Double(r.height).within(300_000))
        self.background = background; self.color = color; self.presetName = presetName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = ((try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0).within(1e7)
        y = ((try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0).within(1e7)
        width = max(1, ((try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 1).within(300_000))
        height = max(1, ((try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 1).within(300_000))
        background = (try? c.decodeIfPresent(ArtboardBackgroundKind.self, forKey: .background)) ?? .white
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? .white
        presetName = try? c.decodeIfPresent(String.self, forKey: .presetName)
    }

    public var rect: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set { let r = newValue.standardized; x = Double(r.minX); y = Double(r.minY); width = max(1, Double(r.width)); height = max(1, Double(r.height)) }
    }

    /// The fill behind the artboard's layers (nil = transparent).
    public var fillColor: RGB? {
        switch background {
        case .white: .white
        case .black: .black
        case .transparent: nil
        case .other: color
        }
    }
}

/// A size in the Artboard tool's Size menu and the New Artboard dialog.
public struct ArtboardPreset: Equatable, Hashable, Sendable, Identifiable {
    public enum Unit: Sendable { case pixels, inches, millimetres }
    public var id: String { name }
    public let group: String
    public let name: String
    public let width: Double
    public let height: Double
    public let unit: Unit

    public init(_ group: String, _ name: String, _ width: Double, _ height: Double, _ unit: Unit = .pixels) {
        self.group = group; self.name = name; self.width = width; self.height = height; self.unit = unit
    }

    /// Pixels at `ppi` (print sizes depend on it, screen sizes don't).
    public func pixels(ppi: Double) -> CGSize {
        switch unit {
        case .pixels: CGSize(width: width, height: height)
        case .inches: CGSize(width: (width * ppi).rounded(), height: (height * ppi).rounded())
        case .millimetres: CGSize(width: (width / 25.4 * ppi).rounded(), height: (height / 25.4 * ppi).rounded())
        }
    }

    /// "1206 × 2622 px", "8.5 × 11 in", "210 × 297 mm".
    public var sizeLabel: String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }
        switch unit {
        case .pixels: return "\(n(width)) × \(n(height)) px"
        case .inches: return "\(n(width)) × \(n(height)) in"
        case .millimetres: return "\(n(width)) × \(n(height)) mm"
        }
    }

    /// Photon's own list (Photoshop's Size menu groups phones, tablets, web and print the same way).
    public static let all: [ArtboardPreset] = [
        ArtboardPreset("iPhone", "iPhone 16 Pro Max", 1320, 2868),
        ArtboardPreset("iPhone", "iPhone 16 Pro", 1206, 2622),
        ArtboardPreset("iPhone", "iPhone 16", 1179, 2556),
        ArtboardPreset("iPhone", "iPhone SE", 750, 1334),
        ArtboardPreset("iPad", "iPad Pro 13\"", 2064, 2752),
        ArtboardPreset("iPad", "iPad Pro 11\"", 1668, 2420),
        ArtboardPreset("iPad", "iPad Air 11\"", 1640, 2360),
        ArtboardPreset("iPad", "iPad mini", 1488, 2266),
        ArtboardPreset("Web", "Web 1280", 1280, 800),
        ArtboardPreset("Web", "Web 1366", 1366, 768),
        ArtboardPreset("Web", "Web 1440", 1440, 900),
        ArtboardPreset("Web", "Web 1920", 1920, 1080),
        ArtboardPreset("Social", "Instagram Portrait", 1080, 1350),
        ArtboardPreset("Social", "Instagram Square", 1080, 1080),
        ArtboardPreset("Social", "Story / Reel", 1080, 1920),
        ArtboardPreset("Print", "Letter", 8.5, 11, .inches),
        ArtboardPreset("Print", "Legal", 8.5, 14, .inches),
        ArtboardPreset("Print", "Tabloid", 11, 17, .inches),
        ArtboardPreset("Print", "A3", 297, 420, .millimetres),
        ArtboardPreset("Print", "A4", 210, 297, .millimetres),
        ArtboardPreset("Print", "A5", 148, 210, .millimetres),
    ]

    public static var groups: [String] { all.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } } }

    public static func named(_ s: String) -> ArtboardPreset? {
        let k = s.lowercased().replacingOccurrences(of: "\"", with: "")
        return all.first { $0.name.lowercased().replacingOccurrences(of: "\"", with: "") == k }
    }
}

extension GroupContent {
    public var isArtboard: Bool { artboard != nil }
}

extension DocLayer {
    /// A group with an artboard rectangle.
    public var isArtboard: Bool { if case .group(let g) = content { return g.artboard != nil }; return false }
    public var artboard: Artboard? {
        get { if case .group(let g) = content { return g.artboard }; return nil }
        set { if case .group(var g) = content { g.artboard = newValue; content = .group(g) } }
    }
    /// The artboard's rectangle (canvas px), nil for anything else.
    public var artboardRect: CGRect? { artboard?.rect }
}

extension PhotonDocument {
    /// The artboards, bottom to top (they are always top-level groups).
    public var artboards: [DocLayer] { layers.filter(\.isArtboard) }
    public var hasArtboards: Bool { layers.contains(where: \.isArtboard) }

    /// The topmost visible artboard under `p` (canvas px).
    public func artboard(at p: CGPoint) -> DocLayer? {
        layers.reversed().first { $0.isArtboard && $0.visible && ($0.artboardRect?.contains(p) ?? false) }
    }

    /// The artboard holding `id` (the artboard itself, or a layer anywhere inside it).
    public func artboard(containing id: UUID) -> DocLayer? {
        for a in artboards {
            if a.id == id || DocumentRenderPass.contains(a, id) { return a }
        }
        return nil
    }

    /// The artboards among `ids` that can move (unlocked).
    public func movableArtboards(for ids: [UUID]) -> [UUID] {
        ids.filter { id in layer(id).map { $0.isArtboard && $0.locks.canMove } ?? false }
    }

    /// Moves artboard rectangles by (dx, dy) (their layers move separately, with `transformLayers`).
    public mutating func translateArtboards(_ ids: [UUID], dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        for id in ids { update(id) { l in if var a = l.artboard { a.x += dx; a.y += dy; l.artboard = a } } }
    }
}

/// Artboard operations shared by the app and photon-cli.
public enum ArtboardOps {
    /// Space Photoshop leaves between an artboard and the one its "+" adds, canvas px.
    public static let gap: Double = 100

    public enum Side: String, CaseIterable, Sendable { case top, right, bottom, left }

    /// "Artboard 1", "Artboard 2"…
    public static func nextName(in doc: PhotonDocument) -> String {
        let names = Set(doc.allLayers.map(\.name))
        var n = 1
        while names.contains("Artboard \(n)") { n += 1 }
        return "Artboard \(n)"
    }

    /// Where a new artboard of `size` goes: to the right of the rightmost artboard (top-aligned
    /// with it), or at the canvas origin when there are none.
    public static func nextRect(size: CGSize, in doc: PhotonDocument) -> CGRect {
        guard let right = doc.artboards.compactMap(\.artboardRect).max(by: { $0.maxX < $1.maxX }) else {
            return CGRect(origin: .zero, size: size)
        }
        return CGRect(x: right.maxX + gap, y: right.minY, width: size.width, height: size.height)
    }

    /// The rectangle beside `r` on `side` (the "+" handles), same size, `gap` away.
    public static func adjacent(_ r: CGRect, side: Side, gap: Double = ArtboardOps.gap) -> CGRect {
        switch side {
        case .right: r.offsetBy(dx: r.width + gap, dy: 0)
        case .left: r.offsetBy(dx: -(r.width + gap), dy: 0)
        case .bottom: r.offsetBy(dx: 0, dy: r.height + gap)
        case .top: r.offsetBy(dx: 0, dy: -(r.height + gap))
        }
    }

    /// Layer ▸ New ▸ Artboard…: an empty artboard at the top of the Layers panel. Returns its id.
    /// The canvas grows to fit it (`grow`).
    @discardableResult
    public static func add(_ rect: CGRect, name: String? = nil, background: ArtboardBackgroundKind = .white, color: RGB = .white,
                           preset: String? = nil, to doc: inout PhotonDocument, grow growCanvas: Bool = true) -> UUID {
        var g = GroupContent()
        g.artboard = Artboard(rect: rect.integral, background: background, color: color, presetName: preset)
        g.passThrough = true
        let l = DocLayer(.group(g), name: name ?? nextName(in: doc))
        doc.layers.append(l)
        if growCanvas { grow(&doc) }
        return l.id
    }

    /// Layer ▸ New ▸ Artboard from Layers…: the layers move into a new artboard (at the topmost
    /// one's top-level place), sized to their bounds unless `rect` says otherwise. The Background
    /// stays out, as in Photoshop. Returns the artboard's id.
    @discardableResult
    public static func fromLayers(_ ids: [UUID], name: String? = nil, rect: CGRect? = nil, background: ArtboardBackgroundKind = .white,
                                  color: RGB = .white, in doc: inout PhotonDocument, grow growCanvas: Bool = true) -> UUID? {
        // artboards themselves can't nest: their own layers go in instead
        var top: [UUID] = []
        for id in DocumentLayerOps.topmost(ids, in: doc) {
            guard let l = doc.layer(id), !l.isBackground else { continue }
            if l.isArtboard { top += l.children.reversed().map(\.id) } else { top.append(id) }
        }
        guard !top.isEmpty else { return nil }
        let r = rect ?? doc.bounds(of: top)?.integral ?? doc.canvasRect
        let members = top.reversed().compactMap { doc.layer($0) }
        // the artboard goes where the top-level ancestor of the topmost member sits
        let anchor = topLevelAncestor(of: top[0], in: doc)
        let anchorIndex = doc.layers.firstIndex { $0.id == anchor } ?? doc.layers.count
        let below = Set(doc.layers[..<anchorIndex].map(\.id))
        for m in members { doc.remove(m.id) }
        var g = GroupContent(children: members)
        g.artboard = Artboard(rect: r, background: background, color: color)
        let ab = DocLayer(.group(g), name: name ?? nextName(in: doc))
        var at = doc.layers.filter { below.contains($0.id) }.count
        if !top.contains(anchor), doc.layers.contains(where: { $0.id == anchor }) { at += 1 }
        doc.layers.insert(ab, at: min(at, doc.layers.count))
        DocumentLayerOps.normalizeClipping(in: &doc)
        if growCanvas { grow(&doc) }
        return ab.id
    }

    /// Layer ▸ New ▸ Artboard from Group…: the group becomes an artboard (moved to the top level
    /// if it was nested), sized to its contents unless `rect` says otherwise.
    @discardableResult
    public static func fromGroup(_ id: UUID, name: String? = nil, rect: CGRect? = nil, background: ArtboardBackgroundKind = .white,
                                 color: RGB = .white, in doc: inout PhotonDocument, grow growCanvas: Bool = true) -> UUID? {
        guard let l = doc.layer(id), case .group(var g) = l.content, g.artboard == nil else { return nil }
        let r = rect ?? doc.bounds(of: l)?.integral ?? doc.canvasRect
        g.artboard = Artboard(rect: r, background: background, color: color)
        var ab = l
        ab.content = .group(g)
        if let n = name { ab.name = n }
        if doc.location(of: id)?.parent != nil {
            let anchor = topLevelAncestor(of: id, in: doc)
            doc.remove(id)
            ab.clipped = false
            let i = doc.layers.firstIndex { $0.id == anchor } ?? doc.layers.count - 1
            doc.layers.insert(ab, at: min(i + 1, doc.layers.count))
        } else {
            doc.update(id) { $0 = ab }
        }
        DocumentLayerOps.normalizeClipping(in: &doc)
        if growCanvas { grow(&doc) }
        return id
    }

    static func topLevelAncestor(of id: UUID, in doc: PhotonDocument) -> UUID {
        DocumentLayerOps.ancestors(of: id, in: doc).last ?? id
    }

    /// Sets an artboard's rectangle (its layers stay where they are, as when Photoshop resizes
    /// one), then grows the canvas to fit.
    public static func resize(_ id: UUID, to rect: CGRect, in doc: inout PhotonDocument, grow growCanvas: Bool = true) {
        doc.update(id) { l in if var a = l.artboard { a.rect = rect.standardized; l.artboard = a } }
        if growCanvas { grow(&doc) }
    }

    /// Moves an artboard and everything in it.
    public static func move(_ id: UUID, dx: Double, dy: Double, in doc: inout PhotonDocument, grow growCanvas: Bool = true) {
        guard dx != 0 || dy != 0 else { return }
        let placed = doc.movableLayers(for: [id])
        doc.transformLayers(placed, by: CGAffineTransform(translationX: dx, y: dy))
        doc.translateArtboards([id], dx: dx, dy: dy)
        if growCanvas { grow(&doc) }
    }

    /// The "+" beside an artboard: a new empty artboard of the same size and background on
    /// `side`; with `duplicate` (⌥) a copy of the artboard with its layers. Returns its id.
    @discardableResult
    public static func addAdjacent(to id: UUID, side: Side, duplicate: Bool = false, in doc: inout PhotonDocument, grow growCanvas: Bool = true) -> UUID? {
        guard let src = doc.layer(id), let a = src.artboard else { return nil }
        let r = adjacent(a.rect, side: side)
        if !duplicate {
            return add(r, background: a.background, color: a.color, preset: a.presetName, to: &doc, grow: growCanvas)
        }
        var c = DocumentLayerOps.freshCopy(src)
        c.name = DocumentLayerOps.copyName(src.name, in: doc)
        c.artboard?.rect = r
        doc.layers.append(c)
        let dx = Double(r.minX - a.rect.minX), dy = Double(r.minY - a.rect.minY)
        doc.transformLayers(doc.movableLayers(for: [c.id]).filter { $0 != c.id }, by: CGAffineTransform(translationX: dx, y: dy))
        if growCanvas { grow(&doc) }
        return c.id
    }

    /// Makes the canvas big enough for every artboard (it never shrinks): layers, guides, masks
    /// and slices keep their place relative to the artboards. Returns the remap used (nil = none).
    @discardableResult
    public static func grow(_ doc: inout PhotonDocument) -> CanvasRemap? {
        guard let r = growRemap(doc) else { return nil }
        doc = r.apply(to: doc)
        return r
    }

    public static func growRemap(_ doc: PhotonDocument) -> CanvasRemap? {
        let rects = doc.artboards.compactMap(\.artboardRect)
        guard let all = rects.reduce(nil, { (u: CGRect?, r: CGRect) in u.map { $0.union(r) } ?? r }) else { return nil }
        let canvas = doc.canvasRect
        let grown = DocumentOps.largest(canvas.union(all).integral, keeping: canvas)
        guard grown != canvas else { return nil }
        return CanvasRemap(map: CGAffineTransform(translationX: -grown.minX, y: -grown.minY), oldSize: doc.size, newSize: grown.size)
    }

    // MARK: Export

    /// What an artboard export holds.
    public struct ExportScope: Equatable, Sendable {
        /// Layers outside the artboard (other artboards, loose layers) that overlap it show too
        /// (Photoshop's "Include Overlapping Areas"); off = the artboard's own content only.
        public var includeOverlapping = false
        /// The artboard's background colour is part of the image (off: transparent behind).
        public var includeBackground = true
        public init(includeOverlapping: Bool = false, includeBackground: Bool = true) {
            self.includeOverlapping = includeOverlapping; self.includeBackground = includeBackground
        }
    }

    /// The document as one artboard's own image: the canvas is the artboard's rectangle and
    /// (unless overlapping areas are included) only the artboard's layers are in it.
    public static func document(for id: UUID, in doc: PhotonDocument, options: ExportScope = ExportScope()) -> PhotonDocument? {
        guard let ab = doc.layer(id), let a = ab.artboard else { return nil }
        var d = doc
        if !options.includeOverlapping { d.layers = [ab] }
        if !options.includeBackground {
            d.update(id) { l in l.artboard?.background = .transparent }
        }
        d.update(id) { $0.visible = true }
        d = DocumentOps.crop(d, to: a.rect)
        d.slices = []; d.clearRemarks()
        d.comps = []; d.appliedComp = nil; d.lastState = nil; d.compLook = nil; d.animation = nil
        return d
    }

    /// A file name from an artboard's name (no slashes or colons).
    public static func fileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let s = name.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Artboard" : s
    }
}
