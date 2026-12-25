import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// A CMYK document's profile: its ICC data, and ColorSync's conversions sampled into tables the GPU
// and the CPU both read, so the canvas, the Info panel, the pickers and the files agree.
// Design and measurements: docs/superpowers/specs/2026-12-24-print-colour-design.md.
//
// - Ink → look: 33 steps an ink, holding encoded extended sRGB (Relative Colorimetric with Black
//   Point Compensation, as Photoshop shows a CMYK document by default).
// - Colour → ink: a grid over Lab, one per rendering intent.
//
// Black Point Compensation is worked out here (ICC's published method, a scale in XYZ between the two
// blacks): Core Graphics' own turns white paper into 11% cyan with the system's CMYK profile.

/// Amounts of cyan, magenta, yellow and black, 0…1.
public struct Ink: Codable, Equatable, Hashable, Sendable {
    public var c, m, y, k: Double
    public init(_ c: Double, _ m: Double, _ y: Double, _ k: Double) { self.c = c; self.m = m; self.y = y; self.k = k }
    public static let none = Ink(0, 0, 0, 0)
    /// All four together, 0…4 (Info's Total Ink, as a fraction).
    public var total: Double { c + m + y + k }
    public var values: [Double] { [c, m, y, k] }
    /// Whole percentages, as the panels show them.
    public var percents: [Int] { values.map { Int((min(max($0, 0), 1) * 100).rounded()) } }

    public init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        self.init(try a.decode(Double.self), try a.decode(Double.self), try a.decode(Double.self), try a.decode(Double.self))
    }
    public func encode(to encoder: Encoder) throws {
        var a = encoder.unkeyedContainer()
        for v in values { try a.encode(v) }
    }
}

extension RGB {
    /// The inks a colour is made of in a CMYK document (16 bits each); nil for one given as RGB.
    /// `r`, `g`, `b` are how it looks.
    public var ink: Ink? {
        get {
            guard packedInk != Self.noInk else { return nil }
            func v(_ s: UInt64) -> Double { Double((packedInk >> s) & 0xFFFF) / 65280 }
            return Ink(v(48), v(32), v(16), packedInk & 0xFFFF == Self.labMark ? -1 : v(0))
        }
        set {
            guard let i = newValue else { packedInk = Self.noInk; return }
            // 65280 = 255 × 256: whole 8-bit values come back exactly
            func p(_ v: Double) -> UInt64 { UInt64((min(max(v.isFinite ? v : 0, 0), 1) * 65280).rounded()) }
            packedInk = p(i.c) << 48 | p(i.m) << 32 | p(i.y) << 16 | (i.isLab ? Self.labMark : p(i.k))
        }
    }
    static let noInk = UInt64.max
    /// Instead of an amount of black (65280 at most): these are Lab numbers (LabDocument.swift).
    private static let labMark: UInt64 = 0xFF01
    public init(_ look: RGB, ink: Ink?) { self = look; self.ink = ink }
    /// The colour without its inks.
    public var plain: RGB { RGB(r, g, b) }
}

public final class InkProfile: @unchecked Sendable {
    /// The start of the data's SHA-256: what `DocColorSpace.cmyk` holds.
    public let id: String
    public let name: String
    public let icc: Data
    public let cgSpace: CGColorSpace

    /// Not a profile: the numbers of a Lab document (`lab`, LabDocument.swift).
    let isLab: Bool

    static let steps = 33              // ink → look
    static let labSteps = 49           // colour → ink

    private init?(icc: Data) {
        guard let cs = CGColorSpace(iccData: icc as CFData), cs.model == .cmyk, cs.numberOfComponents == 4 else { return nil }
        self.icc = icc
        cgSpace = cs
        id = SHA256.hash(data: icc).prefix(8).map { String(format: "%02x", $0) }.joined()
        name = ICCName.read(icc) ?? "CMYK Profile"
        isLab = false
    }
    init(labNamed n: String) {
        icc = Data(); cgSpace = CGColorSpace(name: CGColorSpace.sRGB)!; id = "lab"; name = n; isLab = true
    }

