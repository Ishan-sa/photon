import ColorSync
import CoreImage
import Foundation

/// The output space a soft proof simulates.
public enum ProofProfile: Codable, Equatable, Hashable, Sendable {
    case sRGB, displayP3, adobeRGB
    /// An ICC profile file (printer/paper profiles).
    case icc(path: String)
    /// One of the CMYK profiles documents use, by its id (Compose's Proof Setup ▸ Working CMYK).
    case cmyk(id: String)
    /// Some of a CMYK profile's plates (Working Cyan Plate … Working CMY Plates): one is a grey, as on film.
    case plates(id: String, ProofPlates)
    /// How the picture looks to someone who doesn't see red or green.
    case colorBlind(ColorBlindness)
    /// The document's own numbers on a screen of another kind (Legacy Macintosh RGB, Internet Standard RGB, Monitor RGB).
    case screen(ProofScreen)

    public var label: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        case .cmyk(let id): InkProfile.find(id).name
        case .plates(_, let p): p.label
        case .colorBlind(let c): c.label
        case .screen(let s): s.label
        case .icc(let path): ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
    }

    /// True for an ICC file, the only kind that has a paper white and ink black to simulate.
    public var isICC: Bool { if case .icc = self { true } else { false } }
}

/// View ▸ Proof Setup's plates.
public enum ProofPlates: String, Codable, CaseIterable, Sendable {
    case cyan, magenta, yellow, black, cmy
    public var label: String { self == .cmy ? "Working CMY Plates" : "Working \(rawValue.capitalized) Plate" }
    var channels: ColorChannels {
        switch self {
        case .cyan: .red
        case .magenta: .green
        case .yellow: .blue
        case .black: .black
        case .cmy: .withoutBlack
        }
    }
}

/// View ▸ Proof Setup ▸ Color Blindness.
public enum ColorBlindness: String, Codable, CaseIterable, Sendable {
    case protanopia, deuteranopia
    public var label: String { "Color Blindness - \(self == .protanopia ? "Protanopia" : "Deuteranopia")-type" }
    /// Viénot, Brettel and Mollon (1999), for linear sRGB: rows of what red, green and blue become.
    var rows: [(Double, Double, Double)] {
        switch self {
        case .protanopia: [(0.11238, 0.88762, 0), (0.11238, 0.88762, 0), (0.00401, -0.00401, 1)]
        case .deuteranopia: [(0.29275, 0.70725, 0), (0.29275, 0.70725, 0), (-0.02234, 0.02234, 1)]
        }
    }
}

/// View ▸ Proof Setup's screens: the document's numbers, shown as that screen would show them.
public enum ProofScreen: String, Codable, CaseIterable, Sendable {
    case legacyMac, internet, monitor
    public var label: String {
        switch self {
        case .legacyMac: "Legacy Macintosh RGB (Gamma 1.8)"
        case .internet: "Internet Standard RGB (sRGB)"
        case .monitor: "Monitor RGB"
        }
    }
    var space: CGColorSpace {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        switch self {
        case .internet: return srgb
        case .monitor: return CGDisplayCopyColorSpace(CGMainDisplayID())
        case .legacyMac:                                    // sRGB's colours with the old Mac's curve
            return CGColorSpace(calibratedRGBWhitePoint: [0.9505, 1, 1.089], blackPoint: [0, 0, 0], gamma: [1.8, 1.8, 1.8],
                                matrix: [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]) ?? srgb
        }
    }
}

public enum ProofIntent: String, Codable, CaseIterable, Sendable {
    case perceptual, relative

    public var label: String { self == .perceptual ? "Perceptual" : "Relative" }
}

/// Soft proofing state (a view setting, not saved with the photo).
public struct SoftProofSettings: Equatable, Hashable, Sendable {
    public var profile: ProofProfile = .sRGB
    public var intent: ProofIntent = .relative
    /// Simulate paper white and ink black (printer profiles).
    public var simulatePaper = false
    /// Mark colours the profile can't reproduce.
    public var gamutWarning = false
    /// Gamut Warning without the proof's colours (CMYK proofs).
    public var warnsOnly = false
    /// The document's colour space, whose numbers the proof's screens show.
    public var numbers: DocColorSpace = .sRGB
    public init() {}
}

