import CoreGraphics
import Foundation

// File ▸ Export ▸ Save for Web (Legacy)…'s optimization settings: the format menu (GIF, JPEG,
// PNG-8, PNG-24), each format's options with Photoshop's labels, the named presets, and the
// annotations under the previews (file size, download time at a connection speed). The image
// work is in WebOptimize.swift, the palettes in WebPalette.swift and the encoders in
// WebEncoders.swift. WBMP isn't offered.

public enum WebFormat: String, Codable, CaseIterable, Sendable {
    case gif, jpeg, png8, png24
    public var label: String {
        switch self {
        case .gif: "GIF"
        case .jpeg: "JPEG"
        case .png8: "PNG-8"
        case .png24: "PNG-24"
        }
    }
    public var fileExtension: String { switch self { case .gif: "gif"; case .jpeg: "jpg"; case .png8, .png24: "png" } }
    /// GIF and PNG-8 use a colour table.
    public var isIndexed: Bool { self == .gif || self == .png8 }

    public static func parse(_ s: String) -> WebFormat? {
        switch s.lowercased().replacingOccurrences(of: "-", with: "") {
        case "gif": .gif
        case "jpg", "jpeg": .jpeg
        case "png8": .png8
        case "png", "png24": .png24
        default: nil
        }
    }
}

/// The colour reduction algorithm (GIF and PNG-8).
public enum WebReduction: String, Codable, CaseIterable, Sendable {
    case perceptual, selective, adaptive, restrictive, blackWhite, grayscale, macOS, windows
    public var label: String {
        switch self {
        case .perceptual: "Perceptual"
        case .selective: "Selective"
        case .adaptive: "Adaptive"
        case .restrictive: "Restrictive"
        case .blackWhite: "Black - White"
        case .grayscale: "Grayscale"
        case .macOS: "Mac OS"
        case .windows: "Windows"
        }
    }
    /// The word the annotation uses ("Selective palette").
    public var annotation: String { self == .blackWhite ? "Black - White" : label }
    /// The fixed palettes ignore the Colors field (Black - White is always 2).
    public var takesColorCount: Bool { [.perceptual, .selective, .adaptive, .grayscale].contains(self) }

    public static func parse(_ s: String) -> WebReduction? {
        let k = s.lowercased().filter(\.isLetter)
        return allCases.first { $0.rawValue.lowercased() == k || $0.label.lowercased().filter(\.isLetter) == k }
            ?? (k == "web" ? .restrictive : k == "greyscale" ? .grayscale : nil)
    }
}

/// The dither algorithm, for colours and for transparency.
public enum WebDither: String, Codable, CaseIterable, Sendable {
    case none, diffusion, pattern, noise
    public var label: String {
        switch self {
        case .none: "No Dither"
        case .diffusion: "Diffusion"
        case .pattern: "Pattern"
        case .noise: "Noise"
        }
    }
    public var transparencyLabel: String {
        switch self {
        case .none: "No Transparency Dither"
        case .diffusion: "Diffusion Transparency Dither"
        case .pattern: "Pattern Transparency Dither"
        case .noise: "Noise Transparency Dither"
        }
    }
    public static func parse(_ s: String) -> WebDither? {
        let k = s.lowercased().filter(\.isLetter)
        return allCases.first { $0.rawValue == k } ?? (k == "nodither" || k == "off" ? WebDither.none : nil)
    }
}

/// Image Size ▸ Quality: the resampling used when the optimized image is scaled.
public enum WebResample: String, Codable, CaseIterable, Sendable {
    case nearestNeighbor, bilinear, bicubic, bicubicSmoother, bicubicSharper
    public var label: String {
        switch self {
        case .nearestNeighbor: "Nearest Neighbor"
        case .bilinear: "Bilinear"
        case .bicubic: "Bicubic"
        case .bicubicSmoother: "Bicubic Smoother"
        case .bicubicSharper: "Bicubic Sharper"
        }
    }
}

