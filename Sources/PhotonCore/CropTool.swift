import CoreGraphics
import Foundation

// The Crop tool's options bar and its geometry (Compose), shared by the app, photon-cli and
// photon-mcp: what the width / height / resolution fields mean, the presets, how the box is
// drawn, turned and straightened. Committing it is `CropCommit`.

// MARK: - Sizes

public enum CropUnit: String, Codable, CaseIterable, Sendable {
    case px, inch = "in", cm, mm, pt

    /// How many of it make an inch (px depends on the resolution).
    var perInch: Double? {
        switch self { case .px: nil; case .inch: 1; case .cm: 2.54; case .mm: 25.4; case .pt: 72 }
    }
}

/// A width or height field: a number and, in W x H x Resolution, its unit.
public struct CropLength: Codable, Equatable, Hashable, Sendable {
    public var value: Double
    public var unit: CropUnit
    public init(_ value: Double, _ unit: CropUnit = .px) { self.value = value; self.unit = unit }

    public func pixels(ppi: Double) -> Double { unit.perInch.map { value / $0 * ppi } ?? value }
    public func inches(ppi: Double) -> Double { unit.perInch.map { value / $0 } ?? value / max(ppi, 1e-9) }

    /// "8.5 in", "1200px", "20" (in `unit`). Nil for anything else, and for 0 or less.
    public static func parse(_ text: String, unit: CropUnit = .px) -> CropLength? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        let number = String(t.prefix { $0.isNumber || $0 == "." })
        guard let v = Double(number), v > 0, v <= 300_000 else { return nil }
        let rest = t.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        switch rest {
        case "": return CropLength(v, unit)
        case "\"", "inch", "inches": return CropLength(v, .inch)
        case "pixel", "pixels": return CropLength(v, .px)
        default: return CropUnit(rawValue: rest).map { CropLength(v, $0) }
        }
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.3f", v).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }
    public var text: String { "\(Self.number(value)) \(unit.rawValue)" }
    public var numberText: String { Self.number(value) }
}

/// The options bar's preset menu and fields: Ratio (width : height, the pixels stay as they are)
/// or W x H x Resolution (the crop is resampled to that size).
public struct CropSpec: Codable, Equatable, Hashable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case ratio, size
        public var label: String { self == .ratio ? "Ratio" : "W x H x Resolution" }
    }
    public var mode: Mode
    public var width: CropLength?
    public var height: CropLength?
    /// Pixels per inch (W x H x Resolution).
    public var resolution: Double?

    public init(_ mode: Mode = .ratio, width: CropLength? = nil, height: CropLength? = nil, resolution: Double? = nil) {
        self.mode = mode; self.width = width; self.height = height; self.resolution = resolution
    }
    public static func ratio(_ w: Double, _ h: Double) -> CropSpec { CropSpec(.ratio, width: CropLength(w), height: CropLength(h)) }
    public static func size(_ w: CropLength?, _ h: CropLength?, ppi: Double? = nil) -> CropSpec { CropSpec(.size, width: w, height: h, resolution: ppi) }

    public var isEmpty: Bool { width == nil && height == nil && (mode == .ratio || resolution == nil) }

    /// Width / height the box is held to; nil = free.
    public func aspect(ppi: Double) -> Double? {
        guard let w = width, let h = height else { return nil }
        if mode == .ratio { return w.value / h.value }
        // px beside a real unit needs a resolution to compare the two
        let r = resolution ?? ppi
        return w.pixels(ppi: r) / h.pixels(ppi: r)
    }

    /// The ⇄ button and X: width and height change places.
    public var swapped: CropSpec { var s = self; s.width = height; s.height = width; return s }

    public struct Output: Equatable, Sendable { public var width: Int; public var height: Int; public var ppi: Double }

    /// What a box of `w` × `h` px becomes: the crop resampled to the fields' size. Without a
    /// resolution, a size in inches or cm keeps the pixels and sets the resolution to fit.
    public func output(boxWidth w: Double, boxHeight h: Double, ppi: Double) -> Output {
        let plain = Output(width: max(1, Int(w.rounded())), height: max(1, Int(h.rounded())), ppi: ppi)
        guard mode == .size, w > 0, h > 0, !isEmpty else { return plain }
        let real = [width, height].compactMap { $0 }.contains { $0.unit != .px }
        if resolution == nil, real {
            if let x = width, x.unit != .px { return Output(width: plain.width, height: plain.height, ppi: min(max(w / x.inches(ppi: ppi), 1), 30_000)) }
            if let y = height, y.unit != .px { return Output(width: plain.width, height: plain.height, ppi: min(max(h / y.inches(ppi: ppi), 1), 30_000)) }
        }
        let r = resolution ?? ppi
        func side(_ v: Double) -> Int { min(max(1, Int(v.rounded())), 300_000) }
        switch (width?.pixels(ppi: r), height?.pixels(ppi: r)) {
        case (let x?, let y?): return Output(width: side(x), height: side(y), ppi: r)
        case (let x?, nil): return Output(width: side(x), height: side(h * x / w), ppi: r)
        case (nil, let y?): return Output(width: side(w * y / h), height: side(y), ppi: r)
        case (nil, nil): return Output(width: side(w * r / ppi), height: side(h * r / ppi), ppi: r)     // the same print size
        }
    }
}

