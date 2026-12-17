import CoreImage
import Foundation

// Photoshop's contours: a curve (input 0…1 → output 0…1) that reshapes a layer style's fall-off.
// Drop/Inner Shadow and Outer/Inner Glow run their alpha through it, Satin its ripple, Bevel &
// Emboss its lighting (Gloss Contour) and its edge profile (the Contour sub-option). Linear is
// the identity, so a style without a contour looks as it always did.

/// One point of a contour, both axes 0…1. A corner point bends sharply; others pass smoothly.
public struct ContourPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var corner: Bool
    public init(_ x: Double, _ y: Double, corner: Bool = false) { self.x = x; self.y = y; self.corner = corner }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = min(max((try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0, 0), 1)
        y = min(max((try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0, 0), 1)
        corner = (try? c.decodeIfPresent(Bool.self, forKey: .corner)) ?? false
    }
}

public struct StyleContour: Codable, Equatable, Hashable, Sendable {
    /// Photoshop's preset name ("Linear", "Cone"…), or "Custom".
    public var name: String
    /// Sorted by x, from x = 0 to x = 1.
    public var points: [ContourPoint]

    public init(_ name: String, _ points: [ContourPoint]) {
        self.name = name
        self.points = Self.normalized(points)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Custom"
        points = Self.normalized((try? c.decodeIfPresent([ContourPoint].self, forKey: .points)) ?? [])
    }

    /// Sorted, with an end point at x = 0 and x = 1 (a missing end copies its neighbour's height).
    static func normalized(_ p: [ContourPoint]) -> [ContourPoint] {
        var s = p.sorted { $0.x < $1.x }
        if s.isEmpty { return [ContourPoint(0, 0), ContourPoint(1, 1)] }
        if s[0].x > 0 { s.insert(ContourPoint(0, s[0].y), at: 0) }
        if s[s.count - 1].x < 1 { s.append(ContourPoint(1, s[s.count - 1].y)) }
        return s
    }

    public var isLinear: Bool {
        points.count == 2 && abs(points[0].y) < 1e-6 && abs(points[1].y - 1) < 1e-6
    }

    /// The curve at `x` (0…1): straight segments next to corner points, Catmull-Rom elsewhere.
    public func value(_ x: Double) -> Double {
        let p = points
        guard p.count >= 2 else { return x }
        let t = min(max(x, 0), 1)
        var i = 0
        while i < p.count - 2 && t > p[i + 1].x { i += 1 }
        let a = p[i], b = p[i + 1]
        let w = b.x - a.x
        guard w > 1e-9 else { return b.y }
        let u = (t - a.x) / w
        if a.corner || b.corner || p.count == 2 { return min(max(a.y + (b.y - a.y) * u, 0), 1) }
        // tangents from the neighbours (a corner neighbour, or none, gives the chord's slope)
        let chord = (b.y - a.y) / w
        func slope(_ j: Int) -> Double {
            guard j > 0, j < p.count - 1, !p[j].corner else { return chord }
            let dx = p[j + 1].x - p[j - 1].x
            return dx > 1e-9 ? (p[j + 1].y - p[j - 1].y) / dx : chord
        }
        let m0 = slope(i) * w, m1 = slope(i + 1) * w
        let u2 = u * u, u3 = u2 * u
        let y = (2 * u3 - 3 * u2 + 1) * a.y + (u3 - 2 * u2 + u) * m0 + (-2 * u3 + 3 * u2) * b.y + (u3 - u2) * m1
        return min(max(y, 0), 1)
    }

    /// `n` samples from 0 to 1; anti-aliased softens steps over a few samples (Photoshop's
    /// Anti-aliased checkbox).
    public func table(_ n: Int = 256, antiAlias: Bool = false) -> [Double] {
        var t = (0..<n).map { value(Double($0) / Double(n - 1)) }
        if antiAlias {
            let r = 3
            let src = t
            for i in 0..<n {
                var s = 0.0, c = 0.0
                for j in max(0, i - r)...min(n - 1, i + r) { s += src[j]; c += 1 }
                t[i] = s / c
            }
        }
        return t
    }

    // MARK: Presets (Photoshop's default contours)

