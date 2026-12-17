import Foundation

// Photoshop's Gradient Editor model on `GradientFill`: colour stops with a midpoint between each
// pair, and opacity stops at their own locations with their own midpoints. A midpoint m (0…1 of
// the way across a segment) is where the two ends mix 50/50; the blend follows u^(ln ½ / ln m),
// so m = 0.5 is a straight blend, as before midpoints existed.

extension GradientFill {
    /// The colour stops sorted by location.
    public var sortedStops: [GradientStop] { stops.sorted { $0.location < $1.location } }

    /// The midpoint of colour segment `i` (between sorted stops i and i + 1).
    public func midpoint(_ i: Int) -> Double { i >= 0 && i < midpoints.count ? Self.clampMid(midpoints[i]) : 0.5 }

    static func clampMid(_ m: Double) -> Double { m.isFinite ? min(max(m, 0.05), 0.95) : 0.5 }

    /// u (0…1 across a segment) bent so that u = m comes out as ½.
    static func bend(_ u: Double, _ m: Double) -> Double {
        let mm = clampMid(m)
        if abs(mm - 0.5) < 1e-6 { return u }
        return pow(min(max(u, 0), 1), log(0.5) / log(mm))
    }

    /// The colour at t (0…1), honouring the midpoints. Colours mix in the document's numbers.
    public func color(at t: Double) -> RGB {
        let s = sortedStops
        guard let first = s.first, let last = s.last else { return .black }
        if t <= first.location { return first.color }
        if t >= last.location { return last.color }
        for i in 0..<(s.count - 1) where t <= s[i + 1].location {
            let a = s[i], b = s[i + 1]
            let u = Self.bend((t - a.location) / max(b.location - a.location, 1e-9), midpoint(i))
            return RGB(a.color.r + (b.color.r - a.color.r) * u, a.color.g + (b.color.g - a.color.g) * u, a.color.b + (b.color.b - a.color.b) * u)
        }
        return last.color
    }

    /// The opacity stops in use: the explicit ones, else one per colour stop from `opacities`.
    public var effectiveOpacityStops: [GradientOpacityStop] {
        if !opacityStops.isEmpty { return opacityStops.sorted { $0.location < $1.location } }
        return stops.enumerated().map { i, s in GradientOpacityStop(s.location, i < opacities.count ? opacities[i] : 1) }
            .sorted { $0.location < $1.location }
    }

    /// The opacity at t (0…1).
    public func opacity(at t: Double) -> Double {
        let s = effectiveOpacityStops
        guard let first = s.first, let last = s.last else { return 1 }
        if t <= first.location { return first.opacity }
        if t >= last.location { return last.opacity }
        for i in 0..<(s.count - 1) where t <= s[i + 1].location {
            let a = s[i], b = s[i + 1]
            let u = Self.bend((t - a.location) / max(b.location - a.location, 1e-9), a.midpoint)
            return a.opacity + (b.opacity - a.opacity) * u
        }
        return last.opacity
    }

    /// True when every opacity is 1 (no transparency anywhere along it).
    public var isOpaque: Bool { effectiveOpacityStops.allSatisfy { $0.opacity >= 1 } }

    // MARK: Editing

    /// Moves the opacities into explicit opacity stops (the editor edits those).
    public mutating func detachOpacityStops() {
        if opacityStops.isEmpty { opacityStops = effectiveOpacityStops }
    }

    /// Sorts the colour stops by location, keeping each midpoint with its segment.
    public mutating func sortStops() {
        let order = stops.indices.sorted { stops[$0].location < stops[$1].location }
        guard order != Array(stops.indices) else { return }
        let ops = opacityStops.isEmpty ? effectiveOpacityStops : opacityStops
        stops = order.map { stops[$0] }
        opacityStops = ops
        opacities = []
    }

    /// A new colour stop at t with the gradient's colour there (Photoshop: click under the bar).
    @discardableResult
    public mutating func addColorStop(at t: Double) -> Int {
        detachOpacityStops()
        let c = color(at: t)
        stops.append(GradientStop(min(max(t, 0), 1), c))
        sortStops()
        while midpoints.count < stops.count - 1 { midpoints.append(0.5) }
        midpoints = Array(midpoints.prefix(max(stops.count - 1, 0)))
        return stops.firstIndex { abs($0.location - t) < 1e-9 && $0.color == c } ?? 0
    }

    /// A new opacity stop at t (Photoshop: click above the bar).
    @discardableResult
    public mutating func addOpacityStop(at t: Double) -> Int {
        detachOpacityStops()
        let o = opacity(at: t)
        opacityStops.append(GradientOpacityStop(min(max(t, 0), 1), o))
        opacityStops.sort { $0.location < $1.location }
        return opacityStops.firstIndex { abs($0.location - t) < 1e-9 } ?? 0
    }

    public mutating func removeColorStop(_ i: Int) {
        guard stops.count > 2, stops.indices.contains(i) else { return }
        detachOpacityStops()
        stops.remove(at: i)
        if !midpoints.isEmpty { midpoints.remove(at: min(i, midpoints.count - 1)) }
    }