// MARK: - Presets

public struct CropPreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var spec: CropSpec
    public var id: String { name }
    public init(_ name: String, _ spec: CropSpec) { self.name = name; self.spec = spec }

    /// The ratios in the preset menu ("Original Ratio" is the canvas's own).
    public static let ratios: [CropPreset] = [
        CropPreset("1 : 1 (Square)", .ratio(1, 1)), CropPreset("4 : 5 (8 : 10)", .ratio(4, 5)), CropPreset("5 : 7", .ratio(5, 7)),
        CropPreset("2 : 3 (4 : 6)", .ratio(2, 3)), CropPreset("16 : 9", .ratio(16, 9)),
    ]
    public static let sizes: [CropPreset] = [
        CropPreset("4 x 5 in 300 ppi", .size(CropLength(4, .inch), CropLength(5, .inch), ppi: 300)),
        CropPreset("8.5 x 11 in 300 ppi", .size(CropLength(8.5, .inch), CropLength(11, .inch), ppi: 300)),
        CropPreset("1024 x 768 px 92 ppi", .size(CropLength(1024), CropLength(768), ppi: 92)),
        CropPreset("1280 x 800 px 113 ppi", .size(CropLength(1280), CropLength(800), ppi: 113)),
        CropPreset("1366 x 768 px 135 ppi", .size(CropLength(1366), CropLength(768), ppi: 135)),
    ]

    /// Original Ratio: the canvas's, in its lowest terms when they're short.
    public static func original(_ canvas: DocCanvas) -> CropSpec {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = max(1, gcd(canvas.width, canvas.height)), w = canvas.width / g, h = canvas.height / g
        return w < 100 && h < 100 ? .ratio(Double(w), Double(h)) : .ratio(Double(canvas.width), Double(canvas.height))
    }
    /// Front Image: the document's own size and resolution, for cropping others to match.
    public static func frontImage(_ canvas: DocCanvas) -> CropSpec {
        .size(CropLength(Double(canvas.width)), CropLength(Double(canvas.height)), ppi: canvas.ppi)
    }

    /// A preset by name: built in or saved, spaces and case aside ("16:9", "4x5in300ppi").
    public static func named(_ name: String, canvas: DocCanvas, saved: [CropPreset] = []) -> CropPreset? {
        func key(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }
        let k = key(name)
        if k == "original" || k == "originalratio" { return CropPreset("Original Ratio", original(canvas)) }
        if k == "front" || k == "frontimage" { return CropPreset("Front Image", frontImage(canvas)) }
        let all = saved + ratios + sizes
        return all.first { key($0.name) == k } ?? all.first { key(String($0.name.prefix { $0 != "(" })) == k }
    }
}

