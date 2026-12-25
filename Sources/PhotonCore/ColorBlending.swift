import CoreImage
import Foundation

/// Edit ▸ Color Settings ▸ Advanced Controls: how layers mix. Photon's setting, not the document's, as in Photoshop:
/// it changes how every document looks, and no document is changed by it. The app, photon-cli and photon-mcp share it.
public struct ColorBlending: Codable, Equatable, Hashable, Sendable {
    /// Blend RGB Colors Using Gamma: off (Photoshop's default) mixes the document's own numbers; on, colours are mixed
    /// in linear light raised to 1/`rgbGamma`, so 1.00 mixes light itself.
    public var blendsRGB = false
    public var rgbGamma = 1.0
    /// Blend Text Colors Using Gamma: on at 1.45, Photoshop's default. Off, text mixes as every other layer does.
    public var blendsText = true
    public var textGamma = 1.45

    public static let photoshop = ColorBlending()
    public static let range = 1.0...2.2

    public init(blendsRGB: Bool = false, rgbGamma: Double = 1, blendsText: Bool = true, textGamma: Double = 1.45) {
        self.blendsRGB = blendsRGB; self.rgbGamma = Self.clamped(rgbGamma, 1)
        self.blendsText = blendsText; self.textGamma = Self.clamped(textGamma, 1.45)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Self.photoshop
        self.init(blendsRGB: (try? c.decodeIfPresent(Bool.self, forKey: .blendsRGB)) ?? d.blendsRGB,
                  rgbGamma: (try? c.decodeIfPresent(Double.self, forKey: .rgbGamma)) ?? d.rgbGamma,
                  blendsText: (try? c.decodeIfPresent(Bool.self, forKey: .blendsText)) ?? d.blendsText,
                  textGamma: (try? c.decodeIfPresent(Double.self, forKey: .textGamma)) ?? d.textGamma)
    }

    private static func clamped(_ v: Double, _ normal: Double) -> Double { v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : normal }

    /// The gamma in use; nil when off.
    var rgb: Double? { blendsRGB ? rgbGamma : nil }
    var text: Double? { blendsText ? textGamma : nil }

    // MARK: Kept

    public static var file: URL { DocumentPackage.supportDirectory.appendingPathComponent("Color Settings.json") }

    public static func load(_ url: URL = file) -> ColorBlending {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ColorBlending.self, from: $0) } ?? .photoshop
    }

    public func save(_ url: URL = file) throws {
        try FileHygiene.makeDirectory(url.deletingLastPathComponent())
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: (path: String, modified: Date?, value: ColorBlending)?
    nonisolated(unsafe) private static var trying: ColorBlending?

    /// The dialog's Preview: used in place of what is saved until it is nil again.
    public static func preview(_ v: ColorBlending?) { lock.lock(); trying = v; lock.unlock() }

    /// What documents are drawn with. The file is read again when it changes: the command line may have changed it.
    public static var current: ColorBlending {
        lock.lock(); defer { lock.unlock() }
        if let trying { return trying }
        let url = file, modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let kept, kept.path == url.path, kept.modified == modified { return kept.value }
        let v = modified == nil ? .photoshop : load(url)
        kept = (url.path, modified, v)
        return v
    }
}
