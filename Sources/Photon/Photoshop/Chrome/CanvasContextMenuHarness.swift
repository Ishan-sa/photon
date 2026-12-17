import AppKit
import PhotonCore

extension PSHarness {
    /// Canvas context menu flags:
    ///   --ps-context-menu <tool>[:transform|:selection][@x,y]
    ///                                 builds the right-click menu for that tool (a PSTool raw value:
    ///                                 move, rectMarquee, brush, type, pen, crop…) and state (Free
    ///                                 Transform on the selected layers, or Select All) at the canvas
    ///                                 centre (or x,y canvas px) and prints its items: title, keys,
    ///                                 enabled, ticks and separators
    ///   --ps-context-pick "<title>"   then chooses that item (repeatable) and prints the result
    ///   --ps-context-click            then posts a real right-click there and prints what opened
    ///                                 (the menu is read and closed, or the brush picker shown)
    ///   --ps-context-ctrl-click       the same with a ⌃-click
    ///   --ps-right-click x,y          a right-click at a window point (top-left; the Layers panel's
    ///                                 menus): prints the menu that opens
    static func contextMenus(_ a: [String], session: DocumentSession) async {
        await canvasMenu(a, session: session)
        await rightClicks(a)
    }

    private static func canvasMenu(_ a: [String], session: DocumentSession) async {
        guard let spec = value(a, "--ps-context-menu"), let doc = session.active else { return }
        var rest = spec
        var at: CGPoint?
        if let i = rest.firstIndex(of: "@") {
            let n = rest[rest.index(after: i)...].split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { at = CGPoint(x: n[0], y: n[1]) }
            rest = String(rest[..<i])
        }
        let parts = rest.split(separator: ":").map(String.init)
        guard let tool = PSTool(rawValue: parts[0]) else { print("ps-context-menu: unknown tool \(parts[0])"); return }
        session.tool = tool
        if doc.transformState.isActive { doc.commitTransform() }        // a placed file's Free Transform
        if parts.contains("transform") { doc.beginFreeTransform() }
        if parts.contains("selection") { doc.selectAll() }
        try? await Task.sleep(for: .milliseconds(300))
        let p = at ?? CGPoint(x: doc.document.canvasRect.midX, y: doc.document.canvasRect.midY)
        let menu = CanvasContextMenuProbe.menu(doc, session: session, at: p)
        print("ps-context-menu:", spec, "→", CanvasContextMenuProbe.describe(menu))
        for it in menu.items { print("  ", it) }
        if case .items(let items) = menu {
            let m = CanvasContextMenu.nsMenu(items) { _ in }
            print("ps-context-menu: NSMenu", m.items.count, "rows;", m.items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.title)=\(CanvasContextMenuProbe.keys($0))" }.joined(separator: ", "))
        }
        for title in values(a, "--ps-context-pick") {
            let ok = CanvasContextMenuProbe.pick(title, doc: doc, session: session, at: p)
            try? await Task.sleep(for: .milliseconds(300))
            print("ps-context-pick:", title, ok ? "→ ran" : "→ NOT FOUND / DISABLED", "|", CanvasContextMenuProbe.state(doc, session))
        }
        if a.contains("--ps-context-click") {
            let r = await CanvasContextMenuProbe.rightClick(doc, at: p)
            print("ps-context-click:", r)
        }
        if a.contains("--ps-context-ctrl-click") {
            let r = await CanvasContextMenuProbe.rightClick(doc, at: p, control: true)
            print("ps-context-ctrl-click:", r)
        }
    }
}

extension PSHarness {
    static func rightClicks(_ a: [String]) async {
        // --ps-right-click x,y (window points, top-left): any view's context menu (the Layers panel's
        // rows, thumbnails and masks); prints the menu that opens, then closes it
        for spec in values(a, "--ps-right-click") {
            let n = spec.split(separator: ",").compactMap { Double($0) }
            guard n.count == 2 else { continue }
            print("ps-right-click:", spec, "→", await CanvasContextMenuProbe.rightClickWindow(at: CGPoint(x: n[0], y: n[1])))
        }
    }
}

/// Reads and drives canvas menus for the harness and the shortcut suite.
@MainActor enum CanvasContextMenuProbe {
    static func canvas(_ doc: DocumentModel) -> DocCanvasNSView? {
        DocCanvasNSView.live.allObjects.first { $0.doc === doc && $0.window != nil }
    }

    static func menu(_ doc: DocumentModel, session: DocumentSession, at p: CGPoint) -> CanvasMenu {
        let v = canvas(doc)?.mapping.toView(p) ?? .zero
        return CanvasContextMenu.menu(doc: doc, session: session, point: p, viewPoint: v)
    }