/// An ICC profile found on disk, for the profile menu.
public struct ICCProfileInfo: Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var path: String
    /// The ICC device class, e.g. "prtr" (output), "mntr" (display).
    public var deviceClass: String
    /// The ICC data colour space, e.g. "CMYK", "RGB ".
    public var colorSpace: String
    public var id: String { path }
}

/// Soft proofing, like Lightroom's: shows on screen how the photo will look once it's converted
/// to an output profile. It runs on the finished preview, which is linear light in Core Image's
/// working space (extended linear sRGB), and returns an image in that same space.
///
/// - **sRGB / Display P3 / Adobe RGB** are matrix profiles, so the conversion is exact: a 3×3
///   matrix into the profile's linear RGB, where a colour it can hold has every channel in 0…1.
///   *Relative* clips each channel there (what an export to that space does). *Perceptual* first
///   runs a smooth gamut compression (the ACES 1.3 reference gamut compression curve, applied in
///   the destination's RGB): saturation that would land past the gamut edge is rolled off so
///   the most saturated colours a Rec. 2020 image can hold just reach the edge, and colours
///   already near the edge give up a little saturation to make room. That's an approximation:
///   a matrix ICC profile has no perceptual table, and ColorSync's own perceptual conversion to
///   these spaces is plain clipping, the same as relative.
/// - **ICC files** (printer and paper profiles, RGB or CMYK) go through ColorSync, which uses the
///   profile's own tables for both intents. ColorSync runs once per profile, intent and paper
///   setting on a 33³ grid of colours; Core Image applies the result as a colour cube. Black point
///   compensation is done here (Adobe-style, scaling linear light so source black meets the ink
///   black) because ColorSync's own BPC gives a colour cast with some v2 profiles.
///   *Simulate Paper & Ink* converts back with absolute colorimetric intent and no black point
///   compensation, so the screen shows the paper's white (the profile's media white) and the ink's
///   black. Off, the paper maps to screen white and ink black to screen black.
/// - **Gamut warning** paints colours the profile can't reproduce in solid magenta
///   (`warningColor`). For matrix profiles a colour is out of gamut when a channel would go below
///   zero, i.e. its hue and saturation lie outside the primaries (too-bright highlights are the
///   clipping overlay's job, not this). For ICC profiles it's flagged when a relative colorimetric
///   round trip through the profile moves it by more than ΔE 4, the same check ColorSync's
///   gamut tag approximates. Magenta because Lightroom's red disappears into the red flowers and
///   sunsets that are usually the colours out of gamut.
public enum SoftProof {
    /// The gamut warning colour, sRGB 0…1 (a vivid magenta).
    public static let warningColor = (r: 1.0, g: 0.0, b: 0.85)

