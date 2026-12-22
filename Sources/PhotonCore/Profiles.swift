import CoreImage
import Foundation

/// The Basic panel's Profile: which base look the photo starts from, and how strongly.
public struct ProfileSetting: Codable, Equatable, Hashable, Sendable {
    /// A `ProfileLook` id ("color", "neutral", "vivid"…). Unknown ids render as Color.
    public var name: String = "color"
    /// 0…200, 100 = the look as designed (Lightroom's profile Amount).
    public var amount: Double = 100

    public init(name: String = "color", amount: Double = 100) {
        self.name = name
        self.amount = min(max(amount, 0), 200)
    }

    /// Lenient: a missing or unreadable name is Color; a number picks `Profiles.all` by index
    /// (the harness's `--set light.profile.name=3`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decodeIfPresent(String.self, forKey: .name) {
            name = s
        } else if let i = try? c.decodeIfPresent(Double.self, forKey: .name), Profiles.all.indices.contains(Int(i)) {
            name = Profiles.all[Int(i)].id
        }
        amount = min(max((try? c.decodeIfPresent(Double.self, forKey: .amount)) ?? 100, 0), 200)
    }

    public var isDefault: Bool { self == ProfileSetting() }
}

/// Lightroom's Treatment (Color / Black & White) and the B&W Mix.
public struct Treatment: Codable, Equatable, Hashable, Sendable {
    public var monochrome = false
    /// Grey-level contribution per colour band (red, orange, yellow, green, aqua, blue,
    /// purple, magenta), −100…100: + makes that colour a lighter grey, − a darker one.
    public var mix = [Double](repeating: 0, count: 8)
    public init(monochrome: Bool = false, mix: [Double] = [Double](repeating: 0, count: 8)) {
        self.monochrome = monochrome
        self.mix = Self.clean(mix)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .monochrome) {
            monochrome = b
        } else if let n = try? c.decodeIfPresent(Double.self, forKey: .monochrome) {
            monochrome = n != 0
        }
        mix = Self.clean((try? c.decodeIfPresent([Double].self, forKey: .mix)) ?? [])
    }

    static func clean(_ a: [Double]) -> [Double] {
        (a + [Double](repeating: 0, count: 8)).prefix(8).map { $0.isFinite ? min(100, max(-100, $0)) : 0 }
    }

    public var isDefault: Bool { self == Treatment() }
}

/// One of Photon's base looks. Adobe's camera-matching profiles aren't available, so these are
/// Photon's own: a tone curve, saturation, a few colour-band moves, and for Monochrome looks
/// a B&W mix (a coloured-filter character) added to the user's own.
public struct ProfileLook: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let isMonochrome: Bool
    /// −1…1: S-curve strength around mid-grey (negative = flatter).
    let contrast: Double
    /// Saturation change, −1…1 (colour looks only).
    let saturation: Double
    /// Colour-band moves at Amount 100.
    let hsl: HSLParams
    /// B&W mix offsets at Amount 100 (monochrome looks).
    let mix: [Double]

    init(_ id: String, _ name: String, _ summary: String, mono: Bool = false, contrast: Double = 0, saturation: Double = 0,
         mix: [Double] = [Double](repeating: 0, count: 8), hsl: (inout HSLParams) -> Void = { _ in }) {
        self.id = id; self.name = name; self.summary = summary; isMonochrome = mono
        self.contrast = contrast; self.saturation = saturation; self.mix = mix
        var h = HSLParams(); hsl(&h); self.hsl = h
    }

    /// True for Color, the rendering Photon has always had.
    public var isIdentity: Bool { id == Profiles.color.id }
}

public enum Profiles {
    static let color = ProfileLook("color", "Color", "Photon's standard rendering: true to the file.")

