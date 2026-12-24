import Foundation

/// What's a clip's own among its edits: the trim and the poster frame. They stay with the clip when
/// settings are copied, as a photo's crop does.
public struct VideoEdits: Codable, Equatable, Sendable {
    /// Seconds from the clip's beginning; nil: from its first frame, to its last.
    public var trimStart: Double?
    public var trimEnd: Double?
    /// Set Poster Frame: the frame the Grid and filmstrip show; nil: the first one that's kept.
    public var poster: Double?

    public init(trimStart: Double? = nil, trimEnd: Double? = nil, poster: Double? = nil) {
        self.trimStart = trimStart; self.trimEnd = trimEnd; self.poster = poster
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func time(_ k: CodingKeys) -> Double? { ((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil).flatMap { $0.isFinite && $0 >= 0 ? min($0, 1e7) : nil } }
        trimStart = time(.trimStart); trimEnd = time(.trimEnd); poster = time(.poster)
    }

    public var isDefault: Bool { self == VideoEdits() }
    public var isTrimmed: Bool { trimStart != nil || trimEnd != nil }

    /// The shortest a clip can be trimmed to.
    public static let shortest = 0.1

    /// What's kept of a clip `duration` seconds long: always inside it, never empty, whatever the
    /// sidecar says (the file may have been replaced by a shorter one).
    public func range(duration: Double) -> ClosedRange<Double> {
        let d = duration.isFinite ? max(0, duration) : 0, least = min(Self.shortest, d)
        let start = min(max(0, trimStart ?? 0), d - least)
        return start...min(d, max(start + least, trimEnd ?? d))
    }

    /// Where the poster frame is, inside the clip.
    public func posterTime(duration: Double) -> Double { min(max(0, poster ?? range(duration: duration).lowerBound), max(0, duration)) }
}

extension EditSettings {
    /// The clip's trim and poster frame; setting them to nothing leaves nothing behind.
    public var clip: VideoEdits {
        get { video ?? VideoEdits() }
        set { video = newValue.isDefault ? nil : newValue }
    }

    /// Where these settings have the poster frame of the clip `url`; nil for a photo.
    public func posterIfVideo(_ url: URL) -> Double? { PhotoScanner.isVideo(url) ? clip.poster ?? clip.trimStart ?? 0 : nil }

    /// The trim, set or taken away, kept inside a clip `duration` long.
    public mutating func setTrim(start: Double?, end: Double?, duration: Double) {
        var v = clip
        v.trimStart = start.flatMap { $0 > 0.0005 ? $0 : nil }
        v.trimEnd = end.flatMap { $0 < duration - 0.0005 ? $0 : nil }
        let r = v.range(duration: duration)
        if v.trimStart != nil { v.trimStart = r.lowerBound }
        if v.trimEnd != nil { v.trimEnd = r.upperBound }
        clip = v
    }

    /// The settings Lightroom allows on video: treatment and profile, white balance, exposure,
    /// contrast, whites, blacks, saturation, vibrance, tone curve, color grading and calibration.
    /// The rest are a photo's.
    public var forVideo: EditSettings {
        var e = EditSettings()
        e.version = version
        e.light = light
        e.light.highlights = 0; e.light.shadows = 0
        e.light.texture = 0; e.light.clarity = 0; e.light.dehaze = 0
        // a clip has no camera white balance to count Kelvin from
        e.light.whiteBalance.kelvin = nil; e.light.whiteBalance.tint = nil
        e.toneCurve = toneCurve
        e.colorGrading = colorGrading
        e.calibration = calibration
        e.video = video
        return e
    }

    /// What `forVideo` leaves out of these settings, by the names on the panels; empty when it's all there.
    public var notForVideo: [String] {
        var out: [String] = []
        if light.highlights != 0 { out.append("Highlights") }
        if light.shadows != 0 { out.append("Shadows") }
        if light.texture != 0 { out.append("Texture") }
        if light.clarity != 0 { out.append("Clarity") }
        if light.dehaze != 0 { out.append("Dehaze") }
        if !hsl.isDefault { out.append("HSL") }
        if !pointColor.isDefault { out.append("Point Color") }
        if !detail.isDefault { out.append("Detail") }
        if !lens.isDefault { out.append("Lens Corrections") }
        if transform != TransformParams() || !guides.isEmpty { out.append("Transform") }
        if !lensBlur.isDefault { out.append("Lens Blur") }
        if !effects.isDefault { out.append("Effects") }
        if !hdr.isDefault { out.append("HDR") }
        if !crop.isFull { out.append("Crop") }
        if quarterTurns != 0 { out.append("Rotation") }
        if !layers.isEmpty { out.append("Masking and layers") }
        return out
    }

    /// "Highlights and Clarity don't apply to video." when these settings are put on a clip; nil when all of them do.
    public var videoNote: String? { Self.videoNote(notForVideo) }
    public static func videoNote(_ n: [String]) -> String? {
        guard !n.isEmpty else { return nil }
        let list = n.count == 1 ? n[0] : n.dropLast().joined(separator: ", ") + " and " + n.last!
        return "\(list) \(n.count == 1 && !["Highlights", "Shadows", "Lens Corrections", "Effects"].contains(n[0]) ? "doesn’t" : "don’t") apply to video."
    }
}
