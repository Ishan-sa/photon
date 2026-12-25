import CoreGraphics
import Foundation

// Image ▸ Mode ▸ Indexed Color: an RGB document of one layer whose pixels are the colours of a table of
// at most 256. The palettes and dithers are Save for Web's (WebPalette.swift); Exact, Uniform, Custom
// and the Forced colours are here. What is painted afterwards takes the nearest colour in the table.

public struct ColorTable: Equatable, Hashable, Sendable {
    /// In the document's own numbers.
    public var colors: [PaletteColor]
    /// The picture may have transparent pixels.
    public var transparent: Bool
    public init(_ colors: [PaletteColor], transparent: Bool = false) { self.colors = Array(colors.prefix(256)); self.transparent = transparent }

    func map(_ px: FlatPixels, dither: WebDither, amount: Int) -> [UInt8] { WebPalette.map(px.web, table: colors, dither: dither, amount: amount) }

    // MARK: Image ▸ Mode ▸ Color Table's presets

    public enum Preset: String, CaseIterable, Sendable {
        case blackBody, grayscale, macOS, spectrum, windows
        public var label: String {
            switch self { case .blackBody: "Black Body"; case .grayscale: "Grayscale"; case .macOS: "System (Mac OS)"; case .spectrum: "Spectrum"; case .windows: "System (Windows)" }
        }
        public var colors: [PaletteColor] {
            func ramp(_ stops: [(Double, RGB)]) -> [PaletteColor] {
                let g = stops.map { GradientStop($0.0, $0.1) }
                return (0..<256).map { PaletteColor(LUT.gradient(g, Double($0) / 255)) }
            }
            switch self {
            case .blackBody: return ramp([(0, .black), (1 / 3, RGB(1, 0, 0)), (2 / 3, RGB(1, 1, 0)), (1, .white)])
            case .grayscale: return WebPalette.grays(256)
            case .macOS: return WebPalette.macOS
            case .spectrum: return ramp([(0, RGB(1, 0, 0)), (1 / 6, RGB(1, 0, 1)), (2 / 6, RGB(0, 0, 1)), (3 / 6, RGB(0, 1, 1)), (4 / 6, RGB(0, 1, 0)), (5 / 6, RGB(1, 1, 0)), (1, RGB(1, 0, 0))])
            case .windows: return WebPalette.windows
            }
        }
    }

    // MARK: .act files

    /// Photoshop's color table file: 256 × RGB, then how many are used and which is transparent (0xFFFF: none).
    public var act: Data {
        var d = Data(colors.flatMap { [$0.r, $0.g, $0.b] })
        d.append(Data(count: 768 - d.count))
        let n = UInt16(colors.count)
        return d + Data([UInt8(n >> 8), UInt8(n & 255), 255, 255])
    }
    public init?(act d: Data) {
        let b = [UInt8](d)
        guard b.count == 768 || b.count == 772 else { return nil }
        let n = b.count == 772 ? Int(b[768]) << 8 | Int(b[769]) : 256
        self.init((0..<(n == 0 || n > 256 ? 256 : n)).map { PaletteColor(b[$0 * 3], b[$0 * 3 + 1], b[$0 * 3 + 2]) })
    }
}

extension ColorTable: Codable {
    private enum CodingKeys: String, CodingKey { case colors, transparent }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s = Array(try c.decode(String.self, forKey: .colors).utf8.prefix(256 * 6))
        let v = stride(from: 0, to: s.count - s.count % 6, by: 6).map { i in UInt32(String(decoding: s[i..<(i + 6)], as: UTF8.self), radix: 16) ?? 0 }
        self.init(v.isEmpty ? [PaletteColor(0, 0, 0), PaletteColor(255, 255, 255)] : v.map { PaletteColor(UInt8($0 >> 16 & 255), UInt8($0 >> 8 & 255), UInt8($0 & 255)) },
                  transparent: (try? c.decodeIfPresent(Bool.self, forKey: .transparent)) ?? false)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(colors.map(\.hex).joined(), forKey: .colors)
        try c.encode(transparent, forKey: .transparent)
    }
}

extension PaletteColor {
    public init(_ c: RGB) {
        func v(_ x: Double) -> UInt8 { UInt8((min(max(x, 0), 1) * 255).rounded()) }
        self.init(v(c.r), v(c.g), v(c.b))
    }
    public var rgb: RGB { RGB(Double(r) / 255, Double(g) / 255, Double(b) / 255) }
}

/// The Indexed Color dialog.
public struct IndexedOptions: Equatable, Sendable {
    public enum Palette: Equatable, Hashable, Sendable {
        case exact, macOS, windows, web, uniform, perceptual, selective, adaptive
        case custom([PaletteColor])
        /// Photoshop's list, without its Master palettes (made from several images) and Custom.
        public static let listed: [Palette] = [.exact, .macOS, .windows, .web, .uniform, .perceptual, .selective, .adaptive]
        public var label: String {
            switch self {
            case .exact: "Exact"
            case .macOS: "System (Mac OS)"
            case .windows: "System (Windows)"
            case .web: "Web"
            case .uniform: "Uniform"
            case .perceptual: "Local (Perceptual)"
            case .selective: "Local (Selective)"
            case .adaptive: "Local (Adaptive)"
            case .custom: "Custom…"
            }
        }
        /// Whether Colors can be set.
        public var counts: Bool { [.uniform, .perceptual, .selective, .adaptive].contains(self) }
    }
    public enum Forced: String, CaseIterable, Sendable {
        case none, blackWhite, primaries, web
        public var label: String { switch self { case .none: "None"; case .blackWhite: "Black and White"; case .primaries: "Primaries"; case .web: "Web" } }
        var colors: [PaletteColor] {
            switch self {
            case .none: return []
            case .blackWhite: return [PaletteColor(0, 0, 0), PaletteColor(255, 255, 255)]
            case .primaries: return Self.blackWhite.colors + [(255, 0, 0), (0, 255, 0), (0, 0, 255), (0, 255, 255), (255, 0, 255), (255, 255, 0)].map { PaletteColor($0.0, $0.1, $0.2) }
            case .web: return WebPalette.web216
            }
        }
    }
    public var palette = Palette.selective
    public var colors = 256
    public var forced = Forced.blackWhite
    public var transparency = true
    /// What transparent edges, or without Transparency everything transparent, lies on.
    public var matte = RGB.white
    public var dither = WebDither.diffusion
    public var amount = 75
    /// Colours that are in the table already aren't dithered.
    public var preserveExact = true
    public init() {}
}