    /// Every profile, Color looks first, in the order the browser shows them.
    public static let all: [ProfileLook] = [
        color,
        ProfileLook("neutral", "Neutral", "Flat and low in contrast, a starting point for grading.",
                    contrast: -0.32, saturation: -0.10),
        ProfileLook("vivid", "Vivid", "More contrast and colour, with skin kept in check.", contrast: 0.22, saturation: 0.22) { h in
            h.saturation[ColorBand.orange.rawValue] = -10
            h.saturation[ColorBand.blue.rawValue] = 8
        },
        ProfileLook("landscape", "Landscape", "Richer greens and blues, deeper skies.", contrast: 0.15, saturation: 0.08) { h in
            h.hue[ColorBand.yellow.rawValue] = 8
            h.saturation[ColorBand.yellow.rawValue] = 10
            h.saturation[ColorBand.green.rawValue] = 20
            h.saturation[ColorBand.aqua.rawValue] = 15
            h.saturation[ColorBand.blue.rawValue] = 15
            h.luminance[ColorBand.blue.rawValue] = -12
            h.luminance[ColorBand.green.rawValue] = -4
        },
        ProfileLook("portrait", "Portrait", "Gentle contrast and softer, even skin tones.", contrast: -0.10, saturation: -0.04) { h in
            h.hue[ColorBand.red.rawValue] = 8
            h.saturation[ColorBand.red.rawValue] = -10
            h.saturation[ColorBand.orange.rawValue] = -14
            h.luminance[ColorBand.orange.rawValue] = 8
            h.saturation[ColorBand.yellow.rawValue] = -8
        },
        ProfileLook("monochrome", "Monochrome", "A clean black & white conversion.", mono: true, contrast: 0.08),
        ProfileLook("mono-contrast", "Mono High Contrast", "Deep blacks, bright whites, darker skies.", mono: true, contrast: 0.42,
                    mix: [0, 8, 4, 0, -10, -15, 0, 0]),
        ProfileLook("mono-soft", "Mono Soft", "Low contrast black & white with open shadows.", mono: true, contrast: -0.28),
        ProfileLook("mono-red", "Mono Red Filter", "Like a red filter on film: dark dramatic skies, glowing skin.", mono: true,
                    contrast: 0.15, mix: [45, 35, 15, -25, -40, -55, -30, 15]),
    ]

    public static var colorLooks: [ProfileLook] { all.filter { !$0.isMonochrome } }
    public static var monochromeLooks: [ProfileLook] { all.filter(\.isMonochrome) }

    /// The look for an id; unknown ids are Color.
    public static func look(_ id: String) -> ProfileLook { all.first { $0.id == id } ?? color }

    /// The B&W mix Auto sets: a classic starting point (skin a touch lighter, skies and foliage
    /// a touch deeper) for the user to adjust.
    public static let autoMix: [Double] = [6, 12, 6, -8, -12, -18, -6, 4]

    /// The profile stage: the look scaled by its Amount, then the black & white conversion.
    /// Color with Color treatment returns `img` itself.
    public static func apply(_ img: CIImage, _ l: LightParams) -> CIImage {
        let look = look(l.profile.name)
        let mono = l.isMonochrome
        if look.isIdentity && !mono { return img }
        let a = min(max(l.profile.amount, 0), 200) / 100
        let ext = img.extent
        var out = img
        if a > 0, !look.hsl.isDefault, !mono {
            func scaled(_ v: [Double]) -> [Double] { v.map { min(100, max(-100, $0 * a)) } }
            var h = look.hsl
            h.hue = scaled(h.hue); h.saturation = scaled(h.saturation); h.luminance = scaled(h.luminance)
            out = Detail.hsl(out, h)
        }
        if mono {
            let m = zip(l.treatment.mix, look.mix).map { min(100, max(-100, $0 + $1 * a)) / 100 }
            let args: [Any] = [out, CIVector(x: m[0], y: m[1], z: m[2], w: m[3]), CIVector(x: m[4], y: m[5], z: m[6], w: m[7])]
            out = ProfileKernels.color("bwMix").apply(extent: ext, arguments: args) ?? out
        }
        let c = min(1, max(-1, look.contrast * a)), s = mono ? 0 : min(1, max(-1, look.saturation * a))
        if c != 0 || s != 0 {
            out = WideColour.keeping(out) { ProfileKernels.color("profileTone").apply(extent: ext, arguments: [$0, c, s]) ?? $0 }
        }
        return out.cropped(to: ext)
    }
}

