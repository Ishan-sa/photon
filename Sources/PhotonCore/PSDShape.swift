import CoreGraphics
import CryptoKit
import Foundation

// Shape layers in a PSD, both ways.
//
// Photoshop keeps a shape's outline as a vector mask ('vmsk', 'vsms' since CS6), its fill in 'SoCo'
// (since CS6 'vscg': the fill's kind, then its descriptor), its stroke in 'vstk' and, for a live
// rectangle, rounded rectangle or ellipse, its size and corners in 'vogk'.
//
// In: a shape with a solid or gradient fill (or none) and a solid stroke becomes a Photon shape that
// looks exactly as Photoshop drew it (its pixels are kept) until it's changed here. The others (a
// pattern, a gradient stroke, a stroke with its own blend mode) stay pixels.
//
// Out: a solid shape without a stroke goes as 'SoCo' and 'vmsk', which every reader knows, the others
// in the newer blocks. The layout is from files Photoshop wrote.

/// What a shape from a PSD keeps until it's changed.
public struct PSDShapeSource: Codable, Equatable, Hashable, Sendable {
    /// Photoshop's pixels, and where they were (canvas px).
    public var asset: String
    public var x: Double, y: Double, width: Int, height: Int
    /// The shape's placement and content (`ShapeContent.psdDigest`) when it came in.
    public var transform: LayerTransform
    public var digest: String
}

extension ShapeContent {
    /// The content without its place: two shapes that draw alike have the same one.
    var psdDigest: String {
        var t = self
        t.psd = nil; t.transform = LayerTransform(x: 0, y: 0)
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return ((try? e.encode(t)).map { SHA256.hash(data: $0) }).map { $0.prefix(12).map { String(format: "%02x", $0) }.joined() } ?? ""
    }

    /// Photoshop's pixels, as a paint layer's, while the shape is still as it came (moved at most).
    var psdPixels: PaintContent? {
        guard let s = psd else { return nil }
        var a = transform, b = s.transform
        let by = CGVector(dx: a.x - b.x, dy: a.y - b.y)
        a.x = 0; a.y = 0; b.x = 0; b.y = 0
        guard a == b, s.digest == PSDShapeDigests.digest(self) else { return nil }
        return PaintContent(width: s.width, height: s.height,
                            transform: LayerTransform(x: s.x + Double(s.width) / 2 + by.dx, y: s.y + Double(s.height) / 2 + by.dy), bitmapAssetID: s.asset)
    }

    /// The same shape with its kept pixels rewritten and its colours changed (a profile conversion).
    mutating func changingPSDPixels(_ f: (String) throws -> String, _ change: (inout ShapeContent) throws -> Void) rethrows {
        let kept = psdPixels != nil
        try change(&self)
        guard kept, var s = psd else { return }
        s.asset = try f(s.asset); s.digest = psdDigest
        psd = s
    }
}

extension LayerContent {
    /// Type and shapes from a PSD, still as they came.
    var psdPixels: PaintContent? {
        switch self {
        case .text(let t): t.psdPixels
        case .shape(let s): s.psdPixels
        default: nil
        }
    }
}

/// Digests by content: the renderer asks for each frame.
private enum PSDShapeDigests {
    private final class Box { let s: String; init(_ s: String) { self.s = s } }
    nonisolated(unsafe) private static let cache: NSCache<NSNumber, Box> = { let c = NSCache<NSNumber, Box>(); c.countLimit = 2048; return c }()
    static func digest(_ t: ShapeContent) -> String {
        var k = t
        k.transform = LayerTransform(x: 0, y: 0)
        var h = Hasher()
        h.combine(k)
        let key = NSNumber(value: h.finalize())
        if let b = cache.object(forKey: key) { return b.s }
        let s = t.psdDigest
        cache.setObject(Box(s), forKey: key)
        return s
    }
}

enum PSDShape {
    /// The newer blocks a shape is written in.
    static let fillKey = "vscg", pathKey = "vsms", strokeKey = "vstk", liveKey = "vogk"

    // MARK: Reading

