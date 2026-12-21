import AppKit
import PhotonCore
import SwiftUI

/// Harness flags for Photos mode's mouse behaviour (docs/photos-mode-interaction-audit.md):
///   --lr-context-menu grid|filmstrip|loupe|background|preset:<name>|snapshot|history|layer|histogram|curve|panel:<id>
///                                 prints that right-click menu (repeatable)
///   --lr-context-run "grid>Set Rating>★★★"   runs a menu item by its path (repeatable; `>` separates)
///   --lr-right-click x,y          a real right-click (window points, top-left origin): prints the menu that opens
///   --lr-click x,y[:2]            a real left click (or double-click) at a window point (repeatable)
///   --lr-mods opt|cmd|shift       modifiers held for --lr-click (posted through the queue; --lr-direct: straight to the window)
///   --lr-queue                    --lr-click through the app's event queue (its monitors see it: double-click resets)
///   --lr-drag x1,y1,x2,y2         a real left-button drag between window points (after the keys; repeatable)
///   --lr-hover x,y [--lr-hover-keys "up shift+up"]   the pointer over a slider, then keys (↑ / ↓ move it)
///   --lr-option                   ⌥ goes down (and stays): Lightroom's "Reset Tone" labels
///   --lr-grid-drag a.jpg>c.jpg[:after]   a drag of a.jpg before (after) c.jpg in the Grid, checks the bar + User Order
///   --lr-filmstrip-drag a.jpg>c.jpg[:after]   the same in the filmstrip (GridDragHarness; --lr-drag-hold snapshots mid-drag)
enum LRMouseHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func values(_ flag: String) -> [String] { a.indices.filter { a[$0] == flag && $0 + 1 < a.count }.map { a[$0 + 1] } }
        func value(_ flag: String) -> String? { values(flag).first }
        guard a.contains(where: { $0.hasPrefix("--lr-") }) else { return }
        try? await Task.sleep(for: .milliseconds(300))
        // --lr-default key=int : an app setting (a panel's tab) before anything else
        for kv in values("--lr-default") {
            let p = kv.split(separator: "=").map(String.init)
            if p.count == 2, let n = Int(p[1]) { UserDefaults.standard.set(n, forKey: p[0]) }
        }
        if a.contains("--lr-print-curve") { print("rgb curve:", model.edit.toneCurve.rgb.map { "\(Int($0.x)),\(Int($0.y))" }) }

        for target in values("--lr-context-menu") {
            print("context menu \(target):")
            for line in LRMenuDump.lines(menu(target, model: model)) { print("  " + line) }
        }
        for spec in values("--lr-context-run") {
            let parts = spec.split(separator: ">").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let target = parts.first else { continue }
            let ok = LRMenuDump.run(menu(target, model: model), path: Array(parts.dropFirst()))
            print("context run \(spec):", ok ? "ok" : "NOT FOUND")
            try? await Task.sleep(for: .milliseconds(400))
        }
        let mods: NSEvent.ModifierFlags = switch value("--lr-mods") {
        case "opt": .option
        case "cmd": .command
        case "shift": .shift
        default: []
        }
        if a.contains("--lr-option") {
            flags(.option)
            try? await Task.sleep(for: .milliseconds(400))
            print("option held:", ModifierState.shared.option)
        }
        for spec in values("--lr-click") {
            let parts = spec.split(separator: ":")
            let n = parts[0].split(separator: ",").compactMap { Double($0) }
            guard n.count == 2 else { continue }
            await click(at: CGPoint(x: n[0], y: n[1]), count: parts.count > 1 ? Int(parts[1]) ?? 1 : 1, mods: mods)
            try? await Task.sleep(for: .milliseconds(700))
            print("after click \(spec):", LibraryHarness.state(model))
        }
        // --lr-grid-badge flag|star:N|rotate-left|rotate-right|develop|keywords : what a click on that badge of the
        // current photo's grid cell does (SwiftUI taps inside the grid's scroll view don't take posted clicks)
        for spec in values("--lr-grid-badge") {
            guard let cur = model.current else { continue }
            let act = GridCellActions(model: model, item: cur)
            let p = spec.split(separator: ":")
            switch p[0] {
            case "flag": act.flag()
            case "star": act.rate(p.count > 1 ? Int(p[1]) ?? 1 : 1)
            case "rotate-left": act.rotate(clockwise: false)
            case "rotate-right": act.rotate(clockwise: true)
            case "develop": act.develop()
            case "keywords": act.keywords()
            default: continue
            }
            try? await Task.sleep(for: .milliseconds(500))
            let m = model.metadata(cur.id)
            print("grid badge \(spec): \(m.rating)★ \(m.flag.rawValue) turns=\(model.settings(for: cur.id).quarterTurns) module=\(model.module.rawValue) sheet=\(model.keywordSheet?.rawValue ?? "-")")
        }
        // --lr-hover x,y --lr-hover-keys "up shift+up" : the pointer over a slider, then the arrow keys
        if let hv = value("--lr-hover"), let w = window {
            let n = hv.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { HoveredSlider.harnessPoint = CGPoint(x: n[0], y: n[1]) }
            print("hovering a slider:", HoveredSlider.marker(in: w) != nil)
            for k in (value("--lr-hover-keys") ?? "").split(separator: " ") {
                LibraryHarness.press(String(k))
                try? await Task.sleep(for: .milliseconds(200))
            }
            HoveredSlider.harnessPoint = nil
            print("after hover keys:", LibraryHarness.state(model))
        }
        for spec in values("--lr-drag") {
            let n = spec.split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { continue }
            await drag(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), mods: mods)
            print("after drag \(spec):", LibraryHarness.state(model))
        }
        if a.contains("--lr-print-curve") { print("rgb curve after:", model.edit.toneCurve.rgb.map { "\(Int($0.x)),\(Int($0.y))" }) }
        if a.contains("--lr-print-collapsed") {
            let l = WorkspaceController.shared.layout
            print("collapsed right:", l.right.panels.filter { l.collapsed.contains($0) }, "solo:", PanelHeaderMenu.isSolo(.right))
        }
        await GridDragHarness.run(a, model: model)
        if let p = value("--lr-right-click") {
            let n = p.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { await rightClick(at: CGPoint(x: n[0], y: n[1])) }
        }
    }

    /// ⌥ (or any modifiers) going down, as the keyboard sends it; [] lets go.
    @MainActor static func flags(_ f: NSEvent.ModifierFlags) {
        guard let w = window, let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: f,
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                                       keyCode: 58) else { return }
        NSApp.postEvent(e, atStart: false)
    }

    /// The menu for a harness target name.
    @MainActor static func menu(_ target: String, model m: LibraryModel) -> [LRMenuItem] {
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "grid", "filmstrip", "loupe":
            guard let cur = m.current else { return [] }
            return LRContextMenu.photo(m, cur, place: LRMenuPlace(rawValue: parts[0]) ?? .grid)
        case "background": return LRContextMenu.background()
        case "preset":
            let name = parts.count > 1 ? parts[1] : ""
            guard let p = (Preset.builtIns + PresetLibrary.shared.presets).first(where: { $0.name == name })
                ?? PresetLibrary.shared.presets.first ?? Preset.builtIns.first else { return [] }
            return LRContextMenu.preset(m, p, rename: { print("preset rename asks for a name") }, delete: { print("preset delete asks") })
        case "snapshot":
            guard let id = m.currentID, let s = m.snapshots(for: id).first else { return [] }
            return LRContextMenu.snapshot(m, s.id, delete: { print("snapshot delete asks") })
        case "history":
            let h = m.currentID.flatMap { m.history[$0] } ?? EditHistory()
            let index = parts.count > 1 ? Int(parts[1]) ?? 0 : max(0, h.position - 1)
            return LRContextMenu.history(m, step: index, count: h.count)
        case "layer":
            guard let l = m.selectedLayer ?? m.edit.layers.last else { return [] }
            return LRContextMenu.layer(m, l, rename: { print("layer rename asks for a name") })
        case "histogram": return LRContextMenu.histogram(m)
        case "curve":
            // curve[:x,y] on the RGB point curve, as if it were 200 points wide
            let n = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
            let pts = Binding(get: { m.edit.toneCurve.rgb }, set: { v in var e = m.edit; e.toneCurve.rgb = v; m.edit = e })
            return CurveEditor(model: m, points: pts).menu(at: n.count == 2 ? CGPoint(x: n[0], y: n[1]) : .zero, side: 200)
        case "panel":
            let id = parts.count > 1 ? parts[1] : PanelID.basic
            guard case .docked(let side, _) = WorkspaceController.shared.layout.placement(of: id) else { return [] }
            return PanelHeaderMenu.items(side: side, id: id)
        default: return []
        }
    }

    /// Posts a left click (count 2: a double-click) through the app's event queue.
    @MainActor static func click(at p: CGPoint, count: Int, mods: NSEvent.ModifierFlags = []) async {
        guard let w = window else { return }
        w.makeKey()
        let h = w.contentView?.bounds.height ?? 0
        if ProcessInfo.processInfo.environment["PHOTON_TRACE_MOUSE"] != nil, let cv = w.contentView {
            let hit = cv.hitTest(cv.convert(NSPoint(x: p.x, y: h - p.y), from: nil))
            print("click hit:", hit.map { "\(type(of: $0)) \($0.frame)" } ?? "nil")
        }
        // the pointer arrives first, as a mouse's would (hover-driven views need it)
        if let mv = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: p.x, y: h - p.y), modifierFlags: mods,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            w.sendEvent(mv)
        }
        for c in 1...max(1, count) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: h - p.y), modifierFlags: mods,
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: c, pressure: 1) {
                    // straight to the window, like --drag: SwiftUI's gestures skip queued clicks on a window that isn't key
                    // (--lr-direct: with the modifiers too, for SwiftUI's taps on Grid and filmstrip cells)
                    let direct = mods.isEmpty || CommandLine.arguments.contains("--lr-direct")
                    if direct, !CommandLine.arguments.contains("--lr-queue") { w.sendEvent(e) } else { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(30))           // a press lasts a moment
                }
            }
        }
    }

    /// A left-button drag between window points (top-left origin), in ten steps.
    @MainActor static func drag(from a: CGPoint, to b: CGPoint, mods: NSEvent.ModifierFlags = []) async {
        guard let w = window else { return }
        w.makeKey()
        let h = w.contentView?.bounds.height ?? 0
        func send(_ type: NSEvent.EventType, _ p: CGPoint) {
            guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: h - p.y), modifierFlags: mods,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            if mods.isEmpty, !CommandLine.arguments.contains("--lr-queue") { w.sendEvent(e) } else { NSApp.postEvent(e, atStart: false) }
        }
        send(.leftMouseDown, a)
        for t in stride(from: 0.1, through: 1.0, by: 0.1) {
            try? await Task.sleep(for: .milliseconds(20))
            send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        send(.leftMouseUp, b)
        try? await Task.sleep(for: .milliseconds(400))
    }

    /// A right-click at a window point; prints the menu AppKit opens there, then closes it.
    @MainActor static func rightClick(at p: CGPoint) async {
        guard let w = window else { return }
        let h = w.contentView?.bounds.height ?? 0
        var opened = false
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            guard let menu = n.object as? NSMenu, !opened else { return }
            opened = true
            MainActor.assumeIsolated {
                print("right-click menu at \(Int(p.x)),\(Int(p.y)):")
                for line in lines(menu) { print("  " + line) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { menu.cancelTracking() }
        }
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: h - p.y), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        try? await Task.sleep(for: .milliseconds(1500))
        NotificationCenter.default.removeObserver(token)
        if !opened { print("right-click at \(Int(p.x)),\(Int(p.y)): no menu") }
    }

    @MainActor static func lines(_ menu: NSMenu, depth: Int = 0) -> [String] {
        let pad = String(repeating: "  ", count: depth)
        return menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return [pad + "---"] }
            let check = item.state == .on ? "[x] " : ""
            let off = item.isEnabled ? "" : " (disabled)"
            if let sub = item.submenu { return [pad + item.title + " ▸" + off] + lines(sub, depth: depth + 1) }
            return [pad + check + item.title + off]
        }
    }

    @MainActor static var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }
}