    static func describe(_ m: CanvasMenu) -> String {
        switch m {
        case .none: "no menu"
        case .brushPicker: "brush preset picker"
        case .items(let i): "\(i.filter { !$0.isSeparator }.count) items"
        }
    }

    static func keys(_ i: NSMenuItem) -> String {
        let f = i.keyEquivalentModifierMask
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
            + (i.keyEquivalent.unicodeScalars.first.map { $0.value >= 0xF704 && $0.value <= 0xF70F ? "F\($0.value - 0xF703)" : i.keyEquivalent.uppercased() } ?? "")
    }

    /// Chooses the enabled item titled `title`.
    @discardableResult
    static func pick(_ title: String, doc: DocumentModel, session: DocumentSession, at p: CGPoint) -> Bool {
        guard let it = menu(doc, session: session, at: p).items.first(where: { $0.title == title && !$0.isSeparator }), it.enabled else { return false }
        let v = canvas(doc)?.mapping.toView(p) ?? .zero
        return CanvasContextMenu.perform(it.id, doc: doc, session: session, point: p, viewPoint: v)
    }

    static func state(_ doc: DocumentModel, _ s: DocumentSession) -> String {
        var parts = ["tool=\(s.tool.rawValue)", "active=\(doc.activeLayer?.name ?? "-")"]
        if let t = doc.transformState.session {
            parts.append("transform=\(t.mode.rawValue) rotation=\(Int(t.box.rotation.rounded())) w=\(Int(t.box.width.rounded()))")
        } else {
            parts.append("transform=off")
        }
        parts.append("selection=\(doc.selection != nil)")
        if let b = doc.cropState.box { parts.append("crop=\(Int(b.width.rounded()))x\(Int(b.height.rounded()))") }
        parts.append("undo=\(doc.undoLabel ?? "-") zoom=\(doc.zoomLabel) revision=\(doc.revision)")
        return parts.joined(separator: " ")
    }

    /// A right-click at a point of the main window (points from its top-left): the titles of the
    /// menu that opens (any menu: SwiftUI's context menus too), which is then closed.
    static func rightClickWindow(at p: CGPoint) async -> String {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true }),
              let h = w.contentView?.bounds.height else { return "no window" }
        try? await Task.sleep(for: .milliseconds(300))
        var opened: [String]?
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let m = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                opened = m.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "—" : $0.title + ($0.isEnabled ? "" : " (disabled)") + ($0.state == .on ? " ✓" : "") }
                RunLoop.main.perform(inModes: [.eventTracking, .default, .common]) { m.cancelTrackingWithoutAnimation() }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        w.makeKey()
        let wp = NSPoint(x: p.x, y: h - p.y)
        for t in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let e = NSEvent.mouseEvent(with: t, location: wp, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                w.sendEvent(e)
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        return opened.map { "menu (\($0.filter { $0 != "—" }.count) items): " + $0.joined(separator: " | ") } ?? "no menu"
    }

    /// Posts a real right-click (rightMouseDown) at canvas point `p` to the canvas's window: the
    /// menu that opens is read and closed. Returns what opened and whether the document changed.
    static func rightClick(_ doc: DocumentModel, at p: CGPoint, control: Bool = false) async -> String {
        guard let v = canvas(doc), let w = v.window else { return "no canvas" }
        let wp = v.convert(v.mapping.toView(p), to: nil)
        let before = doc.revision
        var opened: [String]?
        CanvasContextMenu.onOpen = { m in
            opened = m.items.map { $0.isSeparatorItem ? "—" : $0.title + (m.items.contains($0) && !$0.isEnabled ? " (disabled)" : "") }
            RunLoop.main.perform(inModes: [.eventTracking, .default, .common]) { m.cancelTrackingWithoutAnimation() }
        }
        defer { CanvasContextMenu.onOpen = nil }
        PSBrushPicker.close()
        w.makeKey()
        let type: NSEvent.EventType = control ? .leftMouseDown : .rightMouseDown
        guard let down = NSEvent.mouseEvent(with: type, location: wp, modifierFlags: control ? [.control] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: control ? .leftMouseUp : .rightMouseUp, location: wp, modifierFlags: control ? [.control] : [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1) else { return "no event" }
        w.sendEvent(down)
        w.sendEvent(up)
        try? await Task.sleep(for: .milliseconds(250))
        let unchanged = doc.revision == before ? "document unchanged" : "DOCUMENT CHANGED"
        if let opened { return "menu opened (\(opened.filter { $0 != "—" }.count) items: \(opened.joined(separator: " | "))); \(unchanged)" }
        if PSBrushPicker.isShown { return "brush preset picker shown; \(unchanged)" }
        return "nothing opened; \(unchanged)"
    }
}
