import CoreGraphics
import Foundation

/// Photoshop's Content-Aware Fill settings (Edit ▸ Content-Aware Fill… workspace).
public struct ContentAwareFillSettings: Codable, Equatable, Hashable, Sendable {
    /// Where the fill may copy from: Auto (similar surroundings), Rectangular (a box around the
    /// selection) or Custom (only what the Sampling Brush paints).
    public enum Sampling: String, Codable, CaseIterable, Sendable, Identifiable {
        case auto, rectangular, custom
        public var id: String { rawValue }
        public var label: String { self == .auto ? "Auto" : self == .rectangular ? "Rectangular" : "Custom" }
    }
    /// How far copied patches may change brightness and colour to fit (Photoshop's Color Adaptation).
    public enum ColorAdaptation: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, `default`, high, veryHigh
        public var id: String { rawValue }
        public var label: String {
            switch self { case .none: "None"; case .default: "Default"; case .high: "High"; case .veryHigh: "Very High" }
        }
        /// Share of the local mean difference a patch takes on (0 = copied as it is).
        public var strength: Float {
            switch self { case .none: 0; case .default: 0.45; case .high: 0.75; case .veryHigh: 1 }
        }
    }
    /// How far copied patches may turn (Photoshop's Rotation Adaptation).
    public enum RotationAdaptation: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, low, medium, high, full
        public var id: String { rawValue }
        public var label: String { rawValue.capitalized }
        /// The extra angles tried, degrees.
        public var angles: [Float] {
            switch self {
            case .none: []
            case .low: [-10, 10]
            case .medium: [-20, -10, 10, 20]
            case .high: [-45, -30, -15, 15, 30, 45]
            case .full: [-135, -90, -45, 45, 90, 135, 180]
            }
        }
    }
    /// Where the result goes.
    public enum Output: String, Codable, CaseIterable, Sendable, Identifiable {
        case newLayer, currentLayer, duplicateLayer
        public var id: String { rawValue }
        public var label: String { self == .newLayer ? "New Layer" : self == .currentLayer ? "Current Layer" : "Duplicate Layer" }
    }

    public var sampling = Sampling.auto
    public var colorAdaptation = ColorAdaptation.default
    public var rotation = RotationAdaptation.none
    /// Let patches grow or shrink (Photoshop's Scale).
    public var scale = false
    /// Let patches flip horizontally (Photoshop's Mirror).
    public var mirror = false
    public var output = Output.newLayer
    /// Inpaint engine id: "content-aware" (built in) or another from the Remove engines (LaMa…).
    public var engine = "content-aware"

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sampling = (try? c.decodeIfPresent(Sampling.self, forKey: .sampling)) ?? .auto
        colorAdaptation = (try? c.decodeIfPresent(ColorAdaptation.self, forKey: .colorAdaptation)) ?? .default
        rotation = (try? c.decodeIfPresent(RotationAdaptation.self, forKey: .rotation)) ?? .none
        scale = (try? c.decodeIfPresent(Bool.self, forKey: .scale)) ?? false
        mirror = (try? c.decodeIfPresent(Bool.self, forKey: .mirror)) ?? false
        output = (try? c.decodeIfPresent(Output.self, forKey: .output)) ?? .newLayer
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? "content-aware"
    }

    /// The synthesis options these settings mean.
    public var synthOptions: ContentAwareSynth.Options {
        var o = ContentAwareSynth.Options()
        o.colorAdaptation = colorAdaptation.strength
        o.angles = rotation.angles
        o.scales = scale ? [0.8, 1.25] : []
        o.mirror = mirror
        // Auto favours what's near the selection; a painted or rectangular area is used evenly
        o.locality = sampling == .auto ? 1 : 0.25
        return o
    }
}

/// Patch-based synthesis for Content-Aware Fill, Patch and Content-Aware Move: the multi-scale
/// PatchMatch completion of `CAPatchMatch`, with what Photoshop's workspace adds: a sampling area
/// patches must come from, patches that may turn, scale and mirror, and colour adaptation.
public enum ContentAwareSynth {
    public struct Options: Sendable, Equatable {
        public var radius = 3                       // 7×7 patches
        /// 0…1: how much of the local mean difference a patch takes on.
        public var colorAdaptation: Float = 0.45
        /// Extra rotations (degrees) and scales tried; Mirror adds flipped copies.
        public var angles: [Float] = []
        public var scales: [Float] = []
        public var mirror = false
        /// Prefer sources near the hole (Photoshop's Auto sampling); 0 = anywhere in the area alike.
        public var locality: Float = 1
        /// Weight of local texture (sharpness) against colour when patches are compared.
        public var texture: Float = 6
        public var seed: UInt64 = 0x5EED
        public init() {}