    public static func apply(_ img: CIImage, _ s: SoftProofSettings) -> CIImage {
        let ext = img.extent
        guard !ext.isEmpty, !ext.isInfinite else { return img }
        let w = warningColor
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let warn = CIVector(x: lin(w.r), y: lin(w.g), z: lin(w.b))
        let out: CIImage?
        switch s.profile {
        case .sRGB, .displayP3, .adobeRGB:
            let space = s.profile == .sRGB ? Gamut.srgb : s.profile == .displayP3 ? Gamut.p3 : Gamut.adobe
            let conv = MatrixProof.conversion(space)
            out = SoftProofKernels.color("proofMatrix").apply(extent: ext, arguments: [
                img, conv.to[0], conv.to[1], conv.to[2], conv.back[0], conv.back[1], conv.back[2],
                conv.limits, s.intent == .perceptual ? 1.0 : 0.0, s.gamutWarning ? 1.0 : 0.0, warn])
        case .cmyk(let id):
            let p = InkProfile.find(id)
            let printed = InkPicture(light: img, profile: p, intent: s.intent == .perceptual ? .perceptual : .relativeColorimetric).look
            guard s.gamutWarning else { return printed.cropped(to: ext) }
            // Gamut Warning alone marks the picture; with Proof Colors it marks the proof
            out = SoftProofKernels.color("proofGamut").apply(extent: ext, arguments: [img, InkPicture(light: img, profile: p).look, s.warnsOnly ? img : printed, warn, InkProfile.near])
        case .plates(let id, let plates):
            let ink = img.ink(as: InkProfile.find(id))
            return ink.profile.isLab ? img : DocumentChannels.plates(plates.channels, ink, ext).cropped(to: ext)
        case .colorBlind(let c):
            let r = c.rows.map { CIVector(x: $0.0, y: $0.1, z: $0.2, w: 0) }
            // light past white is let go first, as a screen does
            out = img.applyingFilter("CIColorClamp").applyingFilter("CIColorMatrix", parameters: ["inputRVector": r[0], "inputGVector": r[1], "inputBVector": r[2]])
        case .screen(let screen):
            guard s.numbers.ink == nil, let n = img.matchedFromWorkingSpace(to: s.numbers.cgSpace) else { return img }
            out = n.matchedToWorkingSpace(from: screen.space)
        case .icc(let path):
            guard let cube = ICCProof.cube(path: path, intent: s.intent, paper: s.simulatePaper) else { return img }
            let m = MatrixProof.lut
            guard let encoded = SoftProofKernels.color("proofEncode").apply(extent: ext, arguments: [img, m.to[0], m.to[1], m.to[2]])
            else { return img }
            let proofed = Self.cube(encoded, cube.dim, cube.data)
            var flags = proofed
            if s.gamutWarning, let f = ICCProof.flags(path: path) { flags = Self.cube(encoded, f.dim, f.data) }
            out = SoftProofKernels.color("proofDecode").apply(extent: ext, arguments: [
                proofed, flags, img, m.back[0], m.back[1], m.back[2], s.gamutWarning ? 1.0 : 0.0, warn])
        }
        return out?.cropped(to: ext) ?? img
    }

    /// True if `path` is an ICC profile soft proofing can use.
    public static func canLoad(_ path: String) -> Bool { ICCProof.profile(path) != nil }

    /// Output (printer) ICC profiles in the standard ColorSync folders, sorted by name.
    public static func outputProfiles(in folders: [URL] = profileFolders) -> [ICCProfileInfo] {
        var found: [String: ICCProfileInfo] = [:]
        let fm = FileManager.default
        for folder in folders {
            guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e {
                guard ["icc", "icm"].contains(url.pathExtension.lowercased()), let info = profileInfo(url.path),
                      info.deviceClass == "prtr" else { continue }
                found[url.resolvingSymlinksInPath().path] = info
            }
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static var profileFolders: [URL] {
        ["/System/Library/ColorSync/Profiles", "/Library/ColorSync/Profiles",
         (NSHomeDirectory() as NSString).appendingPathComponent("Library/ColorSync/Profiles")].map { URL(fileURLWithPath: $0) }
    }

    /// The ICC header's device class and colour space, plus the profile's description, or nil
    /// if `path` isn't a readable ICC profile.
    public static func profileInfo(_ path: String) -> ICCProfileInfo? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let d = try? fh.read(upToCount: 128), let h = ICCProof.header(d) else { return nil }
        let cls = h.deviceClass, space = h.colorSpace
        var name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if let p = ColorSyncProfileCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)?.takeRetainedValue(),
           let d = ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String?, !d.isEmpty {
            name = d
        }
        return ICCProfileInfo(name: name, path: path, deviceClass: cls, colorSpace: space)
    }

    private static func cube(_ img: CIImage, _ dim: Int, _ data: Data) -> CIImage {
        img.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": dim, "inputCubeData": data])
    }
}

// MARK: - Matrix profiles

