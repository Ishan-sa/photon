import AppKit
import PhotonCore
import SwiftUI

/// Window ▸ Arrange ▸ Float in Window: documents in windows of their own, kept in step with the session's
/// `windows.floating`. They stay above the main window, which keeps the panels, and move along with it.
@MainActor final class DocFloats: NSObject, NSWindowDelegate {
    static let shared = DocFloats()
    private(set) var panels: [UUID: NSPanel] = [:]
    private var session: DocumentSession { .shared }
    private var watching = false

    /// A document's window takes the keyboard when it is clicked; an automated run's never does.
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { !QuietRun.on }
        override var canBecomeMain: Bool { false }                 // sheets and dialogs belong to the main window
    }

    func sync() {
        let wanted = session.windows.floating.map(\.id)
        for (id, p) in panels where !wanted.contains(id) {
            panels[id] = nil
            p.parent?.removeChildWindow(p)
            p.delegate = nil
            p.orderOut(nil)
            p.contentView = nil
        }
        guard !wanted.isEmpty else { return }
        let shows = WorkspaceController.shared.mode == .photoshop
        for id in wanted {
            let p = panels[id] ?? make(id)
            if shows, !p.isVisible, let main = WorkspaceController.mainWindow { main.addChildWindow(p, ordered: .above) }
            else if !shows, p.isVisible { p.parent?.removeChildWindow(p); p.orderOut(nil) }
        }
        watch()
    }

    /// In Photos they are out of the way.
    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking { _ = WorkspaceController.shared.mode } onChange: {
            Task { @MainActor in self.watching = false; self.sync() }
        }
    }

    private func make(_ id: UUID) -> NSPanel {
        let area = self.area, n = panels.count
        let all = DocWindows.places(n + 1, cascade: true, in: CGRect(origin: .zero, size: area.size))
        let r = all.last ?? CGRect(x: 0, y: 0, width: 700, height: 500)
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.setFrame(onScreen(r, area), display: false)
        p.isFloatingPanel = false
        p.level = .normal
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.backgroundColor = NSColor(white: 0.12, alpha: 1)
        p.minSize = NSSize(width: 240, height: 200)
        p.identifier = NSUserInterfaceItemIdentifier("photon.document.\(id)")
        p.contentView = NSHostingView(rootView: DocFloatView(session: session, group: id))
        p.delegate = self
        panels[id] = p
        return p
    }

    /// Where the main window shows documents, on the screen: floating windows are laid out over it.
    private var area: NSRect {
        if let r = DocPaneAnchor.main?.onScreen, r.width > 300, r.height > 250 { return r }
        return WorkspaceController.mainWindow?.frame.insetBy(dx: 60, dy: 60) ?? NSRect(x: 100, y: 100, width: 1000, height: 700)
    }
    /// `r` in an area counted from its top left, as a frame on the screen.
    private func onScreen(_ r: CGRect, _ area: NSRect) -> NSRect { NSRect(x: area.minX + r.minX, y: area.maxY - r.maxY, width: r.width, height: r.height) }

    /// Cascade, and Tile for floating windows.
    func place(cascade: Bool) {
        let list = session.windows.floating.compactMap { panels[$0.id] }, area = area
        for (p, r) in zip(list, DocWindows.places(list.count, cascade: cascade, in: CGRect(origin: .zero, size: area.size))) { p.setFrame(onScreen(r, area), display: true) }
    }

    /// A tab let go outside its window: its new window under the pointer.
    func move(_ id: UUID, under q: CGPoint) {
        guard let p = panels[id] else { return }
        p.setFrameTopLeftPoint(NSPoint(x: q.x - 60, y: q.y + 14))
        if let s = NSScreen.screens.first(where: { $0.frame.contains(q) }) { p.setFrame(p.constrainFrameRect(p.frame, to: s), display: true) }
    }

    /// The window of the active document comes to the front, with the keyboard; nil: the main one.
    func front(_ id: UUID?) {
        guard !panels.isEmpty else { return }
        let main = WorkspaceController.mainWindow
        if let id, let p = panels[id], p.isVisible {
            if main?.childWindows?.last !== p { main?.removeChildWindow(p); main?.addChildWindow(p, ordered: .above) }
            if !QuietRun.on, NSApp.isActive, !p.isKeyWindow { p.makeKey() }
        } else if id == nil, !QuietRun.on, NSApp.isActive, let k = NSApp.keyWindow, panels.values.contains(where: { $0 === k }) { main?.makeKey() }
    }

    func title(_ id: UUID, _ t: String) { if panels[id]?.title != t { panels[id]?.title = t } }

    private func id(_ w: Any?) -> UUID? { panels.first { $0.value === w as AnyObject? }?.key }

    func windowDidBecomeKey(_ n: Notification) {
        guard let g = id(n.object), session.activeView.map({ session.windows.group(of: $0.id) != g }) ?? true,
              let v = session.view(session.windows[g].panes.first?.front) else { return }
        session.activate(v)
    }

    /// Its documents close as their tabs do, asking for unsaved changes.
    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard let g = id(w) else { return true }
        for v in session.windows[g].windows.compactMap(session.view) { guard session.close(v) else { break } }
        return false                                                // it goes with its last document
    }
}

