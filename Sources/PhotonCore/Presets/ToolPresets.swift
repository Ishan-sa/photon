import CoreGraphics
import Foundation

// Window ▸ Tool Presets: a tool with its options bar as it was, by a name. What each tool's options are is
// one table here (`ToolSettings`), for the panel, the options bar's Reset Tool, photon-cli and photon-mcp.

/// A setting's value, as JSON has it.
public enum PresetValue: Codable, Equatable, Hashable, Sendable {
    case null, flag(Bool), number(Double), text(String), list([PresetValue]), object([String: PresetValue])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .flag(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode([PresetValue].self) { self = .list(v) }
        else { self = .object(try c.decode([String: PresetValue].self)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .flag(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// Anything that can be written as JSON.
    public init<T: Encodable>(encoding v: T) {
        let x = (try? JSONEncoder().encode([v])).flatMap { try? JSONDecoder().decode([PresetValue].self, from: $0) }
        self = x?.first ?? .null
    }
    public func decoded<T: Decodable>(_: T.Type = T.self) -> T? {
        (try? JSONEncoder().encode([self])).flatMap { try? JSONDecoder().decode([T].self, from: $0) }?.first
    }
    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var flag: Bool? { if case .flag(let v) = self { v } else { nil } }
    public var text: String? { if case .text(let v) = self { v } else { nil } }
}

/// One option of a tool.
public struct ToolSetting: Sendable {
    public enum Kind: Sendable {
        case number(ClosedRange<Double>), flag, choice([String])
        /// Something bigger (a brush, a gradient, a crop); the closure says whether a value is one.
        case object(@Sendable (PresetValue) -> Bool)
        public var isObject: Bool { if case .object = self { true } else { false } }
    }
    public let key: String, label: String, kind: Kind
    /// What Reset Tool goes back to. nil: the app knows (the type tools' font).
    public let standard: PresetValue?

    /// A value it can have: a number inside its range; nil when it's something else.
    public func fitted(_ v: PresetValue) -> PresetValue? {
        switch kind {
        case .number(let r): v.number.flatMap { $0.isFinite ? .number(min(max($0, r.lowerBound), r.upperBound)) : nil }
        case .flag: v.flag.map { .flag($0) }
        case .choice(let l): v.text.flatMap { t in l.first { $0.lowercased() == t.lowercased() } }.map { .text($0) }
        case .object(let ok): ok(v) ? v : nil
        }
    }
    /// "1…5000", "on or off", "replace, add…"
    public var says: String {
        switch kind {
        case .number(let r): "\(FieldText.number(r.lowerBound))…\(FieldText.number(r.upperBound))"
        case .flag: "true or false"
        case .choice(let l): l.joined(separator: ", ")
        case .object: "as a preset that has it lists it"
        }
    }
    private enum FieldText { static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) } }
}

public enum ToolSettings {
    private typealias S = ToolSetting
    private static func n(_ k: String, _ l: String, _ r: ClosedRange<Double>, _ d: Double) -> S { S(key: k, label: l, kind: .number(r), standard: .number(d)) }
    private static func f(_ k: String, _ l: String, _ d: Bool) -> S { S(key: k, label: l, kind: .flag, standard: .flag(d)) }
    private static func c<E: CaseIterable & RawRepresentable>(_ k: String, _ l: String, _ d: E) -> S where E.RawValue == String {
        S(key: k, label: l, kind: .choice(E.allCases.map(\.rawValue)), standard: .text(d.rawValue))
    }
    private static func c(_ k: String, _ l: String, _ all: [String], _ d: String) -> S { S(key: k, label: l, kind: .choice(all), standard: .text(d)) }
    private static func o<T: Codable>(_ k: String, _ l: String, _ t: T.Type, _ d: T?) -> S {
        S(key: k, label: l, kind: .object { $0.decoded(T.self) != nil }, standard: d.map { PresetValue(encoding: $0) })
    }

    private static let size = n("size", "Size", 1...5000, 60), hardness = n("hardness", "Hardness", 0...100, 50)
    private static let opacity = n("opacity", "Opacity", 1...100, 100), flow = n("flow", "Flow", 1...100, 100)
    /// The brush with its dynamics. Its size, hardness and spacing are the settings after it.
    private static let brush = o("brush", "Brush", BrushSettings.self, BrushSettings(tip: BrushTip(diameter: 60, spacing: 0.1)))
    private static let paints = BlendMode.allCases.map(\.rawValue) + ["behind", "clear"]
    private static let stroke = [brush, size, hardness, opacity, flow, n("spacing", "Spacing", 1...1000, 10), n("smoothing", "Smoothing", 0...100, 10),
                                 f("pressureSize", "Pressure for Size", false), f("pressureOpacity", "Pressure for Opacity", false), f("pressureFlow", "Pressure for Flow", false)]
    private static let selecting = [c("selection", "Selection", SelectionOp.replace), n("feather", "Feather", 0...250, 0)]
    private static let marquee = selecting + [c("style", "Style", ["normal", "fixedRatio", "fixedSize"], "normal"), n("ratioWidth", "Ratio Width", 0.001...9999, 1), n("ratioHeight", "Ratio Height", 0.001...9999, 1),
                                              n("width", "Width", 1...30000, 64), n("height", "Height", 1...30000, 64)]
    private static let wand = [c("selection", "Selection", SelectionOp.replace)]
    private static let focus = [size, hardness, c("mode", "Mode", PixelBrush.modes.map(\.rawValue), "normal"), n("strength", "Strength", 1...100, 50), f("sampleAllLayers", "Sample All Layers", false)]
    private static let toning = [size, hardness, opacity, c("range", "Range", DodgeBurn.Range.midtones)]
    private static let type = [o("character", "Character", TextRun.self, nil), o("paragraph", "Paragraph", TextContent.self, nil)]
    private static let pen = [f("shape", "Shape", false), c("operation", "Path Operation", PathOperation.combine), f("autoAddDelete", "Auto Add/Delete", true), f("rubberBand", "Rubber Band", true)]
    private static let gray = FillContent(.solid(RGB(0.2, 0.2, 0.2)))
    private static let shape = [c("shapeMode", "Pick Tool Mode", ["shape", "path", "pixels"], "shape"), c("combine", "Path Operation", ["newLayer"] + PathOperation.allCases.map(\.rawValue), "newLayer"),
                                S(key: "fill", label: "Fill", kind: .object { $0 == .null || $0.decoded(FillContent.self) != nil }, standard: PresetValue(encoding: gray)),
                                S(key: "stroke", label: "Stroke", kind: .object { $0 == .null || $0.decoded(FillContent.self) != nil }, standard: .null),
                                n("strokeWidth", "Stroke Width", 0...1200, 3), c("strokeAlign", "Stroke Align", StrokeAlignment.inside), c("strokeCaps", "Stroke Caps", StrokeCap.butt),
                                c("strokeCorners", "Stroke Corners", StrokeJoin.miter), o("strokeDash", "Stroke Dash", [Double].self, [])]

    /// By the tool's raw value, in the order they're put back. A tool that isn't here has no options to keep.
    public static let table: [String: [ToolSetting]] = {
        var t: [String: [S]] = [
            "move": [f("autoSelect", "Auto-Select", false), f("alignToCanvas", "Align To Canvas", false)],
            "rectMarquee": marquee, "ellipseMarquee": marquee, "singleRowMarquee": selecting, "singleColumnMarquee": selecting,
            "lasso": selecting, "polygonLasso": selecting,
            "magneticLasso": selecting + [n("width", "Width", 1...256, 10), n("contrast", "Contrast", 1...100, 10), n("frequency", "Frequency", 0...100, 57), f("tabletPressure", "Tablet Pressure", false)],
            "objectSelection": wand, "quickSelection": wand + [size],
            "magicWand": wand + [n("tolerance", "Tolerance", 0...255, 32), f("antiAlias", "Anti-alias", true), f("contiguous", "Contiguous", true), f("sampleAllLayers", "Sample All Layers", true)],
            "crop": [o("crop", "Ratio and Size", CropSpec.self, CropSpec()), f("deleteCroppedPixels", "Delete Cropped Pixels", false), c("cropFill", "Fill", CropFill.background)],
            "spotHealing": [size, hardness, opacity], "remove": [size, opacity],
            "healing": [size, hardness, opacity, f("aligned", "Aligned", true)], "cloneStamp": [size, hardness, opacity, f("aligned", "Aligned", true)],
            "patch": [o("patch", "Patch", ContentAwarePatchOp.Options.self, .init())], "contentAwareMove": [o("contentAwareMove", "Content-Aware Move", ContentAwareMoveOp.Options.self, .init())],
            "redEye": [n("pupilSize", "Pupil Size", 1...100, 50), n("darken", "Darken Amount", 1...100, 50)],
            "brush": stroke + [c("mode", "Mode", paints, "normal")], "pencil": stroke + [c("mode", "Mode", paints, "normal")],
            "eraser": stroke + [c("eraserMode", "Mode", PaintOps.EraserMode.brush), f("eraseToHistory", "Erase to History", false)],
            "historyBrush": stroke,
            "mixerBrush": [brush, size, hardness, n("wet", "Wet", 0...100, 50), n("load", "Load", 1...100, 50), n("mix", "Mix", 0...100, 50), n("mixerFlow", "Flow", 1...100, 100),
                           f("loadAfterStroke", "Load After Each Stroke", true), f("cleanAfterStroke", "Clean After Each Stroke", true), f("loadSolidColorsOnly", "Load Solid Colors Only", false),
                           f("sampleAllLayers", "Sample All Layers", false)],
            "backgroundEraser": [size, hardness, c("sampling", "Sampling", BackgroundEraser.Sampling.continuous), c("limits", "Limits", BackgroundEraser.Limits.contiguous),
                                 n("tolerance", "Tolerance", 1...100, 50), f("protectForeground", "Protect Foreground Color", false)],
            "magicEraser": [n("tolerance", "Tolerance", 0...255, 32), f("antiAlias", "Anti-alias", true), f("contiguous", "Contiguous", true), f("sampleAllLayers", "Sample All Layers", false),
                            n("fillOpacity", "Opacity", 1...100, 100)],
            "gradient": [S(key: "gradient", label: "Gradient", kind: .object { ToolGradient.choice($0) != nil }, standard: .text("foregroundToBackground")),
                         c("gradientStyle", "Style", GradientStyle.linear), c("mode", "Mode", paints.filter { $0 != "clear" }, "normal"), n("fillOpacity", "Opacity", 1...100, 100),
                         f("reverse", "Reverse", false), f("transparency", "Transparency", true)],
            "paintBucket": [c("mode", "Mode", paints, "normal"), n("fillOpacity", "Opacity", 1...100, 100), n("tolerance", "Tolerance", 0...255, 32), f("antiAlias", "Anti-alias", true),
                            f("contiguous", "Contiguous", true), f("sampleAllLayers", "All Layers", false)],
            "blur": focus, "sharpen": focus + [f("protectDetail", "Protect Detail", true)], "smudge": focus + [f("fingerPainting", "Finger Painting", false)],
            "dodge": toning, "burn": toning, "sponge": [size, hardness, opacity],
            "pen": pen, "freeformPen": pen + [n("curveFit", "Curve Fit", 0.5...10, 2)],
        ]
        for k in ["type", "verticalType", "typeMask", "verticalTypeMask"] { t[k] = type }
        t["rectangle"] = shape + [n("cornerRadius", "Corner Radius", 0...30000, 0)]
        t["ellipse"] = shape
        t["triangle"] = shape + [n("cornerRadius", "Corner Radius", 0...30000, 0)]
        t["polygon"] = shape + [n("sides", "Sides", 3...100, 5), n("starRatio", "Star Ratio", 1...100, 100), n("cornerRadius", "Corner Radius", 0...30000, 0)]
        t["line"] = shape + [n("weight", "Weight", 1...1000, 3), o("arrowheads", "Arrowheads", LineArrows.self, LineArrows(start: false, end: false))]
        t["customShape"] = shape + [S(key: "customShape", label: "Shape", kind: .object { $0.text?.isEmpty == false }, standard: .text("builtin.heart")), c("sizing", "Shape Size", CustomShapeSizing.unconstrained)]
        return t
    }()

    public static func of(_ tool: String) -> [ToolSetting] { table[tool] ?? [] }
    /// The tools that paint with the foreground colour, whose presets can hold it (Include Color).
    public static let colored: Set<String> = ["brush", "pencil", "mixerBrush", "gradient", "paintBucket"]

    /// What of `s` the tool has, in range. The rest is left out.
    public static func fitted(_ s: [String: PresetValue], for tool: String) -> [String: PresetValue] {
        var out: [String: PresetValue] = [:]
        for k in of(tool) { if let v = s[k.key], let x = k.fitted(v) { out[k.key] = x } }
        return out
    }
}

/// The Gradient tool's gradient in a preset: one of the two that follow the colours, or a gradient of its own.
public enum ToolGradient {
    public static let following: [(String, GradientChoice)] = [("foregroundToBackground", .foregroundToBackground), ("foregroundToTransparent", .foregroundToTransparent)]
    private struct Fixed: Codable { var name: String, gradient: GradientFill }
    public static func value(_ g: GradientChoice) -> PresetValue {
        if case .fixed(let n, let f) = g { return PresetValue(encoding: Fixed(name: n, gradient: f)) }
        return .text(following.first { $0.1 == g }!.0)
    }
    public static func choice(_ v: PresetValue) -> GradientChoice? {
        if let t = v.text { return following.first { $0.0 == t }?.1 }
        return v.decoded(Fixed.self).map { .fixed(name: $0.name, $0.gradient) }
    }
}

public struct ToolPreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The tool's raw value, "rectMarquee".
    public var tool: String
    /// By `ToolSettings`' keys. One that's missing stays as it is when the preset is picked.
    public var settings: [String: PresetValue]
    /// Include Color.
    public var foreground: RGB?, background: RGB?

    public init(_ name: String, tool: String, _ settings: [String: PresetValue], foreground: RGB? = nil, background: RGB? = nil, id: String = UUID().uuidString) {
        self.id = id; self.name = name; self.tool = tool; self.settings = ToolSettings.fitted(settings, for: tool)
        self.foreground = foreground; self.background = background
    }
    enum CodingKeys: String, CodingKey { case id, name, tool, settings, foreground, background }
    /// Fails for a tool this Photon hasn't got.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let t = try c.decode(String.self, forKey: .tool)
        guard ToolBarLayout.allTools.contains(t) else { throw DecodingError.dataCorruptedError(forKey: .tool, in: c, debugDescription: "no tool \(t)") }
        self.init(try c.decode(String.self, forKey: .name), tool: t, (try? c.decode([String: PresetValue].self, forKey: .settings)) ?? [:],
                  foreground: try? c.decode(RGB.self, forKey: .foreground), background: try? c.decode(RGB.self, forKey: .background),
                  id: (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString)
    }

    public var brush: BrushSettings? { settings["brush"]?.decoded() }
    /// All but its id and name.
    var bare: ToolPreset { var p = self; p.id = ""; p.name = ""; return p }

    /// "Rectangular Marquee Tool 2": the name New Tool Preset suggests.
    public static func suggestedName(_ tool: String, among names: [String]) -> String {
        let base = ToolBarLayout.name(tool)
        return (1...).lazy.map { "\(base) \($0)" }.first { n in !names.contains { PresetNames.same($0, n) } }!
    }

    /// Photon's own.
    public static let builtIn: [ToolPreset] = {
        func p(_ n: String, _ t: String, _ s: [String: PresetValue]) -> ToolPreset { ToolPreset(n, tool: t, s, id: "builtin.tool.\(t).\(n)") }
        return [
            p("Rectangle 4 to 5", "rectMarquee", ["style": .text("fixedRatio"), "ratioWidth": .number(4), "ratioHeight": .number(5)]),
            p("Lasso with a Soft Edge", "lasso", ["feather": .number(20)]),
            p("Portrait 4 : 5", "crop", ["crop": PresetValue(encoding: CropSpec.ratio(4, 5))]),
            p("Soft Clone", "cloneStamp", ["size": .number(120), "hardness": .number(0), "opacity": .number(50), "aligned": .flag(true)]),
            p("Light Touch", "brush", ["size": .number(200), "hardness": .number(0), "opacity": .number(100), "flow": .number(8), "mode": .text("normal")]),
            p("Hard Line", "brush", ["size": .number(8), "hardness": .number(100), "opacity": .number(100), "flow": .number(100), "smoothing": .number(40), "mode": .text("normal")]),
            p("Lift Shadows", "dodge", ["size": .number(300), "hardness": .number(0), "opacity": .number(6), "range": .text("shadows")]),
            p("Calm Highlights", "burn", ["size": .number(300), "hardness": .number(0), "opacity": .number(6), "range": .text("highlights")]),
        ]
    }()
}

/// The user's tool presets, in Application Support/Photon/Tool Presets.json.
public final class ToolPresetLibrary: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var shared: ToolPresetLibrary { ToolPresetLibrary(file: DocumentPackage.supportDirectory.appendingPathComponent("Tool Presets.json")) }

    public var saved: [ToolPreset] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<ToolPreset>.self, from: d))?.values ?? []
    }
    /// Reads, changes and saves the list, one program at a time.
    @discardableResult
    func change<T>(_ body: (inout [ToolPreset]) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var list = saved
            let r = try body(&list)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(list), to: file, replacing: LossyArray<ToolPreset>.self)
            return r
        }
    }
    /// Adds a preset; a name that is taken gets a number.
    @discardableResult
    public func add(_ p: ToolPreset) throws -> ToolPreset {
        var q = p
        q.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.name.isEmpty else { throw PresetProblem("Give the tool preset a name.") }
        return try change { l in
            q.name = PresetNames.free(q.name) { n in (l + ToolPreset.builtIn).contains { PresetNames.same($0.name, n) } }
            l.append(q)
            return q
        }
    }
}
