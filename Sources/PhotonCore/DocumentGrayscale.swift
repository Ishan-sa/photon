import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Mode ▸ Grayscale.
//
// A Grayscale document is one whose profile is a grey one (`DocColorSpace.grays`). Its numbers have
// one value a pixel, kept as three equal ones so everything that reads RGBA goes on working. What
// makes them grey:
// - content comes into the compositor through `DocumentPixels.documentNumbers` and
//   `DocumentNumbers.encode`, which give a grey profile's number for the colour's luminance;
// - adjustments and smart filters end in `DocumentRenderPass.grayed`;
// - `DocumentNumbers.decode`, the way out of the compositor, takes the luminance again;
// - bitmaps are stored through `DocumentPixels.cgImage`, which works the numbers out the same way.
// None of it runs in an RGB document.
//
// Converting (`DocumentMode.setColorMode`, `DocumentColorProfile.convert`) makes what the layers
// hold grey: pixels, colours, patterns. Image layers (smart objects) keep their own files; back in
// RGB they carry a step that shows them grey (`ColorReinterpretation.gray`).
//
// Photoshop's own default grey is Dot Gain 20%, a printing curve that comes as a file with it.
// Photon uses Gray Gamma 2.2, the grey profile Photoshop's web and monitor settings use.

/// A grey profile: its tone curve is `gamma`, its white D50.
struct GrayProfile: Sendable {
    let name: String
    /// As the file holds it (an ICC u8Fixed8 number).
    let gamma: Double
    /// An RGB space with this curve on each channel: a document's numbers (`DocColorSpace.cgSpace`).
    let rgb: CGColorSpace
    /// The one-channel profile, for files.
    let gray: CGColorSpace
    let icc: Data

    static let gamma22 = GrayProfile("Gray Gamma 2.2", 563)
    static let gamma18 = GrayProfile("Gray Gamma 1.8", 461)
    /// A 32 Bits/Channel grey document's numbers: light itself.
    static let linear = GrayProfile("Gray Linear", 256)

    private init(_ name: String, _ g: UInt16) {
        self.name = name
        gamma = Double(g) / 256
        let curve = [UInt8(g >> 8), UInt8(g & 255)]
        icc = Self.profile(name, curve, rgb: false)
        gray = CGColorSpace(iccData: icc as CFData) ?? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
        rgb = CGColorSpace(iccData: Self.profile(name, curve, rgb: true) as CFData) ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Grey numbers on sRGB's own curve.
    static let sRGBCurve: CGColorSpace = {
        let curve = (0..<1024).flatMap { i -> [UInt8] in
            let v = Double(i) / 1023, y = UInt16(((v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) * 65535).rounded())
            return [UInt8(y >> 8), UInt8(y & 255)]
        }
        return CGColorSpace(iccData: profile("sRGB Gray", curve, rgb: false) as CFData) ?? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
    }()

    /// How much of a colour's light each linear sRGB channel is (Y at D50).
    static let weights = DocumentColorProfile.toXYZ[1]

    // MARK: Numbers

    /// The grey number of light `y`, 0…1.
    func number(light y: Double) -> Double { pow(min(max(y, 0), 1), 1 / gamma) }

    /// A colour layers keep, as this profile's number (three equal ones).
    func numbers(_ c: RGB) -> RGB {
        func light(_ v: Double) -> Double { let a = abs(v); return (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1) }
        let w = Self.weights
        let v = number(light: w[0] * light(c.r) + w[1] * light(c.g) + w[2] * light(c.b))
        return RGB(v, v, v)
    }

    /// Numbers in this profile as a colour layers keep. Unequal ones (a Color Picker's) give the
    /// grey of the colour they would be.
    func color(_ n: RGB) -> RGB {
        func light(_ v: Double) -> Double { pow(min(max(v, 0), 1), gamma) }
        let w = Self.weights
        let y = n.r == n.g && n.g == n.b ? light(n.r) : w[0] * light(n.r) + w[1] * light(n.g) + w[2] * light(n.b)
        let v = y <= 0.0031308 ? y * 12.92 : 1.055 * pow(y, 1 / 2.4) - 0.055
        return RGB(v, v, v)
    }

    /// Linear light to numbers, back, and any numbers made grey (premultiplied).
    func encode(_ linear: CIImage) -> CIImage { apply("docEncodeGray", linear) }
    func decode(_ numbers: CIImage) -> CIImage { apply("docDecodeGray", numbers) }
    func neutral(_ numbers: CIImage) -> CIImage { apply("docNeutral", numbers) }

    /// Reading a file: the numbers of its own grey profile (a Dot Gain curve, say) as this
    /// profile's, one for each 16-bit value. nil when the profile can't be used.
    func table(from cs: CGColorSpace) -> [UInt16]? {
        let info = CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let ramp = (0...65535).map { UInt16($0) }.withUnsafeBufferPointer { Data(buffer: $0) }
        guard cs.model == .monochrome, let provider = CGDataProvider(data: ramp as CFData),
              let cg = CGImage(width: 256, height: 256, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: 512, space: cs,
                               bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false,
                               intent: .relativeColorimetric),
              let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 16, bytesPerRow: 512, space: gray, bitmapInfo: info)
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        guard let out = ctx.data else { return nil }
        return Array(UnsafeBufferPointer(start: out.assumingMemoryBound(to: UInt16.self), count: 65536))
    }