private struct DocFloatView: View {
    @Bindable var session: DocumentSession
    let group: UUID
    var body: some View {
        let v = session.view(session.windows[group].panes.first?.front)
        DocPanesView(session: session, group: group)
            .background(PSLook.deep)
            .preferredColorScheme(.dark)
            .onChange(of: v.map { "\(session.title($0)) @ \($0.zoomLabel)" } ?? "", initial: true) { _, t in DocFloats.shared.title(group, t) }
    }
}

/// Where a window's panes are on the screen, for tabs dragged from one window to another.
struct DocPaneAnchor: NSViewRepresentable {
    let group: UUID?
    let frames: [UUID: CGRect]

    final class Anchor: NSView {
        var group: UUID?
        var frames: [UUID: CGRect] = [:]
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var onScreen: NSRect? { window.map { $0.convertToScreen(convert(bounds, to: nil)) } }
        func screen(_ p: CGPoint) -> CGPoint? { window?.convertPoint(toScreen: convert(p, to: nil)) }
        func pane(at p: CGPoint) -> UUID? {
            guard let window, window.isVisible else { return nil }
            let q = convert(window.convertPoint(fromScreen: p), from: nil)
            return frames.first { $0.value.contains(q) }?.key
        }
    }
    private static let all = NSHashTable<Anchor>.weakObjects()
    static var main: Anchor? { all.allObjects.first { $0.group == nil && $0.window != nil } }

    func makeNSView(context: Context) -> Anchor { let v = Anchor(); Self.all.add(v); return v }
    func updateNSView(_ v: Anchor, context: Context) { v.group = group; v.frames = frames }

    enum Target {
        /// Along its own tab bar, into another pane, or out into a window of its own at a point of the screen.
        case bar, pane(UUID), out(CGPoint), none
        var pane: UUID? { if case .pane(let p) = self { p } else { nil } }
    }
    static func target(of view: UUID, in own: UUID, _ g: DragGesture.Value, _ group: UUID?) -> Target {
        guard let me = all.allObjects.first(where: { $0.group == group && $0.window != nil }), let p = me.screen(g.location) else { return .none }
        // the bar, and a little above and below it
        if let f = me.frames[own], g.location.x >= f.minX, g.location.x <= f.maxX, g.location.y > f.minY - 24, g.location.y < f.minY + 52 { return .bar }
        // floating windows are over the main one
        let order = (DocFloats.shared.panels.values.first?.parent?.childWindows ?? []).reversed().compactMap { w in all.allObjects.first { $0.window === w } } + [main].compactMap { $0 }
        for a in order {
            if let to = a.pane(at: p) {
                guard to == own else { return .pane(to) }
                return alone(view) ? .none : .out(p)               // pulled off its bar
            }
            if a.window?.frame.contains(p) == true { return .none }          // its title bar, or the panels
        }
        return alone(view) ? .none : .out(p)
    }
    /// The only tab of a floating window: there is nothing to pull it out of.
    private static func alone(_ v: UUID) -> Bool { let w = DocumentSession.shared.windows; return w.group(of: v).map { w[$0].windows.count == 1 } ?? false }
}