        /// The transformed copies of the sampling area these options search.
        var variants: [CAPatchMatch.Variant] {
            var v: [CAPatchMatch.Variant] = []
            for a in angles { v.append(.init(angle: a, scale: 1, mirror: false)) }
            for s in scales { v.append(.init(angle: 0, scale: s, mirror: false)) }
            if mirror {
                v.append(.init(angle: 0, scale: 1, mirror: true))
                for a in angles.prefix(2) { v.append(.init(angle: a, scale: 1, mirror: true)) }
            }
            return v
        }
    }

    /// Fills the `hole` pixels of `img` from patches lying entirely in `sample` (both `img`-sized).
    /// `initial`, when given, is the starting guess inside the hole (Patch's content-aware mode
    /// starts from the source it was dragged to). Pixels outside the hole come back unchanged.
    public static func fill(_ img: CAImage, hole: [Bool], sample: [Bool], options o: Options = Options(),
                            initial: CAImage? = nil) -> CAImage {
        let w = img.width, h = img.height
        guard hole.contains(true) else { return img }
        var sampleOK = (0..<(w * h)).map { sample[$0] && !hole[$0] }
        if !sampleOK.contains(true) { sampleOK = hole.map { !$0 } }           // nothing painted: anything outside the hole
        guard sampleOK.contains(true) else { return img }
        var p = CAPatchMatch.Params()
        p.radius = o.radius
        p.colorAdaptation = o.colorAdaptation
        p.texture = o.texture
        p.locality = o.locality
        p.variants = o.variants
        p.seed = o.seed
        return CAPatchMatch.complete(img, hole: hole, sample: sampleOK, params: p, initial: initial)
    }

    // MARK: Sampling areas

    /// Photoshop's Auto sampling: the surroundings of the hole, a band about as wide as the hole
    /// (at least `minBand` px), inside the picture. Given the picture, parts of the band that look
    /// nothing like the hole's immediate surroundings (a car next to the tarmac being filled) are
    /// left out, as long as enough of the band stays.
    public static func autoSample(hole: [Bool], width w: Int, height h: Int, minBand: Float = 16, image: CAImage? = nil) -> [Bool] {
        guard let b = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return [Bool](repeating: true, count: w * h) }
        let band = max(minBand, Float(max(b.width, b.height)) * 0.9)
        let dist = CAMask.distance(to: hole, width: w, height: h)
        let area = (0..<(w * h)).map { !hole[$0] && dist[$0] <= band }
        guard let img = image, img.width == w, img.height == h else { return area }
        // the colour right around the hole
        let ringWidth = max(3, band * 0.15)
        var mean: (Float, Float, Float) = (0, 0, 0), n: Float = 0
        for i in 0..<(w * h) where !hole[i] && dist[i] <= ringWidth {
            mean.0 += img.rgb[i * 3]; mean.1 += img.rgb[i * 3 + 1]; mean.2 += img.rgb[i * 3 + 2]; n += 1
        }
        guard n > 0 else { return area }
        mean = (mean.0 / n, mean.1 / n, mean.2 / n)
        var v: Float = 0
        for i in 0..<(w * h) where !hole[i] && dist[i] <= ringWidth {
            let d0 = img.rgb[i * 3] - mean.0, d1 = img.rgb[i * 3 + 1] - mean.1, d2 = img.rgb[i * 3 + 2] - mean.2
            v += d0 * d0 + d1 * d1 + d2 * d2
        }
        let sd = (v / n).squareRoot()
        let limit = max(0.12, 2.5 * sd)
        // judged on a smoothed picture, so texture inside a similar area doesn't punch holes in it
        let r = max(1, Int(band * 0.05))
        let ch = (0..<3).map { c in CAMask.blur((0..<(w * h)).map { img.rgb[$0 * 3 + c] }, width: w, height: h, radius: r, passes: 1) }
        var similar = area
        for i in 0..<(w * h) where area[i] && dist[i] > ringWidth {
            let d0 = ch[0][i] - mean.0, d1 = ch[1][i] - mean.1, d2 = ch[2][i] - mean.2
            if (d0 * d0 + d1 * d1 + d2 * d2).squareRoot() > limit { similar[i] = false }
        }
        let kept = similar.filter { $0 }.count, all = area.filter { $0 }.count
        return Float(kept) >= Float(all) * 0.3 ? similar : area
    }

    /// Rectangular sampling: a box around the hole, the hole's size again on every side.
    public static func rectangularSample(hole: [Bool], width w: Int, height h: Int, minBand: Float = 16) -> [Bool] {
        guard let b = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return [Bool](repeating: true, count: w * h) }
        let pad = CGFloat(max(minBand, Float(max(b.width, b.height)) * 0.9))
        let r = b.insetBy(dx: -pad, dy: -pad)
        var out = [Bool](repeating: false, count: w * h)
        for y in max(0, Int(r.minY))..<min(h, Int(r.maxY)) { for x in max(0, Int(r.minX))..<min(w, Int(r.maxX)) where !hole[y * w + x] {
            out[y * w + x] = true
        } }
        return out
    }
}