    private func apply(_ kernel: String, _ i: CIImage) -> CIImage {
        DocKernels.color(kernel).apply(extent: i.extent, arguments: [i, gamma]) ?? i
    }

    // MARK: The profile

    /// A small ICC v2 display profile: grey ('kTRC'), or RGB with sRGB's primaries and the same curve.
    /// `points`: a gamma, or the curve's points (16-bit, big-endian).
    private static func profile(_ name: String, _ points: [UInt8], rgb: Bool) -> Data {
        func u32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - $0 * 8)) } }
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }
        func fixed(_ v: Double) -> [UInt8] { u32(Int((v * 65536).rounded())) }
        func xyz(_ v: [Double]) -> [UInt8] { ascii("XYZ ") + u32(0) + v.flatMap(fixed) }
        let curve = ascii("curv") + u32(0) + u32(points.count / 2) + points
        let desc = ascii("desc") + u32(0) + u32(name.utf8.count + 1) + ascii(name) + [UInt8](repeating: 0, count: 1 + 8 + 3 + 67)
        let d50 = [0.9642, 1.0, 0.8249]
        var tags: [(String, [UInt8])] = [("desc", desc), ("cprt", ascii("text") + u32(0) + ascii("Public domain") + [0]), ("wtpt", xyz(d50))]
        if rgb {
            let m = DocumentColorProfile.toXYZ
            for (k, c) in ["r", "g", "b"].enumerated() {
                tags.append((c + "XYZ", xyz([m[0][k], m[1][k], m[2][k]])))
                tags.append((c + "TRC", curve))
            }
        } else {
            tags.append(("kTRC", curve))
        }
        var table: [UInt8] = u32(tags.count), body: [UInt8] = []
        let start = 128 + 4 + 12 * tags.count
        for (sig, d) in tags {
            table += ascii(sig) + u32(start + body.count) + u32(d.count)
            body += d + [UInt8](repeating: 0, count: (4 - d.count % 4) % 4)
        }
        let head = u32(start + body.count) + u32(0) + [2, 0x10, 0, 0] + ascii("mntr") + ascii(rgb ? "RGB " : "GRAY") + ascii("XYZ ")
            + [0x07, 0xEA, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0] + ascii("acsp") + ascii("APPL") + [UInt8](repeating: 0, count: 24) + d50.flatMap(fixed)
        return Data(head + [UInt8](repeating: 0, count: 128 - head.count) + table + body)
    }
}

extension DocColorSpace {
    /// A Grayscale document's profile.
    public var isGray: Bool { self == .grayGamma22 || self == .grayGamma18 }
    var gray: GrayProfile? {
        switch self {
        case .grayGamma22: .gamma22
        case .grayGamma18: .gamma18
        default: nil
        }
    }
    /// The profile as files carry it: one channel for a grey one.
    public var fileSpace: CGColorSpace { gray?.gray ?? ink?.cgSpace ?? cgSpace }
    /// What Image ▸ Mode ▸ Grayscale converts to, and RGB Color (Photoshop's working spaces).
    public static let workingGray = DocColorSpace.grayGamma22
    public static let workingRGB = DocColorSpace.sRGB
}

extension DocumentPixels {
    /// How much ink a colour is in `space`, 0…1: the K the Info panel and Color Picker show in a
    /// Grayscale document (white 0, black 1).
    public static func ink(_ c: RGB, in space: DocColorSpace) -> Double { 1 - documentNumbers(c, in: space).r }

    /// A colour as a document with `space` can show it: its grey in a Grayscale one.
    public static func shown(_ c: RGB, in space: DocColorSpace) -> RGB { space.gray.map { $0.color($0.numbers(c)) } ?? c }

    /// `K` as the panels show it: a whole percentage.
    public static func inkPercent(number v: Double) -> Int { Int(((1 - min(max(v, 0), 1)) * 100).rounded()) }