    public mutating func removeOpacityStop(_ i: Int) {
        detachOpacityStops()
        guard opacityStops.count > 2, opacityStops.indices.contains(i) else { return }
        opacityStops.remove(at: i)
    }

    public mutating func setMidpoint(_ i: Int, _ m: Double) {
        while midpoints.count < max(stops.count - 1, 0) { midpoints.append(0.5) }
        guard midpoints.indices.contains(i) else { return }
        midpoints[i] = Self.clampMid(m)
    }
}

// MARK: - Presets

/// A named gradient for the Gradient Editor's Presets (built-ins, plus the user's saved ones in
/// Application Support/Photon/Gradients.json).
public struct GradientPreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var gradient: GradientFill
    public init(_ name: String, _ gradient: GradientFill) { self.name = name; self.gradient = gradient }

    static func make(_ name: String, _ stops: [(Double, RGB)], opacities: [GradientOpacityStop] = []) -> GradientPreset {
        var g = GradientFill()
        g.stops = stops.map { GradientStop($0.0, $0.1) }
        g.opacityStops = opacities
        return GradientPreset(name, g)
    }

    /// Photoshop's basic and classic presets (the colour ones from its Basics / Legacy sets).
    public static func builtIn(foreground fg: RGB = .black, background bg: RGB = .white) -> [GradientPreset] {
        [
            make("Foreground to Background", [(0, fg), (1, bg)]),
            make("Foreground to Transparent", [(0, fg), (1, fg)], opacities: [GradientOpacityStop(0, 1), GradientOpacityStop(1, 0)]),
            make("Black, White", [(0, .black), (1, .white)]),
            make("Violet, Orange", [(0, RGB(0.16, 0.04, 0.55)), (1, RGB(1, 0.43, 0))]),
            make("Blue, Red, Yellow", [(0, RGB(0.04, 0, 0.72)), (0.5, RGB(1, 0, 0)), (1, RGB(1, 0.98, 0))]),
            make("Blue, Yellow, Blue", [(0, RGB(0.04, 0, 0.72)), (0.5, RGB(1, 0.98, 0)), (1, RGB(0.04, 0, 0.72))]),
            make("Orange, Yellow, Orange", [(0, RGB(1, 0.43, 0)), (0.5, RGB(1, 0.98, 0)), (1, RGB(1, 0.43, 0))]),
            make("Violet, Green, Orange", [(0, RGB(0.44, 0.08, 0.55)), (0.5, RGB(0, 0.6, 0.27)), (1, RGB(1, 0.43, 0))]),
            make("Yellow, Violet, Orange, Blue", [(0, RGB(1, 0.98, 0)), (0.33, RGB(0.44, 0.08, 0.55)), (0.66, RGB(1, 0.43, 0)), (1, RGB(0.04, 0, 0.72))]),
            make("Copper", [(0, RGB(0.59, 0.27, 0.13)), (0.33, RGB(0.95, 0.67, 0.5)), (0.66, RGB(0.46, 0.2, 0.09)), (1, RGB(0.93, 0.7, 0.55))]),
            make("Chrome", [(0, RGB(0.16, 0.36, 0.6)), (0.48, RGB(1, 1, 1)), (0.5, RGB(0.33, 0.24, 0.12)), (0.6, RGB(0.6, 0.48, 0.33)), (1, RGB(1, 1, 1))]),
            make("Spectrum", [(0, RGB(1, 0, 0)), (0.17, RGB(1, 1, 0)), (0.33, RGB(0, 1, 0)), (0.5, RGB(0, 1, 1)), (0.67, RGB(0, 0, 1)),
                              (0.83, RGB(1, 0, 1)), (1, RGB(1, 0, 0))]),
            make("Transparent Rainbow", [(0, RGB(1, 0, 0)), (0.2, RGB(1, 1, 0)), (0.4, RGB(0, 1, 0)), (0.6, RGB(0, 1, 1)), (0.8, RGB(0, 0, 1)), (1, RGB(1, 0, 1))],
                 opacities: [GradientOpacityStop(0, 0), GradientOpacityStop(0.1, 1), GradientOpacityStop(0.9, 1), GradientOpacityStop(1, 0)]),
            make("Transparent Stripes", [(0, .black), (1, .black)],
                 opacities: stride(from: 0.0, through: 1.0, by: 0.1).map { GradientOpacityStop($0, Int(($0 * 10).rounded()) % 2 == 0 ? 1 : 0) }),
        ]
    }
}

/// The user's saved gradients (the Gradient Editor's New button).
public final class GradientPresetLibrary: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Gradients.json") }
    nonisolated(unsafe) public static var shared = GradientPresetLibrary(file: defaultFile)

    public var saved: [GradientPreset] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<GradientPreset>.self, from: d))?.values ?? []
    }

    public func add(_ p: GradientPreset) throws {
        var list = saved.filter { $0.name != p.name }
        list.append(p)
        try write(list)
    }

    public func remove(_ name: String) throws { try write(saved.filter { $0.name != name }) }

    private func write(_ list: [GradientPreset]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(list).write(to: file, options: .atomic)
    }
}