/// The presets made with New Crop Preset….
public final class CropPresetLibrary: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var shared: CropPresetLibrary { CropPresetLibrary(file: DocumentPackage.supportDirectory.appendingPathComponent("CropPresets.json")) }

    public var saved: [CropPreset] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<CropPreset>.self, from: d))?.values ?? []
    }
    /// Reads, changes and saves the list, one program at a time.
    @discardableResult
    func change<T>(_ body: (inout [CropPreset]) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var list = saved
            let r = try body(&list)
            try write(list)
            return r
        }
    }
    public func add(_ p: CropPreset) throws { try FileLock.hold(file) { try write(saved.filter { $0.name != p.name } + [p]) } }
    public func remove(_ name: String) throws { try FileLock.hold(file) { try write(saved.filter { $0.name != name }) } }

    private func write(_ list: [CropPreset]) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try e.encode(list), to: file, replacing: LossyArray<CropPreset>.self)
    }
}

// MARK: - The options that stay set

/// What the canvas past the picture gets when the crop reaches over its edges.
public enum CropFill: String, Codable, CaseIterable, Sendable {
    case background, generativeExpand = "generative-expand", contentAware = "content-aware"
    public var label: String {
        switch self { case .background: "Background (default)"; case .generativeExpand: "Generative Expand"; case .contentAware: "Content-Aware Fill" }
    }
    /// The empty corners get filled, so the box keeps its size as it turns.
    public var fills: Bool { self != .background }
}

public enum CropOverlayShow: String, Codable, CaseIterable, Sendable {
    case always, auto, never
    public var label: String {
        switch self { case .always: "Always Show Overlay"; case .auto: "Auto Show Overlay"; case .never: "Never Show Overlay" }
    }
}

public struct CropSettings: Codable, Equatable, Sendable {
    public var spec = CropSpec()
    public var overlay = CropGuide.thirds
    public var overlayOrientation = 0
    public var overlayShow = CropOverlayShow.always
    /// The box moves and turns over a still picture; off, the picture moves and turns under the box.
    public var classic = false
    public var showCroppedArea = true
    public var autoCenter = true
    public var shield = true
    /// nil = Match Canvas.
    public var shieldColor: RGB?
    public var shieldOpacity = 0.75
    public var autoAdjustOpacity = true
    public var deletePixels = false
    public var fill = CropFill.background
    public init() {}

    enum CodingKeys: String, CodingKey {
        case spec, overlay, overlayOrientation, overlayShow, classic, showCroppedArea, autoCenter, shield, shieldColor, shieldOpacity,
             autoAdjustOpacity, deletePixels, fill
    }
    /// A setting that's missing or unknown keeps its default.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ k: CodingKeys, _ v: inout T) { if let x = try? c.decode(T.self, forKey: k) { v = x } }
        read(.spec, &spec); read(.overlay, &overlay); read(.overlayOrientation, &overlayOrientation); read(.overlayShow, &overlayShow)
        read(.classic, &classic); read(.showCroppedArea, &showCroppedArea); read(.autoCenter, &autoCenter); read(.shield, &shield)
        shieldColor = try? c.decode(RGB.self, forKey: .shieldColor)
        read(.shieldOpacity, &shieldOpacity); read(.autoAdjustOpacity, &autoAdjustOpacity); read(.deletePixels, &deletePixels); read(.fill, &fill)
        shieldOpacity = min(max(shieldOpacity, 0), 1)
    }
}

extension CropGuide: Codable {}

// MARK: - The box

