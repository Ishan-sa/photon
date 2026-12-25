import AppKit
import Observation
import PhotonCore

// Compose's canvas cursors: PhotonCore's vector art (PSCursorArt) rendered into NSCursors, the
// live modifier keys that pick between them, and the Caps Lock state the brush outlines follow.

@MainActor enum PSCursors {
    private static var cache: [PSCursorSpec: NSCursor] = [:]

    /// The cursor for a spec (cached). Hands are the system's.
    static func cursor(_ spec: PSCursorSpec) -> NSCursor {
        switch spec.glyph {
        case .hand where spec.badge == nil: return .openHand
        case .closedHand where spec.badge == nil: return .closedHand
        default: break
        }
        if let c = cache[spec] { return c }
        let d = PSCursorArt.drawing(spec)
        let c = NSCursor(image: image(spec), hotSpot: NSPoint(x: d.hotSpot.x, y: d.hotSpot.y))
        cache[spec] = c
        return c
    }

    static func cursor(_ glyph: PSCursorGlyph, badge: PSCursorBadge? = nil) -> NSCursor {
        cursor(PSCursorSpec(glyph, badge: badge))
    }

    /// The art as an image (drawn at whatever scale it's shown: crisp on Retina screens).
    static func image(_ spec: PSCursorSpec) -> NSImage {
        let d = PSCursorArt.drawing(spec)
        let s = PSCursorArt.size
        return NSImage(size: NSSize(width: s, height: s), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(d, in: ctx)
            return true
        }
    }

    /// Draws a drawing into a top-left-origin context: every white halo first, then the ink.
    static func draw(_ d: PSCursorArt.Drawing, in ctx: CGContext) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let white = CGColor(gray: 1, alpha: 1), black = CGColor(gray: 0, alpha: 1)
        for e in d.elements {
            ctx.addPath(e.path)
            switch e.kind {
            case .line(let w), .dashed(let w):
                ctx.setStrokeColor(white); ctx.setLineWidth(w + 2); ctx.strokePath()
            case .solid:
                ctx.setFillColor(white); ctx.setStrokeColor(white); ctx.setLineWidth(2.5); ctx.drawPath(using: .fillStroke)
            case .hollow:
                ctx.setStrokeColor(white); ctx.setLineWidth(3); ctx.strokePath()
            case .white:
                ctx.beginPath()
            }
        }
        for e in d.elements {
            ctx.addPath(e.path)
            switch e.kind {
            case .line(let w):
                ctx.setStrokeColor(black); ctx.setLineWidth(w); ctx.strokePath()
            case .dashed(let w):
                ctx.setLineCap(.butt)
                ctx.setLineDash(phase: 0, lengths: [2, 2])
                ctx.setStrokeColor(black); ctx.setLineWidth(w); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.setLineCap(.round)
            case .solid:
                ctx.setFillColor(black); ctx.fillPath()
            case .hollow:
                ctx.setFillColor(white); ctx.setStrokeColor(black); ctx.setLineWidth(1); ctx.drawPath(using: .fillStroke)
            case .white(let w):
                ctx.setStrokeColor(white); ctx.setLineWidth(w); ctx.strokePath()
            }
        }
    }

    /// A cursor's name for logs and the harness ("lasso +", "arrow", "openHand").
    static func describe(_ c: NSCursor) -> String {
        if let tip = BrushTipCursors.describe(c) { return tip }
        if let spec = cache.first(where: { $0.value === c })?.key {
            return "\(spec.glyph)" + (spec.badge.map { " \($0.rawValue)" } ?? "")
        }
        let system: [(NSCursor, String)] = [(.arrow, "arrow"), (.openHand, "openHand"), (.closedHand, "closedHand"), (.iBeam, "iBeam"),
                                            (.crosshair, "crosshair(system)"), (.resizeLeftRight, "resizeLeftRight"), (.resizeUpDown, "resizeUpDown")]
        return system.first { $0.0 === c }?.1 ?? "other"
    }

    static func describe(_ f: NSEvent.ModifierFlags) -> String {
        var s = ""
        if f.contains(.capsLock) { s += "⇪" }
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s.isEmpty ? "none" : s
    }

    /// AppKit modifier flags as PhotonCore's keys.
    nonisolated static func keys(_ f: NSEvent.ModifierFlags) -> PSCursorKeys {
        var k: PSCursorKeys = []
        if f.contains(.shift) { k.insert(.shift) }
        if f.contains(.option) { k.insert(.option) }
        if f.contains(.command) { k.insert(.command) }
        if f.contains(.control) { k.insert(.control) }
        if f.contains(.capsLock) { k.insert(.capsLock) }
        return k
    }

    /// The badge for the op a selection tool's click would do: the options bar's mode, ⇧/⌥ over it.
    nonisolated static func selectionBadge(_ f: NSEvent.ModifierFlags, mode: SelectionOp) -> PSCursorBadge? {
        PSCursorBadge(PSCursorLogic.op(keys(f), mode: mode))
    }
}

/// The modifier keys as the cursors last saw them. Caps Lock is observed: the brush outlines
/// hide for Photoshop's precise cursor.
@MainActor @Observable final class PSCursorState {
    static let shared = PSCursorState()
    private(set) var capsLock = NSEvent.modifierFlags.contains(.capsLock)
    /// ⌥⇧ held: the clone source shows over the picture.
    private(set) var optionShift = false
    /// The same, readable from the overlays' drawing code.
    nonisolated(unsafe) static var precise = NSEvent.modifierFlags.contains(.capsLock)

    func update(_ f: NSEvent.ModifierFlags) {
        let caps = f.contains(.capsLock)
        Self.precise = caps
        if capsLock != caps { capsLock = caps }
        let both = f.intersection([.command, .option, .control, .shift]) == [.option, .shift]
        if optionShift != both { optionShift = both }
    }
}

/// A view whose cursor follows the modifier keys.
@MainActor protocol PSCursorClient: AnyObject {
    func modifiersChanged(_ flags: NSEvent.ModifierFlags)
}

/// One local monitor for ⇧ ⌥ ⌘ ⌃ and Caps Lock: every registered view re-picks its cursor the
/// moment they change, whatever has the keyboard focus.
@MainActor enum PSModifierMonitor {
    private static let clients = NSHashTable<AnyObject>.weakObjects()
    private static var monitor: Any?
    private static var activation: NSObjectProtocol?

    static func register(_ c: PSCursorClient) {
        clients.add(c)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
            let f = e.modifierFlags
            MainActor.assumeIsolated { changed(f) }
            return e
        }
        // Caps Lock may have changed while another app was in front
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { changed(NSEvent.modifierFlags) }
        }
    }

    static func changed(_ f: NSEvent.ModifierFlags) {
        PSCursorState.shared.update(f)
        for c in clients.allObjects { (c as? PSCursorClient)?.modifiersChanged(f) }
    }
}