extension LightParams {
    /// Black & White: the Treatment switch, or a Monochrome profile.
    public var isMonochrome: Bool { treatment.monochrome || Profiles.look(profile.name).isMonochrome }

    /// Picks a profile like Lightroom's browser: Amount back to 100, and the Treatment follows
    /// (a Monochrome look is Black & White, a colour look is Color).
    public mutating func selectProfile(_ id: String) {
        let look = Profiles.look(id)
        profile = ProfileSetting(name: look.id)
        setTreatment(monochrome: look.isMonochrome)
    }

    /// The Treatment switch. Black & White moves a colour profile to Monochrome and starts the
    /// B&W mix at Auto if it was never set; Color moves a Monochrome profile back to Color.
    public mutating func setTreatment(monochrome: Bool) {
        treatment.monochrome = monochrome
        let look = Profiles.look(profile.name)
        if monochrome {
            if !look.isMonochrome { profile = ProfileSetting(name: "monochrome") }
            if treatment.mix.allSatisfy({ $0 == 0 }) { treatment.mix = Profiles.autoMix }
        } else if look.isMonochrome {
            profile = ProfileSetting()
        }
    }
}

enum ProfileKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    static float3 enc(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return pow(max(p, 0.0), float3(2.2)); }

    static float3 rgb2hsv(float3 c) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b)), d = mx - mn, h = 0.0;
        if (d > 1e-5) {
            if (mx == c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
            else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
            else h = (c.r - c.g) / d + 4.0;
            h *= 60.0;
        }
        return float3(h, mx > 1e-5 ? d / mx : 0.0, mx);
    }

    // S-curve around mid-grey (0.5 encoded ≈ 18–21% linear). c > 0 adds contrast, c < 0 flattens;
    // monotone for −1…1, and values past white are left alone.
    static float curve(float y, float c) {
        float t = clamp(y, 0.0, 1.0);
        return y + c * (t * t * (3.0 - 2.0 * t) - t);
    }

    [[stitchable]] float4 profileTone(coreimage::sample_t s, float contrast, float sat) {
        float3 p = enc(s.rgb);
        p = float3(curve(p.r, contrast), curve(p.g, contrast), curve(p.b, contrast));
        float Y = dot(p, LUM);
        p = Y + (p - Y) * (1.0 + sat);
        return float4(dec(p), s.a);
    }

    // Black & white: the pixel's luminance, made lighter or darker by its colour band's mix
    // value (−1…1), in proportion to how colourful the pixel is. Each hue blends the two
    // nearest bands smoothly, like the HSL mixer, so neighbouring colours never break apart.
    [[stitchable]] float4 bwMix(coreimage::sample_t s, float4 m0, float4 m1) {
        float Y = max(dot(s.rgb, LUM), 0.0);
        float3 hsv = rgb2hsv(clamp(enc(s.rgb), 0.0, 1.0));
        const float C[9] = { 0.0, 30.0, 60.0, 120.0, 180.0, 225.0, 270.0, 315.0, 360.0 };
        float M[8] = { m0.x, m0.y, m0.z, m0.w, m1.x, m1.y, m1.z, m1.w };
        float h = hsv.x, m = 0.0;
        for (int i = 0; i < 8; i++) {
            if (h >= C[i] && h < C[i + 1]) {
                float t = smoothstep(0.0, 1.0, (h - C[i]) / (C[i + 1] - C[i]));
                m = mix(M[i], M[(i + 1) % 8], t);
            }
        }
        float w = hsv.y * smoothstep(0.02, 0.15, hsv.y) * smoothstep(0.01, 0.06, hsv.z);
        float g = pow(Y, 1.0 / 2.2) * exp2(m * 1.2 * w);
        return float4(float3(pow(max(g, 0.0), 2.2)), s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `DetailKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon profile kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Profile kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