    // MARK: Known profiles

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: InkProfile] = [:]

    /// The profile in `icc`, kept so documents find it by its id. nil when it isn't a CMYK one.
    @discardableResult
    public static func register(_ icc: Data) -> InkProfile? {
        guard let p = InkProfile(icc: icc) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let hit = known[p.id] { return hit }
        known[p.id] = p
        return p
    }

    static let systemURL = URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc")

    /// The CMYK profile macOS comes with: the working space until another one is picked.
    public static let generic: InkProfile = {
        let data = (try? Data(contentsOf: systemURL)) ?? (CGColorSpace(name: CGColorSpace.genericCMYK)?.copyICCData() as Data?) ?? Data()
        guard let p = register(data) else { fatalError("macOS has no CMYK profile") }
        return p
    }()

    /// The profile with this id; the generic one when it isn't known (a document whose profile is lost).
    public static func find(_ id: String) -> InkProfile {
        lock.lock(); let hit = known[id]; lock.unlock()
        return hit ?? generic
    }

    /// The CMYK profiles installed on this Mac (ColorSync's folders and Adobe's), by name.
    public static func installed(extra: [URL] = []) -> [InkProfile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = ["/System/Library/ColorSync/Profiles", "/Library/ColorSync/Profiles", "/Library/Application Support/Adobe/Color/Profiles"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } + [home.appendingPathComponent("Library/ColorSync/Profiles", isDirectory: true)] + extra
        var out = [generic]
        for f in folders {
            guard let e = FileManager.default.enumerator(at: f, includingPropertiesForKeys: nil) else { continue }
            for case let u as URL in e where ["icc", "icm"].contains(u.pathExtension.lowercased()) {
                // bytes 16…19 of a profile are its colour space
                guard let h = try? FileHandle(forReadingFrom: u) else { continue }
                let head = (try? h.read(upToCount: 20)) ?? Data()
                try? h.close()
                guard head.count == 20, head[16..<20].elementsEqual("CMYK".utf8), let d = try? Data(contentsOf: u), let p = register(d) else { continue }
                if !out.contains(where: { $0.id == p.id }) { out.append(p) }
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated(unsafe) private static var listed: [InkProfile]?
    /// The installed profiles (looked up once), and the others met since: a file picked with Load CMYK…,
    /// an opened document's.
    public static func choices() -> [InkProfile] {
        lock.lock(); let have = listed; lock.unlock()
        let own = have ?? installed()
        lock.lock(); defer { lock.unlock() }
        listed = own
        return own + known.values.filter { k in !own.contains { $0.id == k.id } }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether these inks can show a colour (Gamut Warning): how it prints looks the same.
    public func holds(_ c: RGB) -> Bool {
        if isLab { return true }
        let a = LabColor(c), b = LabColor(color(separate(c)))
        return pow(a.l - b.l, 2) + pow(a.a - b.a, 2) + pow(a.b - b.b, 2) < Self.near * Self.near
    }
    /// How far (ΔE) a printed colour may be from the one asked for before it counts as out of gamut.
    static let near = 5.0

    // MARK: Tables

    private let tableLock = NSRecursiveLock()
    private struct LookKey: Hashable { var intent: RenderingIntent, blackPoint: Bool }
    private var looks: [LookKey: (values: [Float], image: CIImage)] = [:]
    private var inks: [RenderingIntent: (values: [Float], image: CIImage, black: Double)] = [:]

    /// 33⁴ looks: x = C + 33 Y, row = M + 33 K. RGBA floats, encoded extended sRGB.
    func lookTable(_ intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> (values: [Float], image: CIImage) {
        tableLock.lock(); defer { tableLock.unlock() }
        let key = LookKey(intent: intent, blackPoint: blackPoint && intent != .absoluteColorimetric)
        if let hit = looks[key] { return hit }
        let n = Self.steps, w = n * n
        var grid = [UInt16](repeating: 0, count: w * w * 4)
        for k in 0..<n { for m in 0..<n { for y in 0..<n { for c in 0..<n {
            let i = ((k * n + m) * w + y * n + c) * 4
            for (j, v) in [c, m, y, k].enumerated() { grid[i + j] = UInt16((Double(v) * 65535 / Double(n - 1)).rounded()) }
        } } } }
        var out = Self.linear(inks: grid, w, w, cgSpace, intent.cg)
        let b = key.blackPoint ? Float(blackLight(intent)) : 0
        for i in stride(from: 0, to: out.count, by: 4) {
            for c in 0..<3 { out[i + c] = Self.encode((out[i + c] - b) / (1 - b)) }
            out[i + 3] = 1
        }
        // paper is white whatever the profile's rounding
        if intent != .absoluteColorimetric { for c in 0..<3 { out[c] = 1 } }
        let t = (values: out, image: Self.image(out, w, w))
        looks[key] = t
        return t
    }

    /// Lab → ink: x = a + n b, row = L. L 0…100, a and b −128…128. RGBA floats holding C, M, Y, K.
    func inkTable(_ intent: RenderingIntent) -> (values: [Float], image: CIImage, black: Double) {
        tableLock.lock(); defer { tableLock.unlock() }
        if let hit = inks[intent] { return hit }
        let n = Self.labSteps, w = n * n
        var grid = [UInt16](repeating: 0, count: w * n * 3)
        for l in 0..<n { for b in 0..<n { for a in 0..<n {
            let i = (l * w + b * n + a) * 3
            for (j, v) in [l, a, b].enumerated() { grid[i + j] = UInt16((Double(v) * 65535 / Double(n - 1)).rounded()) }
        } } }
        var out = Self.inks(lab: grid, w, n, cgSpace, intent)
        let white = ((n - 1) * w + (n / 2) * n + n / 2) * 4
        if intent != .absoluteColorimetric { for c in 0..<4 { out[white + c] = 0 } }
        let t = (values: out, image: Self.image(out, w, n), black: blackLight(intent))
        inks[intent] = t
        return t
    }

    private var blacks: [RenderingIntent: Double] = [:]
    /// How light the darkest ink an intent reaches is (Y, 0…1): black there and back.
    func blackLight(_ intent: RenderingIntent) -> Double {
        tableLock.lock(); defer { tableLock.unlock() }
        if let hit = blacks[intent] { return hit }
        let i = Self.inks(lab: [0, 32768, 32768], 1, 1, cgSpace, intent)
        let l = Self.linear(inks: (0..<4).map { UInt16((min(max(i[$0], 0), 1) * 65535).rounded()) }, 1, 1, cgSpace, .relativeColorimetric)
        let w = GrayProfile.weights
        let y = min(max(w[0] * Double(l[0]) + w[1] * Double(l[1]) + w[2] * Double(l[2]), 0), 0.18)     // L* 50 at most
        blacks[intent] = y
        return y
    }

    /// CMYK numbers (16-bit) through ColorSync: linear sRGB floats, outside 0…1 too.
    static func linear(inks px: [UInt16], _ w: Int, _ h: Int, _ space: CGColorSpace, _ intent: CGColorRenderingIntent) -> [Float] {
        var out = [Float](repeating: 0, count: w * h * 4)
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue)
        guard let p = CGDataProvider(data: px.withUnsafeBufferPointer { Data(buffer: $0) } as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space, bitmapInfo: info,
                                provider: p, decode: nil, shouldInterpolate: false, intent: intent) else { return out }
        out.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                    space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            c.interpolationQuality = .none; c.setBlendMode(.copy); c.setRenderingIntent(intent)
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return out
    }

    /// Lab numbers (16-bit; a and b over −128…128) through ColorSync: C, M, Y, K floats.
    static func inks(lab px: [UInt16], _ w: Int, _ h: Int, _ space: CGColorSpace, _ intent: RenderingIntent) -> [Float] {
        var out = [Float](repeating: 0, count: w * h * 4)
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue)
        guard let lab = CGColorSpace(labWhitePoint: [0.9642, 1, 0.8249], blackPoint: [0, 0, 0], range: [-128, 128, -128, 128]),
              let p = CGDataProvider(data: px.withUnsafeBufferPointer { Data(buffer: $0) } as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: w * 6, space: lab, bitmapInfo: info,
                                provider: p, decode: nil, shouldInterpolate: false, intent: intent.cg) else { return out }
        out.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16, space: space,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.floatComponents.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            c.interpolationQuality = .none; c.setBlendMode(.copy); c.setRenderingIntent(intent.cg)
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        for i in out.indices { out[i] = min(max(out[i], 0), 1) }
        return out
    }

    /// A table as Core Image reads it (row 0 of `px` at y = 0).
    private static func image(_ px: [Float], _ w: Int, _ h: Int) -> CIImage {
        var flipped = [Float](); flipped.reserveCapacity(px.count)
        for y in stride(from: h - 1, through: 0, by: -1) { flipped += px[(y * w * 4)..<((y + 1) * w * 4)] }
        return CIImage(bitmapData: flipped.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                       format: .RGBAf, colorSpace: nil)
    }

    static func encode(_ v: Float) -> Float { let a = abs(v); return (a <= 0.0031308 ? a * 12.92 : 1.055 * powf(a, 1 / 2.4) - 0.055) * (v < 0 ? -1 : 1) }
    static func decode(_ v: Double) -> Double { let a = abs(v); return (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1) }

    // MARK: One colour

    /// How inks look (encoded sRGB, outside 0…1 when sRGB can't show them), holding them.
    public func color(_ i: Ink, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> RGB {
        if isLab { return RGB(LabColor(numbers: RGB(1 - i.c, 1 - i.m, 1 - i.y)).rgb, ink: i) }
        let t = lookTable(intent, blackPoint: blackPoint).values, n = Self.steps, w = n * n
        let v = i.values.map { min(max($0, 0), 1) * Double(n - 1) }
        let b = v.map { min(Int($0), n - 2) }, f = (0..<4).map { v[$0] - Double(b[$0]) }
        var o = [0.0, 0.0, 0.0]
        for q in 0..<16 {
            var k = 1.0, at = [0, 0, 0, 0]
            for a in 0..<4 { let up = (q >> a) & 1; at[a] = b[a] + up; k *= up == 1 ? f[a] : 1 - f[a] }
            guard k > 0 else { continue }
            let j = ((at[3] * n + at[1]) * w + at[2] * n + at[0]) * 4
            for c in 0..<3 { o[c] += k * Double(t[j + c]) }
        }
        return RGB(RGB(o[0], o[1], o[2]), ink: i)
    }

    /// The inks of a colour: its own, or those the profile gives for how it looks.
    public func ink(_ c: RGB, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> Ink {
        if let own = c.ink, own.isLab == isLab { return own }
        return separate(c.plain, intent: intent, blackPoint: blackPoint)
    }

    /// The inks the profile gives for a look, whatever inks the colour holds.
    public func separate(_ c: RGB, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> Ink {
        if isLab { return Ink(lab: LabColor(c)) }
        let t = inkTable(intent), n = Self.labSteps, w = n * n, k = blackPoint && intent != .absoluteColorimetric ? t.black : 0
        func up(_ v: Double) -> Double { k > 0 ? Double(Self.encode(Float(Self.decode(v) * (1 - k) + k))) : v }
        let lab = LabColor(RGB(up(c.r), up(c.g), up(c.b)))
        let at01: [Double] = [lab.l / 100, (lab.a + 128) / 256, (lab.b + 128) / 256]
        let v: [Double] = at01.map { min(max($0, 0), 1) * Double(n - 1) }
        let b = v.map { min(Int($0), n - 2) }, f = (0..<3).map { v[$0] - Double(b[$0]) }
        var o = [0.0, 0.0, 0.0, 0.0]
        for q in 0..<8 {
            var g = 1.0, at = [0, 0, 0]
            for a in 0..<3 { let up = (q >> a) & 1; at[a] = b[a] + up; g *= up == 1 ? f[a] : 1 - f[a] }
            guard g > 0 else { continue }
            let j = (at[0] * w + at[2] * n + at[1]) * 4
            for c in 0..<4 { o[c] += g * Double(t.values[j + c]) }
        }
        // the table's rounding isn't ink
        let clean = o.map { ($0 * 1e5).rounded() / 1e5 }
        return Ink(clean[0], clean[1], clean[2], clean[3])
    }

    /// `c` as this profile's document keeps it: its inks and how they look.
    public func own(_ c: RGB, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> RGB {
        color(ink(c, intent: intent, blackPoint: blackPoint))
    }

    // MARK: Pictures

    /// The finished planes as light (linear, premultiplied).
    func look(cmy: CIImage, k: CIImage, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> CIImage {
        if isLab { return LabKernels.color("labLook").apply(extent: cmy.extent, arguments: [cmy]) ?? cmy }
        let e = cmy.extent, t = lookTable(intent, blackPoint: blackPoint).image
        return InkKernels.kernel("inkLook").apply(extent: e, roiCallback: { i, r in i == 2 ? t.extent : r }, arguments: [cmy, k, t, Double(Self.steps)]) ?? cmy
    }

    /// Light (linear, premultiplied) as one plane's numbers.
    func separate(_ light: CIImage, _ plane: InkPlane, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) -> CIImage {
        if isLab { return LabKernels.color("labNumbers").apply(extent: light.extent, arguments: [light, plane == .k ? 1.0 : 0.0]) ?? light }
        let t = inkTable(intent)
        return InkKernels.kernel("inkSeparate").apply(extent: light.extent, roiCallback: { i, r in i == 1 ? t.image.extent : r }, arguments: [
            light, t.image, Double(Self.labSteps), blackPoint && intent != .absoluteColorimetric ? t.black : 0, plane == .k ? 1.0 : 0.0]) ?? light
    }
}

extension RenderingIntent {
    var cg: CGColorRenderingIntent {
        switch self {
        case .perceptual: .perceptual
        case .saturation: .saturation
        case .relativeColorimetric: .relativeColorimetric
        case .absoluteColorimetric: .absoluteColorimetric
        }
    }
}

/// The name an ICC profile gives itself ('desc': plain text, or localised strings).
enum ICCName {
    static func read(_ d: Data) -> String? {
        let b = [UInt8](d)
        func u32(_ i: Int) -> Int { i + 4 <= b.count ? Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) : 0 }
        guard b.count > 132 else { return nil }
        for t in 0..<min(u32(128), 200) {
            let e = 132 + t * 12
            guard e + 12 <= b.count, b[e..<(e + 4)].elementsEqual("desc".utf8) else { continue }
            let at = u32(e + 4), size = u32(e + 8)
            guard at > 0, size >= 12, at + size <= b.count else { return nil }
            if b[at..<(at + 4)].elementsEqual("desc".utf8) {
                let n = min(max(u32(at + 8), 0), size - 12)
                return tidy(String(decoding: b[(at + 12)..<(at + 12 + n)], as: UTF8.self))
            }
            guard b[at..<(at + 4)].elementsEqual("mluc".utf8) else { return nil }
            var pick: String?
            for r in 0..<min(u32(at + 8), 200) {
                let q = at + 16 + r * 12
                guard q + 12 <= b.count else { break }
                let n = u32(q + 4), o = at + u32(q + 8)
                guard n > 0, o + n <= b.count, let s = String(bytes: b[o..<(o + n)], encoding: .utf16BigEndian) else { continue }
                if pick == nil || b[q..<(q + 2)].elementsEqual("en".utf8) { pick = s }
            }
            return pick.flatMap(tidy)
        }
        return nil
    }
    private static func tidy(_ s: String) -> String? {
        let t = s.filter { $0 != "\0" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

enum InkKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    static float inkDec(float c) { float a = abs(c); return sign(c) * (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)); }
    static float4 at(coreimage::sampler t, float2 p) { return t.sample(t.transform(p + 0.5)); }

    [[stitchable]] float4 inkLook(coreimage::sampler cmy, coreimage::sampler black, coreimage::sampler t, float n) {
        float4 s = cmy.sample(cmy.coord()), b = black.sample(black.coord());
        if (s.a <= 0.0) { return float4(0.0); }
        float4 i = clamp(1.0 - float4(s.rgb / s.a, b.r / max(b.a, 1e-6)), 0.0, 1.0) * (n - 1.0);
        float y0 = min(floor(i.z), n - 2.0), k0 = min(floor(i.w), n - 2.0);
        float fy = i.z - y0, fk = i.w - k0;
        float2 p = float2(i.x, i.y);
        float3 c = mix(mix(at(t, p + float2(y0 * n, k0 * n)), at(t, p + float2((y0 + 1.0) * n, k0 * n)), fy),
                       mix(at(t, p + float2(y0 * n, (k0 + 1.0) * n)), at(t, p + float2((y0 + 1.0) * n, (k0 + 1.0) * n)), fy), fk).rgb;
        return float4(float3(inkDec(c.r), inkDec(c.g), inkDec(c.b)) * s.a, s.a);
    }

    static float labF(float t) { return t > 216.0 / 24389.0 ? pow(t, 1.0 / 3.0) : (24389.0 / 27.0 * t + 16.0) / 116.0; }

    [[stitchable]] float4 inkSeparate(coreimage::sampler src, coreimage::sampler t, float n, float black, float plane) {
        float4 s = src.sample(src.coord());
        if (s.a <= 0.0) { return float4(0.0); }
        float3 c = s.rgb / s.a * (1.0 - black) + black;
        float fx = labF(dot(c, float3(0.4360747, 0.3850649, 0.1430804)) / 0.96422);
        float fy = labF(dot(c, float3(0.2225045, 0.7168786, 0.0606169)));
        float fz = labF(dot(c, float3(0.0139322, 0.0971045, 0.7141733)) / 0.82521);
        float3 v = clamp(float3((116.0 * fy - 16.0) / 100.0, (500.0 * (fx - fy) + 128.0) / 256.0, (200.0 * (fy - fz) + 128.0) / 256.0), 0.0, 1.0) * (n - 1.0);
        float b0 = min(floor(v.z), n - 2.0);
        float4 i = clamp(mix(at(t, float2(v.y + b0 * n, v.x)), at(t, float2(v.y + (b0 + 1.0) * n, v.x)), v.z - b0), 0.0, 1.0);
        float3 o = plane > 0.5 ? float3(1.0 - i.a) : 1.0 - i.rgb;
        return float4(o * s.a, s.a);
    }

    // The K plane keeps one value a pixel, whatever a filter made of its three (coloured noise).
    [[stitchable]] float4 inkOne(coreimage::sample_t s) { return float4(s.r, s.r, s.r, s.a); }
    """
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        guard let k = (try? CIKernel.kernels(withMetalString: "// photon ink kernel: \(name)\n" + source))?.first(where: { $0.name == name }) else {
            fatalError("Ink kernel \(name) failed to compile")
        }
        compiled[name] = k
        return k
    }
}