    /// A shape record's fill and stroke; nil when it isn't one, or has something Photon's shapes don't.
    static func paint(_ rec: PSDLayerRecord) -> (fill: FillContent?, stroke: ShapeStroke?)? {
        var fill: FillContent?
        if let c = PSDAdjustments.solidColor(rec) {
            fill = FillContent(.solid(c))
        } else if let d = rec.block(fillKey), d.count > 8 {
            var cur = PSDCursor(d)
            guard let kind = try? cur.u32(), (try? cur.u32()) == 16, let desc = try? PSDDescriptor.read(&cur) else { return nil }
            switch kind {
            case 0x536F_436F:                                                   // 'SoCo'
                guard let c = desc.object("Clr ").flatMap(PSDAdjustments.color) else { return nil }
                fill = FillContent(.solid(c))
            case 0x4764_466C:                                                   // 'GdFl'
                var g = GradientFill()
                guard PSDEffects.gradient(desc.object("Grad"), into: &g), offset(desc) == 0, desc.bool("Algn") ?? true else { return nil }
                g.angle = desc.number("Angl") ?? 90; g.scale = desc.number("Scl ") ?? 100; g.reverse = desc.bool("Rvrs") ?? false
                if case .enumerated(_, let t)? = desc["Type"] {
                    guard let s = PSDEffects.gradientTypes.first(where: { $0.value == t })?.key else { return nil }
                    g.style = s
                }
                fill = FillContent(.gradient(g))
            default: return nil
            }
        } else { return nil }

        guard let d = rec.block(strokeKey) else { return (fill, nil) }
        guard let v = try? PSDDescriptor.read(block: d) else { return nil }
        if v.bool("fillEnabled") == false { fill = nil }
        guard v.bool("strokeEnabled") ?? false else { return (fill, nil) }
        guard (v.number("strokeStyleOpacity") ?? 100) >= 99.95, (v.number("strokeStyleLineDashOffset") ?? 0) == 0,
              PSDEffects.blend(v["strokeStyleBlendMode"]) == (.normal, true),
              let content = v.object("strokeStyleContent"), let c = content.object("Clr ").flatMap(PSDAdjustments.color) else { return nil }
        var s = ShapeStroke()
        s.color = c
        s.width = v.number("strokeStyleLineWidth") ?? 1
        if case .unitFloat("#Pnt", let pt)? = v["strokeStyleLineWidth"] { s.width = pt * (v.number("strokeStyleResolution") ?? 72) / 72 }
        guard s.width > 0 else { return (fill, nil) }
        func choice(_ k: String) -> String { if case .enumerated(_, let e)? = v[k] { return e }; return "" }
        s.alignment = switch choice("strokeStyleLineAlignment") { case "strokeStyleAlignInside": .inside; case "strokeStyleAlignOutside": .outside; default: .center }
        s.cap = switch choice("strokeStyleLineCapType") { case "strokeStyleRoundCap": .round; case "strokeStyleSquareCap": .square; default: nil }
        s.join = switch choice("strokeStyleLineJoinType") { case "strokeStyleRoundJoin": .round; case "strokeStyleBevelJoin": .bevel; default: nil }
        if case .list(let l)? = v["strokeStyleLineDashSet"] { s.dash = l.compactMap(\.number) }
        return (fill, s)
    }

    private static func offset(_ d: PSDDescriptor) -> Double {
        guard let o = d.object("Ofst") else { return 0 }
        return abs(o.number("Hrzn") ?? 0) + abs(o.number("Vrtc") ?? 0)
    }

    /// The live rectangle or ellipse whose outline `path` (canvas px) is, with its box: nil when it's
    /// turned, slanted, or was edited since.
    static func live(_ rec: PSDLayerRecord, path: VectorPath) -> (LiveShape, CGRect)? {
        guard let d = rec.block(liveKey), d.count > 8 else { return nil }
        var cur = PSDCursor(d)
        guard (try? cur.u32()) != nil, (try? cur.u32()) == 16, let desc = try? PSDDescriptor.read(&cur),
              case .list(let l)? = desc["keyDescriptorList"], l.count == 1, case .object(let o) = l[0], let b = o.object("keyOriginShapeBBox"),
              let top = b.number("Top "), let left = b.number("Left"), let bottom = b.number("Btom"), let right = b.number("Rght"),
              bottom - top >= 0.5, right - left >= 0.5 else { return nil }
        let w = right - left, h = bottom - top
        let live: LiveShape
        switch o.number("keyOriginType").map({ Int($0) }) {
        case 1: live = .rectangle(width: w, height: h, radii: [0, 0, 0, 0])
        case 2:
            guard let r = o.object("keyOriginRRectRadii") else { return nil }
            live = .rectangle(width: w, height: h, radii: ["topLeft", "topRight", "bottomRight", "bottomLeft"].map { r.number($0) ?? 0 })
        case 5: live = .ellipse(width: w, height: h)
        default: return nil
        }
        // only where every point of the outline is where the live shape has it
        let made = ShapeGeometry.path(for: live).applying(CGAffineTransform(translationX: left, y: top)).subpaths.flatMap(\.nodes)
        let own = path.subpaths.flatMap(\.nodes)
        guard made.count == own.count, made.allSatisfy({ m in own.contains { hypot($0.anchor.x - m.anchor.x, $0.anchor.y - m.anchor.y) < 1.5 } }) else { return nil }
        return (live, CGRect(x: left, y: top, width: w, height: h))
    }

