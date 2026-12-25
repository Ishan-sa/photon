import CoreGraphics
import CoreText
import CryptoKit
import Foundation

// Type layers in a PSD, both ways.
//
// Out: a type layer keeps its pixels, and point and paragraph type also goes as Photoshop's own type
// layer ('TySh': the text, its placement and the engine data with the characters' and paragraphs'
// settings), so it can be typed in there. What a PSD has no known place for (type on a path or in a
// shape, styles, OpenType features, a glyph picked by hand, a variable font's axes) goes in an image
// resource of Photon's own, which only Photon reads, and only for a layer whose pixels are still the
// ones it was written with.
//
// In: a Photoshop type layer becomes type that looks exactly as Photoshop drew it (its pixels are
// kept) until its characters or settings are changed here. Saved to a PSD again unchanged, it goes
// with the very block it came with, whatever that holds.
//
// The layout is from files Photoshop wrote and from the open readers of them; Adobe documents only
// the outside of the block. Type on a path from Photoshop ('Txt2') is read by the key names those
// readers use and hasn't been seen in a real file.

/// What a type layer from a PSD keeps until it's changed.
public struct PSDTypeSource: Codable, Equatable, Hashable, Sendable {
    /// Photoshop's pixels, and where they were (canvas px).
    public var asset: String
    public var x: Double, y: Double, width: Int, height: Int
    /// The type's placement and content (`TextContent.psdDigest`) when it came in.
    public var transform: LayerTransform
    public var digest: String
    /// The layer's 'TySh' block, as a file of the document.
    public var block: String?
}

extension TextContent {
    /// The content without its place: two texts that draw alike have the same one.
    var psdDigest: String {
        var t = self
        t.psd = nil; t.transform = LayerTransform(x: 0, y: 0)
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return ((try? e.encode(t)).map { SHA256.hash(data: $0) }).map { $0.prefix(12).map { String(format: "%02x", $0) }.joined() } ?? ""
    }

    /// Still as it came from a PSD (moved at most): how far it was moved.
    var psdOffset: CGVector? {
        guard let s = psd else { return nil }
        var a = transform, b = s.transform
        let by = CGVector(dx: a.x - b.x, dy: a.y - b.y)
        a.x = 0; a.y = 0; b.x = 0; b.y = 0
        return a == b && s.digest == PSDTypeDigests.digest(self) ? by : nil
    }

    /// Photoshop's pixels, as a paint layer's, while the type is still as it came.
    var psdPixels: PaintContent? {
        guard let s = psd, let by = psdOffset else { return nil }
        return PaintContent(width: s.width, height: s.height,
                            transform: LayerTransform(x: s.x + Double(s.width) / 2 + by.dx, y: s.y + Double(s.height) / 2 + by.dy), bitmapAssetID: s.asset)
    }

    /// The same text with its kept pixels rewritten and its colours changed (a profile conversion).
    mutating func changingPSDPixels(_ f: (String) throws -> String, _ change: (inout TextContent) throws -> Void) rethrows {
        let kept = psdOffset != nil
        try change(&self)
        guard kept, var s = psd else { return }
        s.asset = try f(s.asset); s.digest = psdDigest
        psd = s
    }
}

/// Digests by content: the renderer asks for each frame.
private enum PSDTypeDigests {
    private final class Box { let s: String; init(_ s: String) { self.s = s } }
    nonisolated(unsafe) private static let cache: NSCache<NSNumber, Box> = { let c = NSCache<NSNumber, Box>(); c.countLimit = 2048; return c }()
    static func digest(_ t: TextContent) -> String {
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

enum PSDType {
    static let key = "TySh", engineKey = "Txt2"

    // MARK: - The block

    /// A 'TySh' block's parts.
    struct Block {
        var matrix: CGAffineTransform
        var text: PSDDescriptor
        var warp: PSDDescriptor
        var engine: EngineValue
    }

    static func read(_ d: Data) throws -> Block {
        var c = PSDCursor(d)
        guard try c.u16() == 1 else { throw PSDError.unsupported("an unknown type version") }
        let m = try (0..<6).map { _ in try c.f64() }
        guard try c.u16() == 50, try c.u32() == 16 else { throw PSDError.unsupported("an unknown type version") }
        let text = try PSDDescriptor.read(&c)
        var warp = PSDDescriptor("warp")
        if (try? c.u16()) == 1, (try? c.u32()) == 16, let w = try? PSDDescriptor.read(&c) { warp = w }
        guard case .raw(let e)? = text["EngineData"], let engine = EngineValue.parse(e) else { throw PSDError.unsupported("type without its engine data") }
        return Block(matrix: CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]), text: text, warp: warp, engine: engine)
    }

