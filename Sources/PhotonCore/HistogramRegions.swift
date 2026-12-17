import Foundation

/// Lightroom's histogram is a control too: its five regions are Blacks, Shadows, Exposure,
/// Highlights and Whites, and dragging left or right in one moves that Basic slider.
public enum HistogramRegion: Int, CaseIterable, Sendable {
    case blacks, shadows, exposure, highlights, whites

    /// Region edges as fractions of the histogram's width.
    public static let edges: [Double] = [0, 0.1, 0.32, 0.68, 0.9, 1]

    public var label: String { ["Blacks", "Shadows", "Exposure", "Highlights", "Whites"][rawValue] }

    /// The region under `x` (0…1 across the histogram).
    public static func at(_ x: Double) -> HistogramRegion {
        let x = min(max(x, 0), 1)
        return allCases.last { Self.edges[$0.rawValue] <= x } ?? .blacks
    }

    /// The region's span, 0…1.
    public var span: ClosedRange<Double> { Self.edges[rawValue]...Self.edges[rawValue + 1] }

    /// The Basic value this region moves.
    public var keyPath: WritableKeyPath<LightParams, Double> {
        switch self {
        case .blacks: \.blacks
        case .shadows: \.shadows
        case .exposure: \.exposure
        case .highlights: \.highlights
        case .whites: \.whites
        }
    }

    /// The value after dragging `dx` (a fraction of the histogram's width; right = more) from
    /// `start`: the full width is 4 EV of Exposure or 200 on the other sliders.
    public func value(from start: Double, dragged dx: Double) -> Double {
        switch self {
        case .exposure: min(5, max(-5, ((start + dx * 4) * 20).rounded() / 20))
        default: min(100, max(-100, (start + dx * 200).rounded()))
        }
    }
}