/// One optimized version's settings (a pane of the dialog, or a slice).
public struct WebSettings: Codable, Equatable, Hashable, Sendable {
    public var format: WebFormat = .jpeg
    // GIF and PNG-8
    public var reduction: WebReduction = .selective
    /// 2…256.
    public var colors = 128
    public var dither: WebDither = .diffusion
    /// Dither amount, 0…100 %.
    public var ditherAmount = 88
    /// GIF, PNG-8 and PNG-24: keep transparent pixels.
    public var transparency = true
    public var transparencyDither: WebDither = .none
    public var transparencyDitherAmount = 100
    /// GIF, PNG-8, PNG-24 (and JPEG's Progressive).
    public var interlaced = false
    /// Web Snap, 0…100 %: colours this close to a web colour become it.
    public var webSnap = 0
    /// Lossy, 0…100 (GIF only).
    public var lossy = 0
    // JPEG
    /// 0…100 (Low 10, Medium 30, High 60, Very High 80, Maximum 100).
    public var quality = 60
    public var progressive = false
    public var optimized = true
    public var embedProfile = false
    /// Blur, 0…2 px.
    public var blur = 0.0
    /// The colour partly transparent pixels blend into (nil = None). JPEG, and every format with
    /// Transparency off, fill with it (white when None).
    public var matte: RGB?
    /// PNG-24 of a document with frames: all of them, as an animated PNG (nil = off, as before there were any).
    public var apng: Bool?
    public var animated: Bool { get { apng ?? false } set { apng = newValue ? true : nil } }

    public init() {}

    public init(format: WebFormat) { self.format = format }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WebSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? def }
        format = v(.format, d.format); reduction = v(.reduction, d.reduction); colors = v(.colors, d.colors)
        dither = v(.dither, d.dither); ditherAmount = v(.ditherAmount, d.ditherAmount); transparency = v(.transparency, d.transparency)
        transparencyDither = v(.transparencyDither, d.transparencyDither)
        transparencyDitherAmount = v(.transparencyDitherAmount, d.transparencyDitherAmount)
        interlaced = v(.interlaced, d.interlaced); webSnap = v(.webSnap, d.webSnap); lossy = v(.lossy, d.lossy)
        quality = v(.quality, d.quality); progressive = v(.progressive, d.progressive); optimized = v(.optimized, d.optimized)
        embedProfile = v(.embedProfile, d.embedProfile); blur = v(.blur, d.blur)
        matte = (try? c.decodeIfPresent(RGB.self, forKey: .matte)) ?? nil
        apng = (try? c.decodeIfPresent(Bool.self, forKey: .apng)) ?? nil
    }

    /// The settings with everything the format doesn't use put back to the defaults (so two
    /// settings that write the same file compare equal).
    public var normalized: WebSettings {
        var s = WebSettings(format: format)
        s.matte = matte
        switch format {
        case .jpeg:
            s.quality = max(0, min(100, quality)); s.progressive = progressive; s.optimized = optimized
            s.embedProfile = embedProfile; s.blur = max(0, min(2, blur))
        case .png24:
            s.transparency = transparency; s.interlaced = interlaced; s.animated = animated
        case .gif, .png8:
            s.reduction = reduction; s.colors = max(2, min(256, colors)); s.dither = dither
            s.ditherAmount = dither == .none ? WebSettings().ditherAmount : max(0, min(100, ditherAmount))
            s.transparency = transparency
            s.transparencyDither = transparency ? transparencyDither : .none
            s.transparencyDitherAmount = s.transparencyDither == .none ? WebSettings().transparencyDitherAmount : max(0, min(100, transparencyDitherAmount))
            s.interlaced = interlaced; s.webSnap = max(0, min(100, webSnap))
            s.lossy = format == .gif ? max(0, min(100, lossy)) : 0
        }
        return s
    }

    // MARK: Presets

    /// JPEG's quality menu.
    public static let qualityNames: [(String, Int)] = [("Low", 10), ("Medium", 30), ("High", 60), ("Very High", 80), ("Maximum", 100)]

    /// The quality menu item for a number (the nearest).
    public static func qualityName(_ q: Int) -> String {
        qualityNames.min { abs($0.1 - q) < abs($1.1 - q) }?.0 ?? "High"
    }

    /// Photoshop's Save for Web presets, in its menu's order.
    public static let presets: [(name: String, settings: WebSettings)] = {
        func gif(_ n: Int, dithered: Bool, _ r: WebReduction = .selective, format: WebFormat = .gif) -> WebSettings {
            var s = WebSettings(format: format)
            s.reduction = r; s.colors = n; s.dither = dithered ? .diffusion : .none; s.ditherAmount = 88
            return s.normalized
        }
        func jpeg(_ q: Int) -> WebSettings { var s = WebSettings(format: .jpeg); s.quality = q; return s.normalized }
        return [
            ("GIF 128 Dithered", gif(128, dithered: true)),
            ("GIF 128 No Dither", gif(128, dithered: false)),
            ("GIF 32 Dithered", gif(32, dithered: true)),
            ("GIF 32 No Dither", gif(32, dithered: false)),
            ("GIF 64 Dithered", gif(64, dithered: true)),
            ("GIF 64 No Dither", gif(64, dithered: false)),
            ("GIF Restrictive", gif(256, dithered: true, .restrictive)),
            ("JPEG High", jpeg(60)),
            ("JPEG Low", jpeg(10)),
            ("JPEG Medium", jpeg(30)),
            ("PNG-24", WebSettings(format: .png24).normalized),
            ("PNG-8 128 Dithered", gif(128, dithered: true, format: .png8)),
        ]
    }()

    public static let unnamed = "[Unnamed]"

    public static func preset(_ name: String) -> WebSettings? {
        presets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.settings
    }

    /// The preset these settings are, or "[Unnamed]".
    public var presetName: String {
        let n = normalized
        return Self.presets.first { $0.settings == n }?.name ?? Self.unnamed
    }

    // MARK: Annotations

    /// The lines on the right of an optimized pane's annotation ("60 quality"; "88% dither",
    /// "Selective palette", "128 colors").
    public func annotation(colorsUsed: Int?) -> [String] {
        switch format {
        case .jpeg: return ["\(quality) quality"]
        case .png24: return []
        case .gif, .png8:
            return ["\(dither == .none ? 0 : ditherAmount)% dither", "\(reduction.annotation) palette", "\(colorsUsed ?? colors) colors"]
        }
    }
}