/// RGB primaries and white (CIE xy).
struct Gamut: Sendable {
    var r: (Double, Double), g: (Double, Double), b: (Double, Double), w: (Double, Double) = (0.3127, 0.3290)

    static let srgb = Gamut(r: (0.64, 0.33), g: (0.30, 0.60), b: (0.15, 0.06))
    static let p3 = Gamut(r: (0.680, 0.320), g: (0.265, 0.690), b: (0.150, 0.060))
    static let adobe = Gamut(r: (0.64, 0.33), g: (0.21, 0.71), b: (0.15, 0.06))
    static let rec2020 = Gamut(r: (0.708, 0.292), g: (0.170, 0.797), b: (0.131, 0.046))

    /// Linear RGB → XYZ (row-major).
    var toXYZ: Matrix3 {
        func xyz(_ p: (Double, Double)) -> [Double] { [p.0 / p.1, 1, (1 - p.0 - p.1) / p.1] }
        let cr = xyz(r), cg = xyz(g), cb = xyz(b), cw = xyz(w)
        let p = Matrix3([cr[0], cg[0], cb[0], cr[1], cg[1], cb[1], cr[2], cg[2], cb[2]])
        let s = p.inverse().proofApply(cw)
        return Matrix3([cr[0] * s[0], cg[0] * s[1], cb[0] * s[2],
                        cr[1] * s[0], cg[1] * s[1], cb[1] * s[2],
                        cr[2] * s[0], cg[2] * s[1], cb[2] * s[2]])
    }
}

fileprivate extension Matrix3 {
    func proofApply(_ v: [Double]) -> [Double] {
        (0..<3).map { m[$0 * 3] * v[0] + m[$0 * 3 + 1] * v[1] + m[$0 * 3 + 2] * v[2] }
    }
    var proofRows: [CIVector] { (0..<3).map { CIVector(x: m[$0 * 3], y: m[$0 * 3 + 1], z: m[$0 * 3 + 2]) } }
}

enum MatrixProof {
    struct Conversion { var to: [CIVector]; var back: [CIVector]; var limits: CIVector; var matrix: Matrix3 }

    /// Working space (linear Rec. 709 / sRGB) ↔ `g`'s linear RGB, plus the perceptual compression
    /// limits: per channel, how far past the gamut edge the most saturated Rec. 2020 colours land.
    static func conversion(_ g: Gamut) -> Conversion {
        let to = g.toXYZ.inverse() * Gamut.srgb.toXYZ
        let wide = g.toXYZ.inverse() * Gamut.rec2020.toXYZ
        var lim = [1.05, 1.05, 1.05]
        for c in [[1.0, 0, 0], [0, 1, 0], [0, 0, 1], [1, 1, 0], [0, 1, 1], [1, 0, 1]] {
            let d = wide.proofApply(c), ach = d.max()!
            for i in 0..<3 { lim[i] = max(lim[i], (ach - d[i]) / ach + 0.02) }
        }
        return Conversion(to: to.proofRows, back: to.inverse().proofRows, limits: CIVector(x: lim[0], y: lim[1], z: lim[2]), matrix: to)
    }

    /// Working space ↔ linear Rec. 2020, the colour cube's space for ICC profiles.
    static let lut = conversion(.rec2020)
}

// MARK: - ICC profiles (ColorSync)

enum ICCProof {
    static let dim = 33
    struct Cube { var dim: Int; var data: Data }

    nonisolated(unsafe) private static var profiles: [String: Loaded?] = [:]
    nonisolated(unsafe) private static var cubes: [String: Cube?] = [:]
    private static let lock = NSLock()

    /// Linear Rec. 2020, as an ICC profile for ColorSync.
    nonisolated(unsafe) static let linear2020: ColorSyncProfile = {
        let data = CGColorSpace(name: CGColorSpace.linearITUR_2020)!.copyICCData()!
        return ColorSyncProfileCreate(data, nil)!.takeRetainedValue()
    }()

    struct Loaded { var profile: ColorSyncProfile; var channels: Int }

