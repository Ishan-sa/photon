import Foundation

/// Select ▸ Color Range's settings. Photoshop remembers them between openings of the dialog, so
/// Compose keeps one shared copy (the app's `SmartSelectionState`).
public struct ColorRangeSettings: Equatable, Sendable {
    public var mode: ColorRangeSelect.Mode
    public var fuzziness: Double
    public var invert: Bool
    public var samples: [RGB]
    public var subtract: [RGB]

    public init(mode: ColorRangeSelect.Mode = .sampled, fuzziness: Double = 40, invert: Bool = false,
                samples: [RGB] = [], subtract: [RGB] = []) {
        self.mode = mode; self.fuzziness = fuzziness; self.invert = invert
        self.samples = samples; self.subtract = subtract
    }
}

/// One opening of the Color Range dialog, as Photoshop handles it: the dialog edits the shared
/// settings live (its preview follows them), OK keeps them, and Cancel (or closing the dialog
/// any other way) puts them back to what they were when it opened. ⌥ Reset returns to those
/// opening settings and leaves the dialog open.
public struct ColorRangeDialogSession: Sendable {
    /// The settings as the dialog opened; nil when it isn't open.
    public private(set) var opening: ColorRangeSettings?

    public init() {}

    public var isOpen: Bool { opening != nil }

    /// The dialog opened with `settings`.
    public mutating func open(_ settings: ColorRangeSettings) { opening = settings }

    /// ⌥ Reset: the settings to show (the dialog stays open); nil if it isn't open.
    public func reset() -> ColorRangeSettings? { opening }

    /// OK (`keep`) or Cancel: what the shared settings become. The dialog is closed afterwards.
    public mutating func close(keep: Bool, current: ColorRangeSettings) -> ColorRangeSettings {
        defer { opening = nil }
        return keep ? current : (opening ?? current)
    }
}