/// The connection speed the download time is worked out for (the Optimize menu's Size/Download
/// Time items).
public struct WebSpeed: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { label }
    /// "56.6 Kbps Modem/ISDN".
    public var label: String
    /// "56.6 Kbps", as the annotation shows it.
    public var short: String
    public var bitsPerSecond: Double

    public static let all: [WebSpeed] = [
        WebSpeed(label: "9600 bps Modem", short: "9600 bps", bitsPerSecond: 9_600),
        WebSpeed(label: "14.4 Kbps Modem", short: "14.4 Kbps", bitsPerSecond: 14_400),
        WebSpeed(label: "28.8 Kbps Modem", short: "28.8 Kbps", bitsPerSecond: 28_800),
        WebSpeed(label: "56.6 Kbps Modem/ISDN", short: "56.6 Kbps", bitsPerSecond: 56_600),
        WebSpeed(label: "128 Kbps Dual ISDN", short: "128 Kbps", bitsPerSecond: 128_000),
        WebSpeed(label: "256 Kbps Cable/DSL", short: "256 Kbps", bitsPerSecond: 256_000),
        WebSpeed(label: "384 Kbps Cable/DSL", short: "384 Kbps", bitsPerSecond: 384_000),
        WebSpeed(label: "512 Kbps Cable/DSL", short: "512 Kbps", bitsPerSecond: 512_000),
        WebSpeed(label: "768 Kbps Cable/DSL", short: "768 Kbps", bitsPerSecond: 768_000),
        WebSpeed(label: "1 Mbps Cable", short: "1 Mbps", bitsPerSecond: 1_000_000),
        WebSpeed(label: "1.5 Mbps Cable/T1", short: "1.5 Mbps", bitsPerSecond: 1_500_000),
        WebSpeed(label: "2 Mbps", short: "2 Mbps", bitsPerSecond: 2_000_000),
    ]
    public static let standard = all[3]

    public static func named(_ s: String) -> WebSpeed? {
        let k = s.lowercased().replacingOccurrences(of: " ", with: "")
        return all.first { $0.label.lowercased().replacingOccurrences(of: " ", with: "") == k || $0.short.lowercased().replacingOccurrences(of: " ", with: "") == k }
    }

    /// Whole seconds to download `bytes` (at least 1).
    public func seconds(_ bytes: Int) -> Int { max(1, Int((Double(bytes) * 8 / bitsPerSecond).rounded(.up))) }

    /// "9 sec @ 56.6 Kbps".
    public func annotation(_ bytes: Int) -> String {
        let s = seconds(bytes)
        let t = s < 60 ? "\(s) sec" : "\(s / 60) min \(s % 60) sec"
        return "\(t) @ \(short)"
    }
}

public enum WebSize {
    /// Save for Web's size label: "912 bytes", "45.2K", "2.29M" (K and M are 1,024-based).
    public static func label(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) bytes" }
        let k = Double(bytes) / 1024
        if k < 1024 { return String(format: k < 100 ? "%.1fK" : "%.0fK", k) }
        return String(format: "%.2fM", k / 1024)
    }
}