public enum IndexedColor {
    /// The table for `px`, or why there is none.
    /// `most`: 255 when one more place goes to transparent.
    static func table(_ px: FlatPixels, _ o: IndexedOptions, most: Int = 256) throws -> [PaletteColor] {
        let web = px.web, n = min(max(o.colors, 2), most)
        var forced = o.forced.colors
        if !o.palette.counts || o.palette == .uniform { forced = [] }
        guard forced.count <= n else { throw SpecialModeError.option("\(o.forced.label) needs at least \(forced.count) colors.") }
        func local(_ r: WebReduction) -> [PaletteColor] {
            // the forced colours take places of their own unless the picture's table has them
            let all = WebPalette.build(web, reduction: r, count: n), has = Set(all.map(\.key))
            let lost = forced.filter { !has.contains($0.key) }
            guard all.count + lost.count > n else { return all + lost }
            let fewer = WebPalette.build(web, reduction: r, count: max(1, n - forced.count)), keys = Set(forced.map(\.key))
            return Array((forced + fewer.filter { !keys.contains($0.key) }).prefix(n))
        }
        switch o.palette {
        case .exact:
            var seen: [UInt32: Int] = [:], out: [PaletteColor] = []
            for i in 0..<px.count where px.isOpaque(i) {
                let c = PaletteColor(px.rgba[i * 4], px.rgba[i * 4 + 1], px.rgba[i * 4 + 2])
                if seen[c.key] == nil { seen[c.key] = out.count; out.append(c); if out.count > most { throw SpecialModeError.option("Exact needs a picture with \(most) colors or fewer.") } }
            }
            return out.isEmpty ? [PaletteColor(0, 0, 0)] : out
        case .macOS: return WebPalette.macOS
        case .windows: return WebPalette.windows
        case .web: return WebPalette.web216
        case .uniform:
            let k = (2...6).last { $0 * $0 * $0 <= max(n, 8) } ?? 2
            let v = (0..<k).map { UInt8((Double($0) * 255 / Double(k - 1)).rounded()) }
            return v.flatMap { r in v.flatMap { g in v.map { PaletteColor(r, g, $0) } } }
        case .perceptual: return local(.perceptual)
        case .selective: return local(.selective)
        case .adaptive: return local(.adaptive)
        case .custom(let c):
            guard !c.isEmpty else { throw SpecialModeError.option("The custom table has no colors.") }
            return Array(c.prefix(256))
        }
    }

    /// Image ▸ Mode ▸ Indexed Color.
    public static func convert(_ doc: inout PhotonDocument, _ o: IndexedOptions = IndexedOptions(), renderer: DocumentRenderer) throws {
        guard SpecialModes.available(.indexed, for: doc.canvas) else { throw SpecialModeError.from(.indexed, "an RGB or Grayscale document with 8 bits a channel") }
        var d = doc
        if d.canvas.isGray { try DocumentMode.setMode(&d, to: .workingRGB, flatten: true, renderer: renderer) }
        var px = try FlatPixels(d, renderer, clear: o.transparency, matte: o.matte)
        let see = o.transparency && (0..<px.count).contains { !px.isOpaque($0) }
        let t = ColorTable(Array(try table(px, o, most: see ? 255 : 256).prefix(see ? 255 : 256)), transparent: see)
        var index = t.map(px, dither: o.dither, amount: o.amount)
        if o.preserveExact, o.dither != .none {
            var at: [UInt32: UInt8] = [:]
            for (i, c) in t.colors.enumerated() where at[c.key] == nil { at[c.key] = UInt8(i) }
            for i in 0..<px.count { if let k = at[PaletteColor(px.rgba[i * 4], px.rgba[i * 4 + 1], px.rgba[i * 4 + 2]).key] { index[i] = k } }
        }
        for i in 0..<px.count where px.isOpaque(i) { let c = t.colors[Int(index[i])]; px.set(i, c.r, c.g, c.b) }
        d.canvas.special = .indexed(t)
        try SpecialModes.put(px, in: &d, renderer: renderer)
        doc = d
    }

    /// Image ▸ Mode ▸ Color Table: every pixel of a colour that changed changes with it.
    public static func setTable(_ colors: [PaletteColor], in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let old = doc.canvas.colorTable else { throw SpecialModeError.option("Only an Indexed Color document has a color table.") }
        guard !colors.isEmpty else { throw SpecialModeError.option("The color table has no colors.") }
        var px = try FlatPixels(doc, renderer, clear: old.transparent)
        let index = old.map(px, dither: .none, amount: 0), new = ColorTable(colors, transparent: old.transparent)
        for i in 0..<px.count where px.isOpaque(i) { let c = new.colors[min(Int(index[i]), new.colors.count - 1)]; px.set(i, c.r, c.g, c.b) }
        doc.canvas.special = .indexed(new)
        try SpecialModes.put(px, in: &doc, renderer: renderer)
    }
}