    static func profile(_ path: String) -> Loaded? {
        lock.lock(); defer { lock.unlock() }
        if let p = profiles[path] { return p }
        profiles[path] = load(path)
        return profiles[path]!
    }

    private static func load(_ path: String) -> Loaded? {
        guard let data = FileManager.default.contents(atPath: path), let h = header(data),
              // abstract, device link and named-colour profiles, and Lab/XYZ "spaces", aren't outputs
              !["abst", "link", "nmcl"].contains(h.deviceClass), !["Lab ", "XYZ "].contains(h.colorSpace),
              let p = ColorSyncProfileCreate(data as CFData, nil)?.takeRetainedValue(),
              transform(linear2020, p, intent: kColorSyncRenderingIntentRelative) != nil else { return nil }
        let nc: Int
        switch h.colorSpace {
        case "GRAY": nc = 1
        case "CMYK": nc = 4
        case let s where s.hasSuffix("CLR"): nc = Int(String(s.first!), radix: 16) ?? 3   // "2CLR"…"FCLR"
        default: nc = CGColorSpace(iccData: data as CFData)?.numberOfComponents ?? 3
        }
        return Loaded(profile: p, channels: nc)
    }

    /// The ICC header's device class and data colour space (big-endian four-character codes).
    static func header(_ d: Data) -> (deviceClass: String, colorSpace: String)? {
        guard d.count >= 128, String(data: d.subdata(in: 36..<40), encoding: .ascii) == "acsp" else { return nil }
        return (String(data: d.subdata(in: 12..<16), encoding: .ascii) ?? "", String(data: d.subdata(in: 16..<20), encoding: .ascii) ?? "")
    }

    /// The proof as a colour cube over gamma-2.2 linear-Rec.-2020 values, in and out.
    static func cube(path: String, intent: ProofIntent, paper: Bool) -> Cube? {
        cached("\(path)|\(intent.rawValue)|\(paper)") {
            guard let p = profile(path) else { return nil }
            return build(p.profile, channels: p.channels, intent: intent, paper: paper, flags: false)
        }
    }

    /// A cube that's 1 where the profile can't reproduce the colour and 0 where it can.
    static func flags(path: String) -> Cube? {
        cached("\(path)|flags") {
            guard let p = profile(path) else { return nil }
            return build(p.profile, channels: p.channels, intent: .relative, paper: false, flags: true)
        }
    }

    private static func cached(_ key: String, _ make: () -> Cube?) -> Cube? {
        lock.lock()
        if let c = cubes[key] { lock.unlock(); return c }
        lock.unlock()
        let c = make()
        lock.lock(); cubes[key] = c; lock.unlock()
        return c
    }

    private static func key(_ u: Unmanaged<CFString>?) -> String { u!.takeUnretainedValue() as String }

    static func transform(_ a: ColorSyncProfile, _ b: ColorSyncProfile, intent: Unmanaged<CFString>?) -> ColorSyncTransform? {
        // ColorSync's own black point compensation is left off: it tints some v2 printer profiles.
        let i = key(intent)
        let steps: [[String: Any]] = [
            [key(kColorSyncProfile): a, key(kColorSyncRenderingIntent): i,
             key(kColorSyncTransformTag): key(kColorSyncTransformDeviceToPCS), key(kColorSyncBlackPointCompensation): false],
            [key(kColorSyncProfile): b, key(kColorSyncRenderingIntent): i,
             key(kColorSyncTransformTag): key(kColorSyncTransformPCSToDevice), key(kColorSyncBlackPointCompensation): false],
        ]
        return ColorSyncTransformCreate(steps as CFArray, nil)?.takeRetainedValue()
    }

