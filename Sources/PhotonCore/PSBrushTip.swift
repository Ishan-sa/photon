import CoreGraphics
import Foundation

// Photoshop's painting cursor: the brush tip's outline is the pointer itself (Preferences ▸
// Cursors ▸ Painting Cursors: Normal Brush Tip draws it where the brush is 50% strong, Full Size
// Brush Tip at its whole size), with a crosshair in it when Show Crosshair in Brush Tip is on.
// A tip too small to see, or too big for a cursor image, falls back to the precise crosshair
// (the app then outlines a big tip over the canvas instead). Caps Lock gives the precise cursor.
// Show Only Crosshair While Painting (off by default; like Show Crosshair in Brush Tip, only for
// the brush-tip cursors) swaps the tip for the precise crosshair while a stroke is being painted
// (mouse button down), and the big-tip outline over the canvas goes too; the tip is back on release.

/// Preferences ▸ Cursors ▸ Painting Cursors.
public enum PSPaintingCursors: String, CaseIterable, Identifiable, Sendable {
    case standard, precise, normalBrushTip, fullSizeBrushTip
    public var id: String { rawValue }
    /// Whether the cursor is the tip's outline: only then do Show Crosshair in Brush Tip and Show
    /// Only Crosshair While Painting apply (Photoshop dims them for Standard and Precise).
    public var showsTip: Bool { self == .normalBrushTip || self == .fullSizeBrushTip }
    public var label: String {
        switch self {
        case .standard: "Standard"
        case .precise: "Precise"
        case .normalBrushTip: "Normal Brush Tip"
        case .fullSizeBrushTip: "Full Size Brush Tip"
        }
    }
}

/// One brush-tip cursor: the outline's diameter on screen (points), a crosshair in it, a sign
/// in the middle (Quick Selection's + / −).
public struct PSBrushTipSpec: Hashable, Sendable {
    public var diameter: Double
    public var crosshair: Bool
    public var sign: PSCursorBadge?
    /// A second, inner ring (Liquify's brush core, where its Density keeps the full effect).
    public var inner: Double?
    public init(diameter: Double, crosshair: Bool = false, sign: PSCursorBadge? = nil, inner: Double? = nil) {
        self.diameter = diameter; self.crosshair = crosshair; self.sign = sign; self.inner = inner
    }
}

public enum PSBrushTip {
    /// What the pointer shows for a painting tool.
    public enum Choice: Hashable, Sendable {
        /// The tip outline as the cursor.
        case tip(PSBrushTipSpec)
        /// The precise crosshair (Caps Lock, the Precise preference, or a tip too small to read).
        case precise
        /// The tool's standard cursor (the Standard preference): the brush centre mark.
        case standard
        /// Too big for a cursor image: the precise crosshair, the outline drawn over the canvas.
        case tooBig(diameter: Double)
    }

    /// Largest outline drawn as a cursor image (points across); cursors much bigger than this
    /// aren't reliable on macOS.
    public static let maxDiameter: Double = 240
    /// Below this the outline is just a dot: the precise crosshair reads better.
    public static let minDiameter: Double = 6

    /// The outline's diameter for a brush `diameter` across at `hardness` (0…100): Normal Brush
    /// Tip rings where a dab is half strength (the soft edge runs from hardness × radius out to
    /// the radius), Full Size Brush Tip the whole diameter.
    public static func outline(diameter: Double, hardness: Double, style: PSPaintingCursors) -> Double {
        guard style == .normalBrushTip else { return diameter }
        let h = min(max(hardness / 100, 0), 1)
        return diameter * (1 + h) / 2
    }

    /// The cursor for a brush `diameter` points across on screen.
    /// `painting`: a stroke is under way (the button is down); with `onlyCrosshairWhilePainting`
    /// (Preferences ▸ Cursors ▸ Show Only Crosshair While Painting) the tip is then the crosshair.
    public static func choose(diameter: Double, hardness: Double, style: PSPaintingCursors, crosshair: Bool,
                              capsLock: Bool, sign: PSCursorBadge? = nil,
                              painting: Bool = false, onlyCrosshairWhilePainting: Bool = false) -> Choice {
        if capsLock || style == .precise { return .precise }
        if style == .standard { return .standard }
        if painting && onlyCrosshairWhilePainting { return .precise }
        let d = outline(diameter: diameter, hardness: hardness, style: style)
        if d > maxDiameter { return .tooBig(diameter: d) }
        if d < minDiameter { return .precise }
        // quantised, so zooming and [ ] reuse cursors (finer steps for small tips)
        let q = d < 24 ? (d * 2).rounded() / 2 : d.rounded()
        return .tip(PSBrushTipSpec(diameter: q, crosshair: crosshair, sign: sign))
    }

    /// Liquify's brush tools (Photoshop): the brush at its whole size with a crosshair at its
    /// centre and an inner ring for the Density core; the precise crosshair when it's too small
    /// to read, `tooBig` past a cursor image.
    public static func liquify(diameter: Double, density: Double) -> Choice {
        if diameter > maxDiameter { return .tooBig(diameter: diameter) }
        if diameter < minDiameter { return .precise }
        let q = diameter < 24 ? (diameter * 2).rounded() / 2 : diameter.rounded()
        let core = (q * min(max(density / 100, 0), 1) * 0.9).rounded()
        return .tip(PSBrushTipSpec(diameter: q, crosshair: true, inner: core >= 4 ? core : nil))
    }

    /// The side of a tip's cursor image (points): the outline plus room for its halo.
    public static func imageSize(_ s: PSBrushTipSpec) -> CGFloat { CGFloat(ceil(s.diameter)) + 6 }

    /// The tip's art in an `imageSize` square, hot spot in the middle (PSCursorArt's elements:
    /// a black line with a white halo, so it reads on any picture).
    public static func drawing(_ s: PSBrushTipSpec) -> PSCursorArt.Drawing {
        let side = imageSize(s)
        let c = CGPoint(x: side / 2, y: side / 2)
        let r = CGFloat(s.diameter) / 2
        var e: [PSCursorArt.Element] = [PSCursorArt.line(PSCursorArt.circle(c, r), 1)]
        if s.crosshair {
            let arm = min(4, max(2, r - 2))
            e.append(PSCursorArt.line(PSCursorArt.seg(CGPoint(x: c.x - arm, y: c.y), CGPoint(x: c.x + arm, y: c.y))))
            e.append(PSCursorArt.line(PSCursorArt.seg(CGPoint(x: c.x, y: c.y - arm), CGPoint(x: c.x, y: c.y + arm))))
        }
        if let i = s.inner, i >= 4, i < s.diameter - 2 { e.append(PSCursorArt.Element(path: PSCursorArt.circle(c, CGFloat(i) / 2), kind: .dashed(1))) }
        if let b = s.sign { e += PSCursorArt.badge(b, at: c, half: min(4, max(2, r - 2)), width: 1.25) }
        return PSCursorArt.Drawing(elements: e, hotSpot: c, badgeCenter: c)
    }
}
