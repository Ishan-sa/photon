import CoreGraphics
import Foundation

// Hue/Saturation's three eyedroppers: a colour of the picture sets which hues a range covers.

/// What a click with one does to the range chosen in the list.
public enum HueRangePick: String, CaseIterable, Sendable {
    /// The range moves so that the colour is in its middle.
    case pick
    /// The range grows to take the colour in.
    case add
    /// The range shrinks to leave the colour out.
    case subtract

    public var label: String {
        switch self {
        case .pick: "Eyedropper"
        case .add: "Add to Sample"
        case .subtract: "Subtract from Sample"
        }
    }
}

extension HueSaturation {
    /// A colour's hue in degrees, nil for a grey, which has none.
    public static func hue(of c: RGB) -> Double? {
        let hi = max(c.r, c.g, c.b), lo = min(c.r, c.g, c.b), d = hi - lo
        guard d > 0.004 else { return nil }
        let h = hi == c.r ? (c.g - c.b) / d : hi == c.g ? (c.b - c.r) / d + 2 : (c.r - c.g) / d + 4
        return (h * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    /// `stops` after a click on a hue. The fades keep their width as far as there is room. Unrolled, as `dragging` gives them.
    public static func picking(_ stops: [Double], _ hue: Double, _ mode: HueRangePick) -> [Double] {
        var s = unrolled(stops)
        let middle = (s[1] + s[2]) / 2
        // the hue on the turn of the wheel nearest the range's middle
        var h = (hue - middle + 180).truncatingRemainder(dividingBy: 360)
        h = middle + (h < 0 ? h + 360 : h) - 180
        switch mode {
        case .pick:
            s = s.map { $0 + h - middle }
        case .add:
            if h > s[2] { let fade = s[3] - s[2]; s[2] = h; s[3] = min(max(h, h + fade), s[0] + 359); s[2] = min(s[2], s[3]) }
            else if h < s[1] { let fade = s[1] - s[0]; s[1] = h; s[0] = max(h - fade, s[3] - 359); s[1] = max(s[1], s[0]) }
        case .subtract:
            guard h > s[0], h < s[3] else { break }
            if h >= middle { let fade = s[3] - s[2]; s[3] = h; s[2] = max(h - fade, min(s[1], h)) }
            else { let fade = s[1] - s[0]; s[0] = h; s[1] = min(h + fade, max(s[2], h)) }
            s[1] = min(max(s[1], s[0]), s[3]); s[2] = min(max(s[2], s[1]), s[3])
        }
        return s
    }

    /// Clicks a colour of the picture with an eyedropper. False when it's a grey, or the range is Master.
    @discardableResult
    public mutating func pick(_ c: RGB, range: Int, _ mode: HueRangePick) -> Bool {
        guard ColorRange(rawValue: range) != nil, let h = Self.hue(of: c) else { return false }
        setStops(range, Self.picking(stops(range), h, mode).map { $0.rounded() })
        return true
    }
}

public enum HueRangeSample {
    /// The picture a Hue/Saturation layer works on, at a canvas point: what's below it, before it.
    public static func color(at p: CGPoint, below id: UUID, in d: PhotonDocument, renderer: DocumentRenderer, size: Int = 1) -> RGB? {
        guard let s = DocInfo.sample(d, renderer: renderer, at: p, size: size, layers: DocumentMaskBase.idsBelow(id, in: d)), s.alpha > 0 else { return nil }
        return RGB(s.r, s.g, s.b)
    }
}