    // MARK: Writing

    /// The fill, outline and stroke blocks of a shape with a stroke, a gradient or no fill; nil when
    /// Photoshop's shapes can't be that. `path`: the outline's records.
    static func blocks(fill: FillContent?, stroke: ShapeStroke?, path: Data, ppi: Double) -> [PSDFile.Block]? {
        var paint = PSDBytes()
        switch fill?.kind {
        case nil:
            paint.u32(0x536F_436F); paint.data.append(PSDDescriptor("null", [("Clr ", PSDEffects.color(.black))]).blockData)
        case .solid(let c)?:
            paint.u32(0x536F_436F); paint.data.append(PSDDescriptor("null", [("Clr ", PSDEffects.color(c))]).blockData)
        case .gradient(let g)?:
            paint.u32(0x4764_466C)
            paint.data.append(PSDDescriptor("null", [
                ("Grad", PSDEffects.gradient(g)), ("Angl", PSDEffects.ang(g.angle)), ("Type", .enumerated(type: "GrdT", value: PSDEffects.gradientTypes[g.style] ?? "Lnr ")),
                ("Rvrs", .bool(g.reverse)), ("Scl ", PSDEffects.pct(g.scale)), ("Algn", .bool(true)),
            ]).blockData)
        default: return nil
        }
        func choice(_ type: String, _ v: String) -> PSDValue { .enumerated(type: type, value: v) }
        let s = stroke ?? ShapeStroke()
        let align = switch s.alignment { case .inside: "strokeStyleAlignInside"; case .center: "strokeStyleAlignCenter"; case .outside: "strokeStyleAlignOutside" }
        let cap = switch s.cap ?? .butt { case .butt: "strokeStyleButtCap"; case .round: "strokeStyleRoundCap"; case .square: "strokeStyleSquareCap" }
        let join = switch s.join ?? .miter { case .miter: "strokeStyleMiterJoin"; case .round: "strokeStyleRoundJoin"; case .bevel: "strokeStyleBevelJoin" }
        let style = PSDDescriptor("strokeStyle", [
            ("strokeStyleVersion", .long(2)), ("strokeEnabled", .bool(stroke != nil)), ("fillEnabled", .bool(fill != nil)),
            ("strokeStyleLineWidth", PSDEffects.px(s.width)), ("strokeStyleLineDashOffset", .unitFloat(unit: "#Pnt", value: 0)),
            ("strokeStyleMiterLimit", .double(100)),
            ("strokeStyleLineCapType", choice("strokeStyleLineCapType", cap)), ("strokeStyleLineJoinType", choice("strokeStyleLineJoinType", join)),
            ("strokeStyleLineAlignment", choice("strokeStyleLineAlignment", align)),
            ("strokeStyleScaleLock", .bool(false)), ("strokeStyleStrokeAdjust", .bool(false)),
            ("strokeStyleLineDashSet", .list(s.dash.map { .unitFloat(unit: "#Nne", value: $0) })),
            ("strokeStyleBlendMode", choice("BlnM", "Nrml")), ("strokeStyleOpacity", PSDEffects.pct(100)),
            ("strokeStyleContent", .object(PSDDescriptor("solidColorLayer", [("Clr ", PSDEffects.color(s.color))]))),
            ("strokeStyleResolution", .double(ppi)),
        ])
        return [PSDFile.Block(key: fillKey, data: paint.data), PSDFile.Block(key: pathKey, data: path), PSDFile.Block(key: strokeKey, data: style.blockData)]
    }
}
