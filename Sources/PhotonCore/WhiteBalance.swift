import Foundation

/// A RAW's white balance as Lightroom shows it: absolute colour temperature and tint.
/// Both nil = the camera's as-shot values. JPEG/PNG/HEIC ignore `kelvin` and `tint` (their
/// white balance is baked in, so they keep LightParams' relative sliders).
public struct WhiteBalance: Codable, Equatable, Hashable, Sendable {
    /// Colour temperature in Kelvin, 2,000–50,000 (the light the photo is corrected for:
    /// higher = warmer picture, like Lightroom).
    public var kelvin: Double?
    /// Tint −150…150 on the RAW decoder's scale (+ = magenta, − = green), like Lightroom's.
    public var tint: Double?
    /// The White Balance menu's choice these values came from; nil = worked out from the values.
    public var mode: WhiteBalanceMode?

    public init(kelvin: Double? = nil, tint: Double? = nil, mode: WhiteBalanceMode? = nil) {
        self.kelvin = kelvin.map(Self.clampKelvin)
        self.tint = tint.map(Self.clampTint)
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kelvin = (try? c.decodeIfPresent(Double.self, forKey: .kelvin)).flatMap { $0 }.map(Self.clampKelvin)
        tint = (try? c.decodeIfPresent(Double.self, forKey: .tint)).flatMap { $0 }.map(Self.clampTint)
        mode = (try? c.decodeIfPresent(String.self, forKey: .mode)).flatMap { $0 }.flatMap(WhiteBalanceMode.init(rawValue:))
    }

    public var isDefault: Bool { self == WhiteBalance() }

    public static let kelvinRange: ClosedRange<Double> = 2000...50000
    public static let tintRange: ClosedRange<Double> = -150...150
    static func clampKelvin(_ k: Double) -> Double { k.isFinite ? min(max(k, kelvinRange.lowerBound), kelvinRange.upperBound) : 5500 }
    static func clampTint(_ t: Double) -> Double { t.isFinite ? min(max(t, tintRange.lowerBound), tintRange.upperBound) : 0 }
}

/// Lightroom's White Balance menu.
public enum WhiteBalanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case asShot, auto, daylight, cloudy, shade, tungsten, fluorescent, flash, custom

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .asShot: "As Shot"
        case .auto: "Auto"
        case .daylight: "Daylight"
        case .cloudy: "Cloudy"
        case .shade: "Shade"
        case .tungsten: "Tungsten"
        case .fluorescent: "Fluorescent"
        case .flash: "Flash"
        case .custom: "Custom"
        }
    }

    /// The fixed light sources (RAW only). Tints are on the decoder's scale, where daylight
    /// sits near 0; fluorescent tubes run green, so their preset pulls towards magenta.
    public var preset: (kelvin: Double, tint: Double)? {
        switch self {
        case .daylight: (5500, 0)
        case .cloudy: (6500, 0)
        case .shade: (7500, 0)
        case .tungsten: (2850, 0)
        case .fluorescent: (3800, 20)
        case .flash: (5500, 0)
        default: nil
        }
    }

    /// What the menu offers: every light source for a RAW, only As Shot / Auto / Custom otherwise.
    public static func menu(isRAW: Bool) -> [WhiteBalanceMode] {
        isRAW ? allCases : [.asShot, .auto, .custom]
    }
}

/// The Temperature slider's scale for RAW: 2,000–50,000 K, spaced half in log and half in
/// mireds so the useful 2,500–10,000 K range takes most of the slider (Lightroom puts its
/// default daylight a little left of the middle; 5,500 K sits at 0.49 here).
public enum KelvinScale {
    static let lo = WhiteBalance.kelvinRange.lowerBound, hi = WhiteBalance.kelvinRange.upperBound

    /// Slider position 0…1 for a temperature.
    public static func position(_ kelvin: Double) -> Double {
        let k = min(max(kelvin, lo), hi)
        let l = (log(k) - log(lo)) / (log(hi) - log(lo))
        let m = (1 / lo - 1 / k) / (1 / lo - 1 / hi)
        return (l + m) / 2
    }

    /// The temperature at a slider position 0…1.
    public static func kelvin(_ position: Double) -> Double {
        let p = min(max(position, 0), 1)
        var a = log(lo), b = log(hi)
        for _ in 0..<60 {
            let mid = (a + b) / 2
            if Self.position(exp(mid)) < p { a = mid } else { b = mid }
        }
        return exp((a + b) / 2)
    }
}

extension LightParams {
    /// The white balance a RAW renders with, given its as-shot values: the absolute values
    /// (or as shot) with any relative temperature/tint on top.
    public func effectiveWhiteBalance(asShotKelvin: Double, asShotTint: Double) -> (kelvin: Double, tint: Double) {
        ((whiteBalance.kelvin ?? asShotKelvin) * pow(2, temperature / 100), (whiteBalance.tint ?? asShotTint) + tint * 1.5)
    }

    /// Sets a RAW's absolute white balance; the relative offsets go back to 0.
    public mutating func setRAWWhiteBalance(kelvin: Double, tint: Double, mode: WhiteBalanceMode? = nil) {
        whiteBalance = WhiteBalance(kelvin: kelvin, tint: tint, mode: mode)
        temperature = 0
        self.tint = 0
    }

    /// Back to the camera's white balance (As Shot).
    public mutating func resetWhiteBalance() {
        whiteBalance = WhiteBalance()
        temperature = 0
        tint = 0
    }

    /// Copies the white balance (absolute, relative and the menu choice) from `other`.
    public mutating func takeWhiteBalance(from other: LightParams) {
        whiteBalance = other.whiteBalance
        temperature = other.temperature
        tint = other.tint
    }

    /// What the White Balance menu shows.
    public func whiteBalanceMode(isRAW: Bool) -> WhiteBalanceMode {
        let noOffset = temperature == 0 && tint == 0
        if let m = whiteBalance.mode {
            switch m {
            case .auto where !isRAW || noOffset: return .auto
            case .asShot, .custom: break
            default:
                if isRAW, noOffset, let p = m.preset, let k = whiteBalance.kelvin, let t = whiteBalance.tint,
                   abs(k - p.kelvin) < 0.5, abs(t - p.tint) < 0.05 { return m }
            }
        }
        if whiteBalance.kelvin == nil && whiteBalance.tint == nil && noOffset { return .asShot }
        if isRAW, noOffset, let k = whiteBalance.kelvin, let t = whiteBalance.tint,
           let m = WhiteBalanceMode.allCases.first(where: { m in
               m.preset.map { abs($0.kelvin - k) < 0.5 && abs($0.tint - t) < 0.05 } ?? false
           }) { return m }
        return .custom
    }
}
