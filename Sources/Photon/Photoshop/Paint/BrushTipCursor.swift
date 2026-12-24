import AppKit
import Observation
import PhotonCore

// The painting tools' pointer is the brush tip itself (Photoshop's Normal / Full Size Brush Tip),
// an NSCursor built for the brush's size on screen (cached per size), replacing the outline that
// used to be drawn over the canvas. The canvas asks for it in `DocCanvasNSView.cursor` (where the
// tool's own answer is the brush-centre mark), and re-asks when the size, hardness or zoom change
// (they're observed). Too big for a cursor: the precise crosshair, with the outline drawn over the
// canvas as before (`BrushOutline`). ⌃⌥-drag resizing shows its own ring while dragging.

@MainActor enum BrushTipCursors {
    private static var cache: [PSBrushTipSpec: NSCursor] = [:]
    private static var order: [PSBrushTipSpec] = []
    private static let cacheLimit = 64
    /// Specs of cursors made, for the harness's descriptions.
    private(set) static var made: [ObjectIdentifier: PSBrushTipSpec] = [:]

    static var style: PSPaintingCursors { PSPreferences.shared.paintingCursors }
    static var crosshair: Bool { PSPreferences.shared.crosshairInBrushTip }
    /// A painting tool's stroke is under way (the canvas sets it on mouse-down, clears it on
    /// mouse-up): Show Only Crosshair While Painting shows the crosshair meanwhile.
    static var painting: Bool { PaintingStroke.shared.active }

    /// The cursor for one tip (cached, oldest dropped past `cacheLimit`).
    static func cursor(_ s: PSBrushTipSpec) -> NSCursor {
        if let c = cache[s] { return c }
        let d = PSBrushTip.drawing(s)
        let side = PSBrushTip.imageSize(s)
        let img = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            PSCursors.draw(d, in: ctx)
            return true
        }
        let c = NSCursor(image: img, hotSpot: NSPoint(x: d.hotSpot.x, y: d.hotSpot.y))
        cache[s] = c
        order.append(s)
        made[ObjectIdentifier(c)] = s
        if order.count > cacheLimit {
            let old = order.removeFirst()
            if let oc = cache.removeValue(forKey: old) { made[ObjectIdentifier(oc)] = nil }
        }
        return c
    }

    /// The hardness the tool paints with (the Pencil and Quick Selection are hard; Remove is fixed).
    static func hardness(_ tool: PSTool, session: DocumentSession) -> Double {
        switch tool {
        case .pencil, .quickSelection: 100
        case .eraser where PaintSettings.shared.eraserMode == .pencil: 100
        case .remove: 85
        default: session.brushHardness
        }
    }

    /// What a painting tool shows for a brush `diameter` view points across.
    static func choice(diameter: Double, hardness: Double, capsLock: Bool, sign: PSCursorBadge? = nil, centre: Bool = false) -> PSBrushTip.Choice {
        PSBrushTip.choose(diameter: diameter, hardness: hardness, style: style, crosshair: crosshair || centre, capsLock: capsLock, sign: sign,
                          painting: painting, onlyCrosshairWhilePainting: PSPreferences.shared.onlyCrosshairWhilePainting)
    }

    /// The canvas's cursor for a painting tool: the tool's own answer `standard` (the brush-centre
    /// mark, or Quick Selection's sign) becomes the tip; anything else (⌥'s eyedropper, Caps Lock's
    /// crosshair, the Block eraser) is left as it is.
    static func replace(_ standard: NSCursor, tool: PSTool, doc: DocumentModel, session: DocumentSession,
                        context c: CanvasCursorContext) -> NSCursor {
        let sign: PSCursorBadge?
        if standard === PSCursors.cursor(.brushCentre) {
            guard PSCursorLogic.brushTools.contains(tool.rawValue) else { return standard }
            if tool == .eraser, PaintSettings.shared.eraserMode == .block { return standard }
            sign = nil
        } else if tool == .quickSelection, let b = [PSCursorBadge.plus, .minus, .cross].first(where: { standard === PSCursors.cursor(.brushSign($0)) }) {
            sign = b
        } else {
            return standard
        }
        let d = session.brushSize * c.mapping.scale
        switch choice(diameter: d, hardness: hardness(tool, session: session), capsLock: c.precise, sign: sign, centre: tool == .backgroundEraser) {     // its centre is what it samples
        case .tip(let s): return cursor(s)
        case .precise, .tooBig: return PSCursors.cursor(.precise, badge: sign)
        case .standard: return standard
        }
    }

    /// Whether the outline has to be drawn over the canvas (too big for the cursor).
    static func outlineOverCanvas(diameter: Double, hardness: Double) -> Bool {
        if case .tooBig = choice(diameter: diameter, hardness: hardness, capsLock: PSCursorState.precise) { return true }
        return false
    }

    /// The Magnetic Lasso's Caps Lock cursor: its Width as a circle with a crosshair.
    static func widthCircle(diameter: Double) -> NSCursor {
        guard diameter <= PSBrushTip.maxDiameter, diameter >= PSBrushTip.minDiameter else { return PSCursors.cursor(.precise) }
        return cursor(PSBrushTipSpec(diameter: (diameter * 2).rounded() / 2, crosshair: true))
    }

    /// "tip 40 +x" for logs and the harness, nil for other cursors.
    static func describe(_ c: NSCursor) -> String? {
        made[ObjectIdentifier(c)].map { s in
            "tip \(s.diameter.formatted(.number.precision(.fractionLength(0...1))))" + (s.crosshair ? " +crosshair" : "") + (s.sign.map { " \($0.rawValue)" } ?? "")
        }
    }
}

/// Whether a painting tool's stroke is being painted (observed: the big-tip outline over the
/// canvas hides while it is, with Show Only Crosshair While Painting).
@MainActor @Observable final class PaintingStroke {
    static let shared = PaintingStroke()
    var active = false
}