public enum CropBoxGeometry {
    /// The largest box of `aspect` inside `rect`, centred, with the aspect as given: 16 : 9 stays
    /// wide on a portrait picture (the right-click menu's ratios follow the picture instead).
    public static func largest(aspect: Double, in rect: CGRect) -> CGRect {
        guard aspect > 0, aspect.isFinite, rect.width > 0, rect.height > 0 else { return rect }
        var w = Double(rect.width), h = w / aspect
        if h > Double(rect.height) { h = Double(rect.height); w = h * aspect }
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// The box the tool shows before anything is dragged: the canvas, or the largest box of the ratio.
    public static func start(_ spec: CropSpec, canvas: DocCanvas) -> TransformBox {
        let r = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        return TransformBox(rect: spec.aspect(ppi: canvas.ppi).map { largest(aspect: $0, in: r) } ?? r)
    }

    /// Whether every corner is on `rect` (within a hundredth of a pixel).
    public static func isInside(_ b: TransformBox, _ rect: CGRect) -> Bool {
        let r = rect.insetBy(dx: -0.01, dy: -0.01)
        return b.corners.allSatisfy { $0.x >= r.minX && $0.x <= r.maxX && $0.y >= r.minY && $0.y <= r.maxY }
    }

    /// `b` made smaller about its centre until no corner is off `rect`, keeping its shape and angle.
    public static func shrunk(_ b: TransformBox, into rect: CGRect) -> TransformBox {
        guard rect.contains(b.center) else { return b }
        var s = 1.0
        for p in b.corners {
            let dx = Double(p.x - b.center.x), dy = Double(p.y - b.center.y)
            if dx > 1e-9 { s = min(s, Double(rect.maxX - b.center.x) / dx) } else if dx < -1e-9 { s = min(s, Double(rect.minX - b.center.x) / dx) }
            if dy > 1e-9 { s = min(s, Double(rect.maxY - b.center.y) / dy) } else if dy < -1e-9 { s = min(s, Double(rect.minY - b.center.y) / dy) }
        }
        var out = b
        out.width = b.width * max(s, 0); out.height = b.height * max(s, 0)
        return abs(out.width) >= 1 && abs(out.height) >= 1 ? out : b
    }

    /// `b` turned to `angle` (degrees, clockwise). A box that was on the picture stays on it: it
    /// gets smaller rather than taking in empty corners, unless `keepSize` (they'll be filled).
    public static func turned(_ b: TransformBox, to angle: Double, canvas: CGRect, keepSize: Bool = false) -> TransformBox {
        var t = b
        t.rotation = normal(angle)
        return keepSize || !isInside(b, canvas) ? t : shrunk(t, into: canvas)
    }

    /// −180…180.
    public static func normal(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 } else if x <= -180 { x += 360 }
        return x
    }

    /// Straighten: the crop angle that makes the line from `a` to `b` level, or upright when it's
    /// nearer that (−45…45).
    public static func straightenAngle(from a: CGPoint, to b: CGPoint) -> Double? {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        guard hypot(dx, dy) > 1e-6 else { return nil }
        let d = atan2(dy, dx) * 180 / .pi
        let r = d - (d / 90).rounded() * 90
        return abs(r) < 1e-9 ? 0 : r
    }

    /// A box dragged out from `a` to `b`, held to `aspect` when there's one; `fromCenter` (⌥) grows it both ways.
    public static func drawn(from a: CGPoint, to b: CGPoint, aspect: Double?, fromCenter: Bool = false) -> CGRect {
        var w = Double(b.x - a.x), h = Double(b.y - a.y)
        if let k = aspect, k > 0 {
            if abs(w) > abs(h) * k { h = abs(w) / k * (h < 0 ? -1 : 1) } else { w = abs(h) * k * (w < 0 ? -1 : 1) }
        }
        return fromCenter ? CGRect(x: Double(a.x) - abs(w), y: Double(a.y) - abs(h), width: abs(w) * 2, height: abs(h) * 2)
                          : CGRect(x: a.x, y: a.y, width: w, height: h).standardized
    }