    /// The block moved on the canvas; everything else in it as it was.
    static func moved(_ d: Data, by: CGVector) -> Data {
        guard d.count > 50, by != .zero else { return d }
        var c = PSDCursor(d, from: 34)
        guard let x = try? c.f64(), let y = try? c.f64() else { return d }
        var b = PSDBytes()
        b.bytes(d.prefix(34)); b.f64(x + Double(by.dx)); b.f64(y + Double(by.dy)); b.bytes(d.dropFirst(50))
        return b.data
    }

    // MARK: - Out

    /// The type as Photoshop's; nil when Photoshop's type can't be it (on a path, in a shape, skewed,
    /// under a warp of Free Transform's).
    static func block(_ t: TextContent, ppi: Double, space: DocColorSpace, index: Int = 0) -> Data? {
        let tr = t.transform
        guard t.path == nil, !tr.isDistorted, !tr.isWarped, t.warp?.style != .custom, !t.plainText.isEmpty else { return nil }
        let lay = TypeLayout.cached(t, ppi: ppi), k = ppi / 72
        let origin = t.isParagraph ? CGPoint.zero : lay.anchor
        let A = tr.affine(content: lay.size), at = origin.applying(A)
        var b = PSDBytes()
        b.u16(1)
        for v in [A.a, A.b, A.c, A.d, at.x, at.y] { b.f64(Double(v)) }
        b.u16(50)
        func box(_ name: String, _ r: CGRect) -> (String, PSDValue) {
            (name, .object(PSDDescriptor(name, [("Left", .unitFloat(unit: "#Pnt", value: Double(r.minX))), ("Top ", .unitFloat(unit: "#Pnt", value: Double(r.minY))),
                                               ("Rght", .unitFloat(unit: "#Pnt", value: Double(r.maxX))), ("Btom", .unitFloat(unit: "#Pnt", value: Double(r.maxY)))])))
        }
        let area = CGRect(origin: CGPoint(x: -origin.x, y: -origin.y), size: lay.size)
        let ink = lay.glyphPaths().reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }.offsetBy(dx: -origin.x, dy: -origin.y)
        let source = plain(t)
        let d = PSDDescriptor("TxLr", [
            ("Txt ", .text(source)),
            ("textGridding", .enumerated(type: "textGridding", value: "None")),
            ("Ornt", .enumerated(type: "Ornt", value: t.orientation == .vertical ? "Vrtc" : "Hrzn")),
            ("AntA", .enumerated(type: "Annt", value: antiAlias[t.antiAlias]?.key ?? "AnCr")),
            box("bounds", area), box("boundingBox", ink.isNull || ink.isInfinite ? area : ink),
            ("TextIndex", .long(index)),
            ("EngineData", .raw(engine(t, source: source, k: k, size: lay.size, space: space).data)),
        ])
        b.bytes(d.blockData)
        b.u16(1)
        let w = t.warp
        b.bytes(PSDDescriptor("warp", [
            ("warpStyle", .enumerated(type: "warpStyle", value: w.map { warpName($0.style) } ?? "warpNone")),
            ("warpValue", .double(w?.bend ?? 0)),
            ("warpPerspective", .double(w?.horizontalDistortion ?? 0)),
            ("warpPerspectiveOther", .double(w?.verticalDistortion ?? 0)),
            ("warpRotate", .enumerated(type: "Ornt", value: w?.vertical == true ? "Vrtc" : "Hrzn")),
        ]).blockData)
        b.zeros(16)
        b.align(4)
        return b.data
    }

    private static func plain(_ t: TextContent) -> String {
        String(t.plainText.map { $0 == "\n" || $0 == "\r\n" || $0 == "\u{2029}" ? "\r" : $0 })
    }

    private static let antiAlias: [TextAntiAlias: (key: String, value: Int)] = [
        .none: ("Anno", 0), .crisp: ("AnCr", 1), .strong: ("AnSt", 2), .smooth: ("AnSm", 3), .sharp: ("antiAliasSharp", 4),
    ]

    static func warpName(_ s: WarpStyle) -> String { "warp" + s.rawValue.prefix(1).uppercased() + s.rawValue.dropFirst() }

    private static let justification: [TextAlignment] = [.left, .right, .center, .justify, .justifyRight, .justifyCenter, .justifyAll]

    private static func engine(_ t: TextContent, source: String, k: Double, size: CGSize, space: DocColorSpace) -> EngineValue {
        var fonts: [String] = []
        func font(_ n: String) -> Int { fonts.firstIndex(of: n) ?? { fonts.append(n); return fonts.count - 1 }() }
        func colour(_ c: RGB) -> EngineValue {
            let n = DocumentPixels.documentNumbers(c, in: space)
            if space.isCMYK, let i = n.ink { return .dict([("Type", .int(2)), ("Values", .array([1, i.c, i.m, i.y, i.k].map { .real($0) }))]) }      // black stays black ink
            return .dict([("Type", .int(1)), ("Values", .array([1, n.r, n.g, n.b].map { .real($0) }))])
        }
        func style(_ r: TextRun) -> EngineValue {
            .dict([
                ("Font", .int(font(r.font))), ("FontSize", .real(r.size * k)), ("FauxBold", .bool(r.fauxBold)), ("FauxItalic", .bool(r.fauxItalic)),
                ("AutoLeading", .bool(r.leading == nil)), ("Leading", .real((r.leading ?? 0) * k)),
                ("HorizontalScale", .real(r.horizontalScale / 100)), ("VerticalScale", .real(r.verticalScale / 100)),
                ("Tracking", .int(Int(r.tracking.rounded()))), ("AutoKerning", .bool(r.kerning != .none)), ("Kerning", .int(0)),
                ("BaselineShift", .real(r.baselineShift * k)), ("FontCaps", .int(r.allCaps ? 2 : r.smallCaps ? 1 : 0)), ("FontBaseline", .int(0)),
                ("Underline", .bool(r.underline)), ("Strikethrough", .bool(r.strikethrough)),
                ("Ligatures", .bool(r.has(.standardLigatures))), ("DLigatures", .bool(r.has(.discretionaryLigatures))),
                ("BaselineDirection", .int(2)), ("Tsume", .real(0)), ("StyleRunAlignment", .int(2)), ("Language", .int(0)), ("NoBreak", .bool(false)),
                ("FillColor", colour(r.color)), ("StrokeColor", colour(.black)), ("FillFlag", .bool(true)), ("StrokeFlag", .bool(false)), ("FillFirst", .bool(true)),
                ("YUnderline", .int(1)), ("OutlineWidth", .real(1)), ("CharacterDirection", .int(0)), ("HindiNumbers", .bool(false)), ("Kashida", .int(1)), ("DiacriticPos", .int(2)),
            ])
        }
        func paragraph(_ p: ParagraphStyle) -> EngineValue {
            .dict([
                ("Justification", .int(justification.firstIndex(of: p.alignment) ?? 0)), ("FirstLineIndent", .real(p.indentFirst * k)),
                ("StartIndent", .real(p.indentLeft * k)), ("EndIndent", .real(p.indentRight * k)), ("SpaceBefore", .real(p.spaceBefore * k)), ("SpaceAfter", .real(p.spaceAfter * k)),
                ("AutoHyphenate", .bool(p.hyphenate)), ("HyphenatedWordSize", .int(6)), ("PreHyphen", .int(2)), ("PostHyphen", .int(2)), ("ConsecutiveHyphens", .int(8)), ("Zone", .real(36)),
                ("WordSpacing", .array([.real(0.8), .real(1), .real(1.33)])), ("LetterSpacing", .array([.real(0), .real(0), .real(0)])), ("GlyphSpacing", .array([.real(1), .real(1), .real(1)])),
                ("AutoLeading", .real(1.2)), ("LeadingType", .int(0)), ("Hanging", .bool(false)), ("Burasagari", .bool(false)), ("KinsokuOrder", .int(0)), ("EveryLineComposer", .bool(false)),
            ])
        }
        let adjust: EngineValue = .dict([("Axis", .array([.real(1), .real(0), .real(1)])), ("XY", .array([.real(0), .real(0)]))])
        // the engine's text ends with a return of its own
        var runs = t.runs.filter { !$0.text.isEmpty }.map { (style($0), $0.text.utf16.count) }
        if !runs.isEmpty { runs[runs.count - 1].1 += 1 }
        let starts = t.paragraphRanges.map(\.location) + [t.length]
        var paragraphs = starts.indices.dropLast().map { (paragraph(t.paragraphStyle($0)), starts[$0 + 1] - starts[$0]) }
        if !paragraphs.isEmpty { paragraphs[paragraphs.count - 1].1 += 1 }
        let box = t.isParagraph
        let shape: EngineValue = .dict([
            ("ShapeType", .int(box ? 1 : 0)), ("Procession", .int(0)),
            ("Lines", .dict([("WritingDirection", .int(0)), ("Children", .array([]))])),
            ("Cookie", .dict([("Photoshop", .dict([
                ("ShapeType", .int(box ? 1 : 0)),
                box ? ("BoxBounds", .array([.real(0), .real(0), .real(Double(size.width)), .real(Double(size.height))])) : ("PointBase", .array([.real(0), .real(0)])),
                ("Base", .dict([("ShapeType", .int(box ? 1 : 0)), ("TransformPoint0", .array([.real(1), .real(0)])), ("TransformPoint1", .array([.real(0), .real(1)])),
                                ("TransformPoint2", .array([.real(0), .real(0)]))])),
            ]))])),
        ])
        let grey: EngineValue = .dict([("Type", .int(1)), ("Values", .array([.real(0), .real(0), .real(0), .real(1)]))])
        let basic = style({ var r = TextRun(""); r.font = t.runs.first?.font ?? r.font; r.size = 12 / k; return r }())
        let resources: EngineValue = .dict([
            ("KinsokuSet", .array([.dict([("Name", .string("None")), ("NoStart", .string("")), ("NoEnd", .string("")), ("Keep", .string("")), ("Hanging", .string(""))])])),
            ("MojiKumiSet", .array((1...4).map { .dict([("InternalName", .string("Photoshop6MojiKumiSet\($0)"))]) })),
            ("TheNormalStyleSheet", .int(0)), ("TheNormalParagraphSheet", .int(0)),
            ("ParagraphSheetSet", .array([.dict([("Name", .string("Normal RGB")), ("DefaultStyleSheet", .int(0)), ("Properties", paragraph(ParagraphStyle()))])])),
            ("StyleSheetSet", .array([.dict([("Name", .string("Normal RGB")), ("StyleSheetData", basic)])])),
            ("FontSet", .array(fonts.map { n in
                .dict([("Name", .string(photoshopFont(n))), ("Script", .int(0)), ("FontType", .int(CTFontHasTable(CTFontCreateWithName(n as CFString, 12, nil), CTFontTableTag(kCTFontTableGlyf)) ? 1 : 0)), ("Synthetic", .int(0))])
            })),
            ("SuperscriptSize", .real(0.583)), ("SuperscriptPosition", .real(0.333)), ("SubscriptSize", .real(0.583)), ("SubscriptPosition", .real(0.333)), ("SmallCapSize", .real(0.7)),
        ])
        return .dict([
            ("EngineDict", .dict([
                ("Editor", .dict([("Text", .string(source + "\r"))])),
                ("ParagraphRun", .dict([
                    ("DefaultRunData", .dict([("ParagraphSheet", .dict([("DefaultStyleSheet", .int(0)), ("Properties", .dict([]))])), ("Adjustments", adjust)])),
                    ("RunArray", .array(paragraphs.map { .dict([("ParagraphSheet", .dict([("DefaultStyleSheet", .int(0)), ("Properties", $0.0)])), ("Adjustments", adjust)]) })),
                    ("RunLengthArray", .array(paragraphs.map { .int($0.1) })), ("IsJoinable", .int(1)),
                ])),
                ("StyleRun", .dict([
                    ("DefaultRunData", .dict([("StyleSheet", .dict([("StyleSheetData", .dict([]))]))])),
                    ("RunArray", .array(runs.map { .dict([("StyleSheet", .dict([("StyleSheetData", $0.0)]))]) })),
                    ("RunLengthArray", .array(runs.map { .int($0.1) })), ("IsJoinable", .int(2)),
                ])),
                ("GridInfo", .dict([("GridIsOn", .bool(false)), ("ShowGrid", .bool(false)), ("GridSize", .real(18)), ("GridLeading", .real(22)), ("GridColor", grey),
                                    ("GridLeadingFillColor", grey), ("AlignLineHeightToGridFlags", .bool(false))])),
                ("AntiAlias", .int(antiAlias[t.antiAlias]?.value ?? 4)), ("UseFractionalGlyphWidths", .bool(true)),
                ("Rendered", .dict([("Version", .int(1)), ("Shapes", .dict([("WritingDirection", .int(t.orientation == .vertical ? 2 : 0)), ("Children", .array([shape]))]))])),
            ])),
            ("ResourceDict", resources), ("DocumentResources", resources),
        ])
    }

    // MARK: - In

    /// The type in a block, placed on the canvas; nil for what Photon's type can't be (skewed, a
    /// warp it doesn't know). `frames`: the document's 'Txt2' data. Colours are the file's numbers.
    static func content(_ b: Block, ppi: Double, frames: EngineValue? = nil) -> TextContent? {
        let m = b.matrix, sx = hypot(m.a, m.b), det = m.a * m.d - m.b * m.c
        guard sx > 1e-6, abs(det) > 1e-9, abs(m.a * m.c + m.b * m.d) / abs(det) < 0.02 else { return nil }
        // the height's scale goes into the sizes, as Photoshop's own panel shows them
        let sy = det / sx, k = Double(abs(sy)) * 72 / max(ppi, 1)
        guard let dict = b.engine["EngineDict"], var s = dict.at("Editor", "Text")?.text else { return nil }
        if s.hasSuffix("\r") || s.hasSuffix("\n") { s.removeLast() }
        // returns, and ⇧Return's line breaks
        let units = s.utf16.map { [13, 3, 0x2028, 0x2029].contains($0) ? 10 : $0 }
        guard !units.isEmpty else { return nil }
        let resources = b.engine["ResourceDict"] ?? b.engine["DocumentResources"] ?? .dict([])
        let fonts = (resources["FontSet"] ?? .array([])).items.map { f in f["Name"]?.text.map { fontHere($0) ?? $0 } ?? "" }
        let normal = resources["StyleSheetSet"]?[Int(resources["TheNormalStyleSheet"]?.number ?? 0)]?["StyleSheetData"] ?? .dict([])
        let normalParagraph = resources["ParagraphSheetSet"]?[Int(resources["TheNormalParagraphSheet"]?.number ?? 0)]?["Properties"] ?? .dict([])

        // paragraphs
        var pruns: [(from: Int, style: ParagraphStyle, auto: Double)] = [], at = 0
        let pr = dict["ParagraphRun"], plen = (pr?["RunLengthArray"] ?? .array([])).items
        for (i, r) in (pr?["RunArray"] ?? .array([])).items.enumerated() {
            let v = normalParagraph.merging(r.at("ParagraphSheet", "Properties"))
            func n(_ key: String) -> Double { ((v[key]?.number ?? 0) * k).within(1e5) }
            var p = ParagraphStyle()
            let j = Int(v["Justification"]?.number ?? 0)
            p.alignment = justification.indices.contains(j) ? justification[j] : .left
            p.indentFirst = n("FirstLineIndent"); p.indentLeft = n("StartIndent"); p.indentRight = n("EndIndent")
            p.spaceBefore = n("SpaceBefore"); p.spaceAfter = n("SpaceAfter"); p.hyphenate = v["AutoHyphenate"]?.flag ?? false
            pruns.append((at, p, v["AutoLeading"]?.number ?? 1.2))
            at += plen.indices.contains(i) ? Int(plen[i].number ?? 0) : 0
        }
        func paragraph(_ i: Int) -> (ParagraphStyle, Double) { pruns.last { $0.from <= i }.map { ($0.style, $0.auto) } ?? (ParagraphStyle(), 1.2) }

        // characters
        var runs: [TextRun] = []
        at = 0
        let cr = dict["StyleRun"], clen = (cr?["RunLengthArray"] ?? .array([])).items
        let list = (cr?["RunArray"] ?? .array([])).items
        for (i, r) in list.enumerated() where at < units.count {
            let end = i == list.count - 1 ? units.count : min(units.count, at + max(0, clen.indices.contains(i) ? Int(clen[i].number ?? 0) : 0))
            guard end > at else { continue }
            let v = normal.merging(cr?.at("DefaultRunData", "StyleSheet", "StyleSheetData")).merging(r.at("StyleSheet", "StyleSheetData"))
            func n(_ key: String, _ d: Double) -> Double { (v[key]?.number ?? d).within(1e5) }
            var x = TextRun(String(decoding: units[at..<end], as: UTF16.self))
            let f = Int(n("Font", 0))
            if fonts.indices.contains(f), !fonts[f].isEmpty { x.font = fonts[f] }
            x.size = max(0.01, n("FontSize", 12) * k)
            let auto = paragraph(at).1
            x.leading = v["AutoLeading"]?.flag ?? true ? (abs(auto - 1.2) < 0.001 ? nil : x.size * auto) : n("Leading", 0) * k
            if x.leading == 0 { x.leading = nil }
            x.tracking = n("Tracking", 0)
            x.kerning = v["AutoKerning"]?.flag ?? true ? .metrics : .none
            x.horizontalScale = max(1, n("HorizontalScale", 1) * 100); x.verticalScale = max(1, n("VerticalScale", 1) * 100)
            x.baselineShift = n("BaselineShift", 0) * k
            x.fauxBold = v["FauxBold"]?.flag ?? false; x.fauxItalic = v["FauxItalic"]?.flag ?? false
            let caps = Int(n("FontCaps", 0))
            x.smallCaps = caps == 1; x.allCaps = caps == 2
            x.underline = v["Underline"]?.flag ?? false; x.strikethrough = v["Strikethrough"]?.flag ?? false
            if v["Ligatures"]?.flag == false { x.set(.standardLigatures, false) }
            if v["DLigatures"]?.flag == true { x.set(.discretionaryLigatures, true) }
            x.color = colour(v["FillColor"])
            runs.append(x)
            at = end
        }
        guard !runs.isEmpty else { return nil }

        let rotation = Double(atan2(m.b, m.a)) * 180 / .pi
        var t = TextContent(runs: TextContent.merged(runs), transform: LayerTransform(x: 0, y: 0, scaleX: Double(sx / abs(sy)), scaleY: sy < 0 ? -1 : 1, rotation: rotation))
        if abs(t.transform.scaleX - 1) < 1e-6 { t.transform.scaleX = 1 }
        t.paragraphs = t.paragraphRanges.map { paragraph($0.location).0 }
        if case .enumerated(_, "Vrtc")? = b.text["Ornt"] { t.orientation = .vertical }
        let aa = dict["AntiAlias"]?.number ?? 4
        t.antiAlias = antiAlias.first { Double($0.value.value) == aa }?.key ?? .sharp
        if case .enumerated(_, let w)? = b.warp["warpStyle"], w != "warpNone" {
            guard let style = WarpStyle.allCases.first(where: { warpName($0) == w }), style != .custom else { return nil }
            var vertical = false
            if case .enumerated(_, "Vrtc")? = b.warp["warpRotate"] { vertical = true }
            let bend = b.warp.number("warpValue") ?? 0, h = b.warp.number("warpPerspective") ?? 0, v = b.warp.number("warpPerspectiveOther") ?? 0
            if bend != 0 || h != 0 || v != 0 { t.warp = LayerWarp(style: style, bend: bend, horizontalDistortion: h, verticalDistortion: v, vertical: vertical) }
        }

        // where it is
        if let f = frames, let along = path(f, index: Int(b.text.number("TextIndex") ?? 0)) {
            t.transform = LayerTransform(x: 0, y: 0)
            t.setCanvasPath(along.path.applying(m), kind: along.kind)
            t.path?.start = along.start; t.path?.end = along.end; t.path?.flipped = along.flipped
            return t
        }
        let cookie = dict.at("Rendered", "Shapes", "Children")?[0]?.at("Cookie", "Photoshop")
        if Int(cookie?["ShapeType"]?.number ?? 0) == 1, let bb = cookie?["BoxBounds"]?.items.compactMap(\.number), bb.count == 4, bb[2] > bb[0], bb[3] > bb[1] {
            let u = Double(abs(sy))
            t.boxWidth = max(1, (bb[2] - bb[0]) * u); t.boxHeight = max(1, (bb[3] - bb[1]) * u)
            let size = CGSize(width: t.boxWidth!, height: t.boxHeight!)
            let place = CGPoint(x: bb[0], y: bb[1]).applying(m)
            t.transform = TextContent.placing(t.transform, contentPoint: .zero, size: size, at: place)
        } else {
            t = t.paragraphsStyled { $0.alignment = $0.pointAlignment }
            let lay = TypeLayout(t, ppi: ppi)
            let base = cookie?["PointBase"]?.items.compactMap(\.number) ?? []
            t.transform = TextContent.placing(t.transform, contentPoint: lay.anchor, size: lay.size,
                                              at: CGPoint(x: base.count == 2 ? base[0] : 0, y: base.count == 2 ? base[1] : 0).applying(m))
        }
        return t
    }

    private static func colour(_ v: EngineValue?) -> RGB {
        let n = (v?["Values"]?.items ?? []).compactMap(\.number)
        switch Int(v?["Type"]?.number ?? 1) {
        case 0 where n.count >= 2: return RGB(n[1], n[1], n[1])
        case 2 where n.count >= 5: return InkProfile.working.color(Ink(n[1], n[2], n[3], n[4]))
        default: return n.count >= 4 ? RGB(n[1], n[2], n[3]) : .black
        }
    }

    /// The path a type layer's frame in 'Txt2' runs along or fills (the type's own px).
    static func path(_ d: EngineValue, index: Int) -> TextPath? {
        guard let f = d.at("0", "8", "0")?[index]?["0"], let data = f["2"], let c = f.at("1", "0")?.items.compactMap(\.number), c.count >= 8, c.count % 8 == 0,
              let type = data["0"]?.number, type == 1 || type == 2 else { return nil }
        let p = stride(from: 0, to: c.count, by: 2).map { CGPoint(x: c[$0], y: c[$0 + 1]) }
        func same(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.01 }
        let n = p.count / 4, closed = same(p[0], p[p.count - 1]) && n > 1
        var nodes: [PathNode] = []
        for i in 0..<n {
            nodes.append(PathNode(p[i * 4], in: i > 0 ? p[i * 4 - 2] : closed ? p[p.count - 2] : nil, out: p[i * 4 + 1]))
        }
        if !closed { nodes.append(PathNode(p[p.count - 1], in: p[p.count - 2])) }
        let v = VectorPath(subpaths: [VectorPath.Subpath(nodes: nodes, closed: closed)])
        let range = data["6"]?.items.compactMap(\.number) ?? []
        let from = range.count == 2 && range[0] >= 0 ? range[0] : 0, to = range.count == 2 && range[1] >= 0 ? range[1] : Double(n)
        return TextPath(path: v, kind: type == 2 ? .onPath : .inside, start: from, end: to > from ? to : closed ? to + Double(n) : Double(n), flipped: data.at("11", "0")?.flag ?? false)
    }

    // MARK: - Photon's own record

    /// The image resource (from the numbers set aside for plug-ins) and its name.
    static let recordResource = 4711, recordName = "Photon Type"

    struct Record: Codable {
        struct Layer: Codable {
            var name: String
            var rect: [Int]
            /// The layer's transparency, so a layer Photoshop changed isn't taken for this one.
            var sum: String
            var text: TextContent
        }
        var version = 1
        var layers: [Layer] = []
        var styles: TypeStyles?
    }

    static func resource(_ r: Record) -> Data? {
        guard !r.layers.isEmpty || r.styles != nil else { return nil }
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return try? e.encode(r)
    }

    static func record(_ f: PSDFile) -> Record? {
        guard f.resourceNames[recordResource] == recordName, let d = f.resource(recordResource) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: d)
    }

    /// What identifies a layer's pixels: its transparency (the colours too would differ by rounding).
    static func sum(_ rec: PSDLayerRecord, _ f: PSDFile) -> String? {
        guard let ch = rec.channel(-1), !rec.rect.isEmpty, let p = try? f.decode(ch, width: rec.rect.width, height: rec.rect.height) else { return nil }
        return p.withUnsafeBytes { SHA256.hash(data: $0) }.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// This Mac's name for a font a PSD names, nil when it isn't here. A variable font's named
    /// instance is “Family-BoldCondensed” in Photoshop and “Family_Bold-Condensed” to Core Text,
    /// which finds it by either.
    static func fontHere(_ n: String) -> String? {
        func plain(_ s: String) -> String { s.lowercased().filter { !"-_ ".contains($0) } }
        let here = CTFontCopyPostScriptName(CTFontCreateWithName(n as CFString, 12, nil)) as String
        return plain(here) == plain(n) ? here : nil
    }
    static func hasFont(_ n: String) -> Bool { fontHere(n) != nil }

    /// The name Photoshop has for a font.
    static func photoshopFont(_ n: String) -> String {
        guard let i = n.firstIndex(of: "_") else { return n }
        return n[..<i] + "-" + n[n.index(after: i)...].filter { $0 != "-" }
    }

    static func rect(_ r: PSDFile.Rect) -> [Int] { [r.left, r.top, r.right, r.bottom] }
}