    public static let linear = StyleContour("Linear", [ContourPoint(0, 0), ContourPoint(1, 1)])
    public static let cone = StyleContour("Cone", [ContourPoint(0, 0, corner: true), ContourPoint(0.5, 1, corner: true), ContourPoint(1, 0, corner: true)])
    public static let coneInverted = StyleContour("Cone - Inverted", [ContourPoint(0, 1, corner: true), ContourPoint(0.5, 0, corner: true), ContourPoint(1, 1, corner: true)])
    public static let coveDeep = StyleContour("Cove - Deep", [ContourPoint(0, 0), ContourPoint(0.5, 0.12), ContourPoint(0.8, 0.45), ContourPoint(1, 1)])
    public static let coveShallow = StyleContour("Cove - Shallow", [ContourPoint(0, 0), ContourPoint(0.5, 0.3), ContourPoint(1, 1)])
    public static let gaussian = StyleContour("Gaussian", [ContourPoint(0, 0), ContourPoint(0.25, 0.08), ContourPoint(0.5, 0.5), ContourPoint(0.75, 0.92), ContourPoint(1, 1)])
    public static let halfRound = StyleContour("Half Round", [ContourPoint(0, 0), ContourPoint(0.08, 0.4), ContourPoint(0.25, 0.66), ContourPoint(0.5, 0.87), ContourPoint(0.75, 0.97), ContourPoint(1, 1)])
    public static let ring = StyleContour("Ring", [ContourPoint(0, 0), ContourPoint(0.5, 1), ContourPoint(1, 0)])
    public static let ringDouble = StyleContour("Ring - Double", [ContourPoint(0, 0), ContourPoint(0.25, 1), ContourPoint(0.5, 0), ContourPoint(0.75, 1), ContourPoint(1, 0)])
    public static let rollingSlopeDescending = StyleContour("Rolling Slope - Descending",
        [ContourPoint(0, 1), ContourPoint(0.25, 0.82), ContourPoint(0.45, 0.82), ContourPoint(0.7, 0.4), ContourPoint(1, 0)])
    public static let roundedSteps = StyleContour("Rounded Steps",
        [ContourPoint(0, 0), ContourPoint(0.2, 0.05), ContourPoint(0.33, 0.33), ContourPoint(0.45, 0.38), ContourPoint(0.6, 0.66),
         ContourPoint(0.72, 0.7), ContourPoint(0.86, 1), ContourPoint(1, 1)])
    public static let sawtooth = StyleContour("Sawtooth 1",
        [ContourPoint(0, 0, corner: true), ContourPoint(0.5, 1, corner: true), ContourPoint(0.502, 0, corner: true), ContourPoint(1, 1, corner: true)])

    /// The Contour Picker's presets, in Photoshop's order.
    public static let presets: [StyleContour] = [linear, cone, coneInverted, coveDeep, coveShallow, gaussian, halfRound, ring, ringDouble,
                                                 rollingSlopeDescending, roundedSteps, sawtooth]

    /// A preset by name ("cone", "ring-double", "half round"…).
    public static func named(_ s: String) -> StyleContour? {
        func k(_ x: String) -> String { x.lowercased().filter { $0.isLetter || $0.isNumber } }
        let key = k(s)
        if key == "sawtooth" { return sawtooth }
        if key == "rollingslope" { return rollingSlopeDescending }
        return presets.first { k($0.name) == key }
    }

    /// The CLI's name for a preset ("cone-inverted", "half-round"…), else "custom".
    public var cliName: String {
        guard Self.presets.contains(where: { $0.name == name && $0.points == points }) else { return "custom" }
        return name.lowercased().replacingOccurrences(of: " - ", with: "-").replacingOccurrences(of: " ", with: "-")
    }
}

extension StyleContour {
    /// The curve as a 256×1 lookup image (value in every channel), for the style kernels.
    func lut(antiAlias: Bool) -> CIImage {
        let n = 256
        let t = table(n, antiAlias: antiAlias)
        var data = [Float](repeating: 1, count: n * 4)
        for i in 0..<n { let v = Float(t[i]); data[i * 4] = v; data[i * 4 + 1] = v; data[i * 4 + 2] = v; data[i * 4 + 3] = 1 }
        return CIImage(bitmapData: Data(bytes: data, count: data.count * 4), bytesPerRow: n * 16,
                       size: CGSize(width: n, height: 1), format: .RGBAf, colorSpace: nil)
    }
}
