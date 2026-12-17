import AppKit
import SwiftUI

// Double-clicking a slider resets it to its default, as in Lightroom. A slider's own mouse
// tracking swallows SwiftUI tap gestures, so the slider is marked with an invisible AppKit view
// behind it, and one window-wide event monitor catches the second click of a double-click that
// lands on a marked slider: it runs the reset and keeps the click from the slider.

extension View {
    /// Double-clicking this view (a slider) runs `reset`, as one undo step of the caller's making.
    func resetsOnDoubleClick(_ reset: @escaping () -> Void) -> some View {
        background(DoubleClickResetMarker(reset: reset))
    }
}

private struct DoubleClickResetMarker: NSViewRepresentable {
    let reset: () -> Void

    func makeNSView(context: Context) -> DoubleClickResetView {
        let v = DoubleClickResetView()
        v.reset = reset
        DoubleClickReset.register(v)
        return v
    }

    func updateNSView(_ v: DoubleClickResetView, context: Context) { v.reset = reset }
}

final class DoubleClickResetView: NSView {
    var reset: (() -> Void)?
    /// The part of the slider on screen. SwiftUI's hosting views don't clip, so `visibleRect` can
    /// reach past the view's own bounds: intersect them.
    var shownRect: NSRect { bounds.intersection(visibleRect) }
    /// Never takes clicks itself: the slider in front of it does.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
enum DoubleClickReset {
    private static let markers = NSHashTable<DoubleClickResetView>.weakObjects()
    private static var monitor: Any?

    static func register(_ v: DoubleClickResetView) {
        markers.add(v)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { e in
            MainActor.assumeIsolated { handle(e) } ? nil : e
        }
    }

    /// Resets the marked slider under a double-click (⌘/⌃ clicks are left alone). True if it did.
    static func handle(_ e: NSEvent) -> Bool {
        guard e.clickCount == 2, e.modifierFlags.intersection([.command, .control]).isEmpty,
              let target = marker(at: e.locationInWindow, in: e.window) else { return false }
        target.reset?()
        return true
    }

    /// The smallest visible marker under a window point.
    static func marker(at point: NSPoint, in window: NSWindow?) -> DoubleClickResetView? {
        guard let window else { return nil }
        return markers.allObjects
            .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.shownRect.contains($0.convert(point, from: nil)) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// The visible markers of a window, top to bottom (the harness clicks them).
    static func visibleMarkers(in window: NSWindow) -> [DoubleClickResetView] {
        markers.allObjects
            .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && !$0.shownRect.isEmpty }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// Harness (--dblclick-sliders): posts a real double-click (down/up twice) at the centre of every
    /// visible marked slider in `window`, through the event queue as a mouse would. Returns how many.
    @discardableResult
    static func harnessDoubleClickAll(in window: NSWindow) -> Int {
        let targets = visibleMarkers(in: window)
        for m in targets {
            let r = m.convert(m.shownRect, to: nil)
            let p = NSPoint(x: r.midX, y: r.midY)
            for click in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: click, pressure: 1) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        }
        return targets.count
    }
}