    /// Converts packed float pixels from `nIn` to `nOut` channels.
    private static func run(_ t: ColorSyncTransform, _ src: [Float], nIn: Int, nOut: Int) -> [Float]? {
        let count = src.count / nIn
        var dst = [Float](repeating: 0, count: count * nOut)
        let layout = ColorSyncDataLayout(CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let ok = src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                ColorSyncTransformConvert(t, count, 1, d.baseAddress!, kColorSync32BitFloat, layout, count * nOut * 4,
                                          s.baseAddress!, kColorSync32BitFloat, layout, count * nIn * 4, nil)
            }
        }
        return ok ? dst : nil
    }

    /// Device colour → linear Rec. 2020 → device colour → back, on a `dim`³ grid.
    private static func build(_ p: ColorSyncProfile, channels nc: Int, intent: ProofIntent, paper: Bool, flags: Bool) -> Cube? {
        let n = dim
        let rel = kColorSyncRenderingIntentRelative
        guard let fwdRel = transform(linear2020, p, intent: rel), let backRel = transform(p, linear2020, intent: rel)
        else { return nil }

        // Ink black, in linear light relative to paper white: where pure black comes back.
        var yb: Float = 0
        if let d = run(fwdRel, [0, 0, 0], nIn: 3, nOut: nc), let b = run(backRel, d, nIn: nc, nOut: 3) {
            yb = min(0.5, max(0, 0.2627 * b[0] + 0.6780 * b[1] + 0.0593 * b[2]))
        }

        var grid = [Float](repeating: 0, count: n * n * n * 3)
        for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
            let i = ((bi * n + gi) * n + ri) * 3
            grid[i] = pow(Float(ri) / Float(n - 1), 2.2)
            grid[i + 1] = pow(Float(gi) / Float(n - 1), 2.2)
            grid[i + 2] = pow(Float(bi) / Float(n - 1), 2.2)
        } } }
        // Black point compensation into the profile (relative only; perceptual tables already do it).
        let input = intent == .relative || flags ? grid.map { yb + $0 * (1 - yb) } : grid

        let fwd = intent == .perceptual ? transform(linear2020, p, intent: kColorSyncRenderingIntentPerceptual) : fwdRel
        let back = paper ? transform(p, linear2020, intent: kColorSyncRenderingIntentAbsolute) : backRel
        guard let fwd, let back, let device = run(fwd, input, nIn: 3, nOut: nc),
              var out = run(back, device, nIn: nc, nOut: 3) else { return nil }
        // … and back out to the screen: ink black → screen black, unless simulating the ink.
        if !paper, yb > 0 { out = out.map { ($0 - yb) / (1 - yb) } }

        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for i in 0..<(n * n * n) {
            if flags {
                let f: Float = deltaE(Array(input[i * 3..<i * 3 + 3]), Array(out[i * 3..<i * 3 + 3])) > 4 ? 1 : 0
                cube[i * 4] = f; cube[i * 4 + 1] = f; cube[i * 4 + 2] = f
            } else {
                for c in 0..<3 { cube[i * 4 + c] = pow(min(1, max(0, out[i * 3 + c])), 1 / 2.2) }
            }
        }
        return Cube(dim: n, data: cube.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    /// CIE76 ΔE between two linear Rec. 2020 colours.
    static func deltaE(_ a: [Float], _ b: [Float]) -> Float {
        let la = lab(a), lb = lab(b)
        return ((la[0] - lb[0]) * (la[0] - lb[0]) + (la[1] - lb[1]) * (la[1] - lb[1]) + (la[2] - lb[2]) * (la[2] - lb[2])).squareRoot()
    }

    private static let toXYZ = Gamut.rec2020.toXYZ

    static func lab(_ c: [Float]) -> [Float] {
        let xyz = toXYZ.proofApply(c.map(Double.init))
        let wn = [0.95047, 1.0, 1.08883]
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(xyz[0] / wn[0]), fy = f(xyz[1] / wn[1]), fz = f(xyz[2] / wn[2])
        return [Float(116 * fy - 16), Float(500 * (fx - fy)), Float(200 * (fy - fz))]
    }
}

// MARK: - Kernels