    /// The one-channel profile for grey numbers kept in `space`: a grey profile's own, else a grey
    /// one with sRGB's curve (Save for Web's Convert to sRGB).
    static func graySpace(for space: CGColorSpace) -> CGColorSpace {
        for g in [GrayProfile.gamma22, .gamma18] where CFEqual(space, g.rgb) || CFEqual(space, g.gray) { return g.gray }
        return GrayProfile.sRGBCurve
    }

    /// A picture as a file holds it: a Grayscale document's has one channel (and its transparency),
    /// with the grey profile. `gray`: it is a Grayscale document's, whatever its colour space.
    static func forFile(_ cg: CGImage, gray: Bool = false) -> CGImage {
        guard let cs = cg.colorSpace, cs.model == .rgb, gray || (cs.name == nil && [GrayProfile.gamma22, .gamma18].contains { CFEqual(cs, $0.rgb) })
        else { return cg }
        return oneChannel(cg, graySpace(for: cs)) ?? cg
    }

    /// A picture whose three channels are equal as one channel (and its transparency, when it has
    /// any). nil when it isn't 8- or 16-bit RGBA.
    static func oneChannel(_ cg: CGImage, _ space: CGColorSpace) -> CGImage? {
        guard cg.bitsPerPixel == cg.bitsPerComponent * 4, cg.bitsPerComponent == 8 || cg.bitsPerComponent == 16,
              let data = cg.dataProvider?.data as Data? else { return nil }
        let w = cg.width, h = cg.height, size = cg.bitsPerComponent / 8, row = cg.bytesPerRow
        let premultiplied = cg.alphaInfo == .premultipliedLast
        let info: UInt32 = cg.bitsPerComponent == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
        guard data.count >= row * (h - 1) + w * size * 4 else { return nil }
        // straight alpha, as PNG and TIFF keep it
        func planes<T: FixedWidthInteger & UnsignedInteger>(_: T.Type) -> (px: Data, clear: Bool) {
            let top = Double(T.max)
            var out = [T](repeating: 0, count: w * h * 2), clear = false
            data.withUnsafeBytes { raw in
                for y in 0..<h {
                    let p = raw.baseAddress!.advanced(by: y * row).assumingMemoryBound(to: T.self)
                    for x in 0..<w {
                        let v = p[x * 4], a = premultiplied ? p[x * 4 + 3] : T.max, i = (y * w + x) * 2
                        if a == T.max { out[i] = v } else {
                            clear = true
                            out[i] = a == 0 ? 0 : T(min((Double(v) / Double(a) * top).rounded(), top))
                        }
                        out[i + 1] = a
                    }
                }
            }
            if !clear { out = (0..<(w * h)).map { out[$0 * 2] } }
            return (out.withUnsafeBufferPointer { Data(buffer: $0) }, clear)
        }
        let (px, clear) = size == 2 ? planes(UInt16.self) : planes(UInt8.self)
        let n = clear ? 2 : 1
        guard let provider = CGDataProvider(data: px as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: size * 8, bitsPerPixel: size * 8 * n, bytesPerRow: w * size * n, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info | (clear ? CGImageAlphaInfo.last : .none).rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - What Grayscale has

extension Adjustment.Kind {
    /// Adjustments that need colour: Photoshop dims them in a Grayscale document, and drops their
    /// layers when one is converted.
    public var needsColor: Bool {
        switch self {
        case .vibrance, .hueSaturation, .colorBalance, .blackWhite, .photoFilter, .channelMixer, .colorLookup, .selectiveColor: true
        default: false
        }
    }
    public func available(in canvas: DocCanvas) -> Bool { available(in: canvas.colorSpace) && (!canvas.isFloat || inFloat) }
}

/// A command a Grayscale (or CMYK) document doesn't have (the app dims it).
public struct NeedsColor: LocalizedError {
    public let command: String
    public let mode: String
    public init(_ command: String, in space: DocColorSpace = .grayGamma22) { self.command = command; mode = space.modeTitle }
    public var errorDescription: String? { "\(command) isn't available in a \(mode) document (Image ▸ Mode ▸ RGB Color has it)." }
}

extension Adjustment {
    /// A Grayscale file's Levels or Curves: some writers put the grey channel after an untouched
    /// composite one.
    var fileChannel: Adjustment {
        switch self {
        case .levels(var p): if p.rgb == LevelsChannel() { p.rgb = p.red }; return .levels(p)
        case .curves(var p): if p.rgb == Curves.identity { p.rgb = p.red }; return .curves(p)
        default: return self
        }
    }

    /// The adjustment on a document with one channel: Levels and Curves keep their composite one.
    var singleChannel: Adjustment {
        switch self {
        case .levels(let p): var q = Levels(); q.rgb = p.rgb; return .levels(q)
        case .curves(let p): var q = Curves(); q.rgb = p.rgb; return .curves(q)
        default: return self
        }
    }
}

// MARK: - Image ▸ Mode

extension DocumentMode {
    /// Image ▸ Mode ▸ Grayscale, or RGB Color: converts every layer. `flatten` flattens the image
    /// first (the dialog's Flatten). Going to Grayscale drops the adjustment layers that need colour.
    public static func setColorMode(_ doc: inout PhotonDocument, gray: Bool, flatten: Bool = false, dither: Bool = true,
                                    renderer: DocumentRenderer) throws {
        try SpecialModes.leave(&doc, for: gray ? .workingGray : .workingRGB, renderer: renderer)
        guard doc.canvas.colorSpace.modeName != (gray ? "Gray" : "RGB") else { return }
        try DocumentColorProfile.convert(&doc, to: gray ? .workingGray : .workingRGB, dither: dither, flatten: flatten, renderer: renderer)
    }

    /// Image ▸ Mode ▸ Grayscale, RGB Color or CMYK Color, by the profile to end in (another mode's; the
    /// same mode changes nothing).
    public static func setMode(_ doc: inout PhotonDocument, to profile: DocColorSpace, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true,
                               flatten: Bool = false, dither: Bool = true, renderer: DocumentRenderer) throws {
        try SpecialModes.leave(&doc, for: profile, renderer: renderer)                 // SpecialModes.swift
        guard doc.canvas.colorSpace.modeName != profile.modeName else { return }
        try DocumentColorProfile.convert(&doc, to: profile, intent: intent, blackPointCompensation: blackPoint, dither: dither, flatten: flatten, renderer: renderer)
    }

    /// The adjustment layers Grayscale would drop.
    public static func colorAdjustments(in doc: PhotonDocument) -> [DocLayer] {
        adjustments(in: doc, notIn: .workingGray)
    }
    /// The adjustment layers a document with profile `space` can't have.
    public static func adjustments(in doc: PhotonDocument, notIn space: DocColorSpace) -> [DocLayer] {
        doc.allLayers.filter { if case .adjustment(let a) = $0.content { return !a.kind.available(in: space) }; return false }
    }

    /// `doc` without them. A layer clipped to one is released.
    static func dropAdjustments(_ doc: inout PhotonDocument, notIn space: DocColorSpace) {
        func keep(_ layers: [DocLayer]) -> [DocLayer] {
            var out: [DocLayer] = [], baseGone = false
            for var l in layers {
                if !l.clipped { baseGone = false }
                if case .adjustment(let a) = l.content, !a.kind.available(in: space) { if !l.clipped { baseGone = true }; continue }
                if baseGone { l.clipped = false }
                if case .group(var g) = l.content { g.children = keep(g.children); l.content = .group(g) }
                out.append(l)
            }
            return out
        }
        guard !adjustments(in: doc, notIn: space).isEmpty else { return }
        doc.layers = keep(doc.layers)
        if doc.layers.isEmpty {
            doc.layers = [DocLayer(.paint(PaintContent(width: doc.canvas.width, height: doc.canvas.height, transform: .centred(in: doc.canvas))), name: "Layer 1")]
        }
        DocumentLayerOps.normalizeClipping(in: &doc)
        doc.pruneLinks()
    }
}

// MARK: - Converting what layers hold

extension SmartFilterKind {
    /// Puts colour in a grey picture.
    var makesColor: Bool { [.colorHalftone, .mezzotint, .lensFlare].contains(self) }
}

extension SmartFilter {
    /// Its result is made grey: it was in a Grayscale document, now RGB, whose picture stays grey.
    var staysGray: Bool {
        get { values["gray"] == 1 }
        set { values["gray"] = newValue ? 1 : nil }
    }
}

/// What crossing between RGB and Grayscale changes in a layer beyond Convert to Profile's own work.
struct GrayCrossing {
    let toGray: Bool, fromGray: Bool
    let from: DocColorSpace, to: DocColorSpace
    let color: (RGB) -> RGB
    let package: DocumentPackage
    private var tiles: [String: PatternFill] = [:]

    init(from: DocColorSpace, to: DocColorSpace, color: @escaping (RGB) -> RGB, package: DocumentPackage) {
        self.from = from; self.to = to
        toGray = to.isGray; fromGray = from.isGray; self.color = color; self.package = package
    }

    private static let prefix = "gray."

    /// The pattern with a grey tile of its own in the document.
    mutating func pattern(_ p: PatternFill) throws -> PatternFill {
        guard toGray || fromGray else { return p }
        guard !p.patternID.hasPrefix(Self.prefix) else { return p }
        var out = p
        if let hit = tiles[p.patternID] {
            out.patternID = hit.patternID; out.assetID = hit.assetID
            return out
        }
        guard let tile = PatternTiles.tile(p, assets: package.assetsDirectory) else { return p }
        // in sRGB's numbers, as tiles are kept: the grey each pixel has in Gray Gamma 2.2
        let g = GrayProfile.gamma22
        guard let cg = DocumentPixels.cgImage(g.decode(g.encode(CIImage(cgImage: tile))), .legacy) else { return p }
        out.assetID = try package.addAsset(image: cg, format: .asGiven)
        out.patternID = Self.prefix + p.patternID
        tiles[p.patternID] = out
        return out
    }

    /// `value` with every pattern in it made grey.
    mutating func patterns<T: Codable>(_ value: T) throws -> T {
        let tree = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
        var found = false
        func walk(_ x: Any, _ c: inout GrayCrossing) throws -> Any {
            if let d = x as? [String: Any] {
                if d["patternID"] is String {
                    found = true
                    let p = try JSONDecoder().decode(PatternFill.self, from: JSONSerialization.data(withJSONObject: d))
                    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(c.pattern(p)))
                }
                return try d.mapValues { try walk($0, &c) }
            }
            if let a = x as? [Any] { return try a.map { try walk($0, &c) } }
            return x
        }
        let out = try walk(tree, &self)
        return found ? try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: out, options: [.fragmentsAllowed])) : value
    }