    /// New fields on a box already there: the largest box of the ratio, about where it was, at its angle.
    public static func applying(_ spec: CropSpec, to b: TransformBox?, canvas: DocCanvas) -> TransformBox? {
        guard let b, let k = spec.aspect(ppi: canvas.ppi) else { return b }
        let r = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        var n = TransformBox(rect: largest(aspect: k, in: r))
        n.rotation = b.rotation
        return shrunk(n, into: r)
    }
}

// MARK: - Guides on a box that isn't square

extension CropGuide {
    /// The guide's lines on a box of `aspect` (width / height), in its unit square: Diagonal at a
    /// true 45° from each corner, Triangle's short sides square to its long one.
    public func lines(orientation: Int, aspect: Double) -> [(CGPoint, CGPoint)] {
        guard aspect > 0, aspect.isFinite else { return lines(orientation: orientation) }
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        switch self {
        case .diagonal:
            let kx = min(1, 1 / aspect), ky = min(1, aspect)
            return [(p(0, 0), p(kx, ky)), (p(1, 0), p(1 - kx, ky)), (p(0, 1), p(kx, 1 - ky)), (p(1, 1), p(1 - kx, 1 - ky))]
        case .triangle:
            let near = aspect * aspect / (aspect * aspect + 1), far = 1 - near           // the feet of the two perpendiculars
            let mirrored = ((orientation % 2) + 2) % 2 == 1
            return mirrored ? [(p(1, 0), p(0, 1)), (p(0, 0), p(1 - near, near)), (p(1, 1), p(1 - far, far))]
                            : [(p(0, 0), p(1, 1)), (p(1, 0), p(near, near)), (p(0, 1), p(far, far))]
        default: return lines(orientation: orientation)
        }
    }

    /// Golden Spiral's curve through its rectangles, in the unit square; nil for the other guides.
    public func spiral(orientation: Int = 0) -> [CGPoint]? {
        guard self == .goldenSpiral else { return nil }
        let o = ((orientation % 4) + 4) % 4, phi = 0.618
        var out: [CGPoint] = [], r = CGRect(x: 0, y: 0, width: 1, height: 1)
        for i in 0..<8 {
            // each square's quarter turn: from one corner to the opposite one, about a third
            let sq: CGRect, c: CGPoint, from: Double
            switch i % 4 {
            case 0:
                sq = CGRect(x: r.minX, y: r.minY, width: r.width * phi, height: r.height); c = CGPoint(x: sq.maxX, y: sq.maxY); from = 180
                r = CGRect(x: sq.maxX, y: r.minY, width: r.maxX - sq.maxX, height: r.height)
            case 1:
                sq = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * phi); c = CGPoint(x: sq.minX, y: sq.maxY); from = 270
                r = CGRect(x: r.minX, y: sq.maxY, width: r.width, height: r.maxY - sq.maxY)
            case 2:
                sq = CGRect(x: r.maxX - r.width * phi, y: r.minY, width: r.width * phi, height: r.height); c = CGPoint(x: sq.minX, y: sq.minY); from = 0
                r = CGRect(x: r.minX, y: r.minY, width: sq.minX - r.minX, height: r.height)
            default:
                sq = CGRect(x: r.minX, y: r.maxY - r.height * phi, width: r.width, height: r.height * phi); c = CGPoint(x: sq.maxX, y: sq.minY); from = 90
                r = CGRect(x: r.minX, y: r.minY, width: r.width, height: sq.minY - r.minY)
            }
            for k in (i == 0 ? 0 : 1)...12 {
                let a = (from + 90 * Double(k) / 12) * .pi / 180
                out.append(CGPoint(x: c.x + sq.width * CGFloat(cos(a)), y: c.y + sq.height * CGFloat(sin(a))))
            }
        }
        return out.map { CGPoint(x: o & 1 == 1 ? 1 - $0.x : $0.x, y: o & 2 == 2 ? 1 - $0.y : $0.y) }
    }
}