enum SoftProofKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float3 mul3(float3 r0, float3 r1, float3 r2, float3 v) { return float3(dot(r0, v), dot(r1, v), dot(r2, v)); }

    // The ACES 1.3 reference gamut compression curve: distances (how far a channel sits below the
    // brightest one, relative to it; past 1 the channel is negative) above `thr` roll off so `lim`
    // lands exactly on the gamut edge (1).
    static float compressDistance(float d, float lim) {
        const float thr = 0.8, p = 1.2;
        if (d <= thr) return d;
        float s = (lim - thr) / pow(pow((1.0 - thr) / (lim - thr), -p) - 1.0, 1.0 / p);
        float x = (d - thr) / s;
        return thr + s * x / pow(1.0 + pow(x, p), 1.0 / p);
    }

    // sRGB / Display P3 / Adobe RGB: into the profile's linear RGB, compress (perceptual), clip, back.
    [[stitchable]] float4 proofMatrix(coreimage::sample_t s, float3 a0, float3 a1, float3 a2,
                                      float3 b0, float3 b1, float3 b2, float3 lim,
                                      float perceptual, float warn, float3 warnColor) {
        float3 d = mul3(a0, a1, a2, s.rgb);
        float mx = max(d.r, max(d.g, d.b)), mn = min(d.r, min(d.g, d.b));
        // a channel the profile would have to make negative: hue/saturation outside its primaries
        bool outside = mn < -max(0.0005, 0.01 * mx);
        if (perceptual > 0.5 && mx > 1e-6) {
            float3 dist = (mx - d) / mx;
            dist = float3(compressDistance(dist.r, lim.r), compressDistance(dist.g, lim.g), compressDistance(dist.b, lim.b));
            d = mx - dist * mx;
        }
        float3 o = mul3(b0, b1, b2, clamp(d, 0.0, 1.0));
        if (warn > 0.5 && outside) o = warnColor;
        return float4(o, s.a);
    }

    static float3 proofLab(float3 lin) {
        // linear ProPhoto (the working space) to Lab, D50
        float3 xyz = float3(dot(lin, float3(0.7976749, 0.1351917, 0.0313534)), dot(lin, float3(0.2880402, 0.7118741, 0.0000857)), 0.8252100 * lin.b);
        float3 t = max(xyz / float3(0.9642, 1.0, 0.8249), 0.0);
        float3 f = select(t * 7.787 + 16.0 / 116.0, pow(t, float3(1.0 / 3.0)), t > 0.008856);
        return float3(116.0 * f.y - 16.0, 500.0 * (f.x - f.y), 200.0 * (f.y - f.z));
    }

    // CMYK: where the inks can't come nearer than `near` to a colour, the warning; elsewhere `shown`.
    [[stitchable]] float4 proofGamut(coreimage::sample_t s, coreimage::sample_t inked, coreimage::sample_t shown, float3 warnColor, float near) {
        if (s.a <= 0.0) { return shown; }
        bool outside = distance(proofLab(s.rgb / s.a), proofLab(inked.rgb / max(inked.a, 1e-6))) > near;
        return outside ? float4(warnColor * shown.a, shown.a) : float4(shown);
    }

    // ICC: working space → gamma-2.2 linear Rec. 2020 in 0…1, the colour cube's input.
    [[stitchable]] float4 proofEncode(coreimage::sample_t s, float3 a0, float3 a1, float3 a2) {
        float3 d = clamp(mul3(a0, a1, a2, s.rgb), 0.0, 1.0);
        return float4(pow(d, float3(1.0 / 2.2)), 1.0);
    }

    // ICC: the cube's output back to the working space, with the gamut warning from the flag cube.
    [[stitchable]] float4 proofDecode(coreimage::sample_t p, coreimage::sample_t f, coreimage::sample_t s,
                                      float3 b0, float3 b1, float3 b2, float warn, float3 warnColor) {
        float3 o = mul3(b0, b1, b2, pow(max(p.rgb, 0.0), float3(2.2)));
        if (warn > 0.5 && f.r > 0.5) o = warnColor;
        return float4(o, s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `DetailKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon soft proof kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("soft proof kernel \(name) missing") }
            compiled[name] = k
            return k
        } catch {
            fatalError("soft proof kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