    /// Remove's patches as grey pictures of the document's own.
    mutating func retouch(_ r: Retouch) throws -> Retouch {
        var out = r, made: [String: String] = [:]
        func grey(_ file: String) throws -> String {
            if let m = made[file] { return m }
            let g = GrayProfile.gamma22
            guard let img = CIImage(contentsOf: package.assetURL(file)), let cg = DocumentPixels.cgImage(g.decode(g.encode(img)), .legacy) else { return file }
            made[file] = try package.addAsset(image: cg, format: .asGiven)
            return made[file]!
        }
        for k in out.fills.indices { out.fills[k].file = try grey(out.fills[k].file) }
        for k in out.strokes.indices { if let i = out.strokes[k].from?.image { out.strokes[k].from?.image = try grey(i) } }
        return out
    }

    /// Blending Options that name channels: one channel has none to leave out.
    static func blending(_ b: inout AdvancedBlending?, _ i: inout BlendIf?) {
        if var a = b { a.red = true; a.green = true; a.blue = true; b = a.isDefault ? nil : a }
        if let r = i { var only = BlendIf(); only.gray = r.gray; i = only.isDefault ? nil : only }
    }

    mutating func layer(_ l: inout DocLayer) throws {
        if !l.styles.isEmpty { l.styles = try patterns(l.styles) }
        if toGray || from.isLab != to.isLab { Self.blending(&l.advancedBlending, &l.blendIf) }       // (Red isn't Lightness)
        if from.isCMYK { l.advancedBlending?.black = nil; l.blendIf?.black = BlendIf.Pair() }
        for k in l.filters.indices {
            if l.filters[k].kind.usesColors { l.filters[k].foreground = color(l.filters[k].foreground); l.filters[k].background = color(l.filters[k].background) }
            if fromGray, l.filters[k].kind == .addNoise { l.filters[k].values["mono"] = 1 }        // it was grey noise
            if fromGray, l.filters[k].kind.makesColor { l.filters[k].staysGray = true }
        }
        switch l.content {
        case .adjustment(.retouch(let r)) where toGray || fromGray: l.content = .adjustment(.retouch(try retouch(r)))
        case .adjustment(let a): l.content = .adjustment(InkMode.converted(toGray ? a.singleChannel : a, from: from, to: to).recoloured(color))
        case .paint, .fill, .shape: l.content = try patterns(l.content)
        case .group(var g):
            if var a = g.artboard { a.color = color(a.color); g.artboard = a; l.content = .group(g) }
        case .image, .text: break
        }
    }

    mutating func comp(_ c: inout LayerComp) throws {
        for k in c.layers.indices {
            var s = c.layers[k]
            s.styles = try patterns(DocumentColorProfile.recolour(s.styles, color))
            if toGray || from.isLab != to.isLab { Self.blending(&s.advancedBlending, &s.blendIf) }
            if from.isCMYK { s.advancedBlending?.black = nil; s.blendIf?.black = BlendIf.Pair() }
            c.layers[k] = s
        }
    }
}
