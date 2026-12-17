import AppKit
import SwiftUI

/// A mouse event from `MouseTracker`.
struct TrackedMouse {
    /// In the window's SwiftUI global space (top-left origin of its content view).
    var location: CGPoint
    /// From where the press started.
    var translation: CGSize
    /// On screen (AppKit, bottom-left origin).
    var screen: CGPoint
    /// In window coordinates, and the window, for mapping into another view.
    var windowPoint: CGPoint
    weak var window: NSWindow?

    /// The point in `view`'s own space, top-left origin.
    func location(in view: NSView) -> CGPoint {
        let p = view.convert(windowPoint, from: nil)
        return CGPoint(x: p.x, y: view.isFlipped ? p.y : view.bounds.height - p.y)
    }
}

/// An empty AppKit view filling a SwiftUI view, so AppKit points can be mapped into its space.
struct CoordinateAnchor: NSViewRepresentable {
    let register: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = PassThroughView()
        register(v)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// An AppKit surface for drags, clicks and a cursor: panel headers and resize edges. Unlike a
/// SwiftUI gesture it takes the first click in a window that isn't focused (Photoshop lets you
/// grab a panel straight away) and its cursor rect is exact.
struct MouseTracker: NSViewRepresentable {
    var cursor: NSCursor?
    /// Movement before a press becomes a drag.
    var threshold: CGFloat = 3
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDrag: ((TrackedMouse) -> Void)?
    var onEnd: ((TrackedMouse) -> Void)?
    /// The right-click (and ⌃-click) menu, built when it opens.
    var menu: (@MainActor () -> [LRMenuItem])?
    /// Where a press starts, in the tracker's own points (top-left origin).
    var onPress: ((CGPoint) -> Void)?
    /// The pointer moving over the tracker (its own points, top-left), nil when it leaves.
    var onMove: ((CGPoint?) -> Void)?

    func makeNSView(context: Context) -> TrackerView { TrackerView() }

    func updateNSView(_ v: TrackerView, context: Context) {
        v.tracker = self
        v.window?.invalidateCursorRects(for: v)
    }

    final class TrackerView: NSView {
        var tracker: MouseTracker?
        private var start: NSPoint?
        private var dragging = false
        private var area: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            if let c = tracker?.cursor { addCursorRect(bounds, cursor: c) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
            if tracker?.onMove != nil { options.insert(.mouseMoved) }
            let a = NSTrackingArea(rect: bounds, options: options, owner: self)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { tracker?.onHover?(true) }
        override func mouseExited(with event: NSEvent) {
            if !dragging { tracker?.onHover?(false); tracker?.onMove?(nil) }
        }
        override func mouseMoved(with event: NSEvent) { tracker?.onMove?(local(event)) }

        /// The event's point in this view, top-left origin.
        private func local(_ e: NSEvent) -> CGPoint {
            let p = convert(e.locationInWindow, from: nil)
            return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let items = tracker?.menu?() else { return super.menu(for: event) }
            return LRMenuNS.menu(items)
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control), !event.modifierFlags.contains(.option), let m = menu(for: event), tracker?.menu != nil {
                NSMenu.popUpContextMenu(m, with: event, for: self)       // ⌃-click: the Mac's other right-click
                return
            }
            start = event.locationInWindow
            tracker?.onPress?(local(event))
            if ProcessInfo.processInfo.environment["PHOTON_TRACE_MOUSE"] != nil { print("tracker down", frame, event.locationInWindow) }
            dragging = false
            if event.clickCount == 2 { tracker?.onDoubleClick?() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let p = event.locationInWindow
            if !dragging, hypot(p.x - start.x, p.y - start.y) < (tracker?.threshold ?? 3) { return }
            dragging = true
            tracker?.onDrag?(mouse(event))
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil; dragging = false }
            if dragging {
                tracker?.onEnd?(mouse(event))
                let inside = bounds.contains(convert(event.locationInWindow, from: nil))
                if !inside { tracker?.onHover?(false) }
            } else if event.clickCount == 1 {
                tracker?.onClick?()
            }
        }

        private func mouse(_ e: NSEvent) -> TrackedMouse {
            let w = e.locationInWindow, s = start ?? w
            var global = CGPoint(x: w.x, y: w.y)
            if let host = window?.contentView {
                let p = host.convert(w, from: nil)
                global = CGPoint(x: p.x, y: host.isFlipped ? p.y : host.bounds.height - p.y)
            }
            let screen = window?.convertPoint(toScreen: w) ?? w
            return TrackedMouse(location: global, translation: CGSize(width: w.x - s.x, height: -(w.y - s.y)), screen: screen,
                                windowPoint: w, window: window)
        }
    }
}
