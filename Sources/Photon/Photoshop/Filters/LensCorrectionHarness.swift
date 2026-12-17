import AppKit
import Foundation
import PhotonCore

/// Harness flags for Lens Correction's dialog (with `--ps-filter-dialog lens-correction` or
/// `--ps-filter-edit n` on a Lens Correction filter). They run once the dialog is open, before the
/// dialog's `--snapshot` and `--ps-filter-ok`; any of them waits for the lens-profile index first.
///
///   --ps-lens-tab auto|custom
///   --ps-lens-set k=v                profile=auto|none|"<name>"|file.lcp, geometric=, ca=, vignette-profile=,
///                                    auto-scale=, and the Custom keys (distortion=, angle=, edge=…); repeatable
///   --ps-lens-search make=…,model=…,lens=…   the Search Criteria
///   --ps-lens-load file.lcp          Load Profile…
///   --ps-lens-key "d a m h z cmd+="  posts real key events to the dialog's window
///   --ps-lens-drag x1,y1,x2,y2       a drag in the preview with the current tool (preview points, top-left)
///   --ps-lens-click x,y[,alt]        a click with the current tool (alt = Option-click)
///   --ps-lens-grid size[,#rrggbb]    the grid's Size and Color
///   --ps-lens-keycheck               D/A/M/H/Z go to the dialog, not the document; after OK, H on the
///                                    document picks the Hand again (closes the dialog with OK)
extension PSHarness {
    static func lensCorrection(_ a: [String], dialog dlg: SmartFilterDialog, session: DocumentSession) async {
        guard let ui = dlg.state.lens, a.contains(where: { $0.hasPrefix("--ps-lens") }) else { return }
        for _ in 0..<200 where ui.indexing { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(50))
        if let t = value(a, "--ps-lens-tab") { ui.tab = t.lowercased().hasPrefix("c") ? .custom : .auto }
        if let s = value(a, "--ps-lens-search"), let pairs = try? SmartFilterParams.pairs([s]) {
            for (k, v) in pairs {
                switch k {
                case "make": ui.make = v
                case "model": ui.model = v
                case "lens": ui.lens = v
                default: break
                }
            }
        }
        if let f = value(a, "--ps-lens-load") { ui.load(URL(fileURLWithPath: f)) }
        let sets = values(a, "--ps-lens-set")
        if !sets.isEmpty {
            do {
                let (profile, rest) = LensProfileOptions.extract(sets)
                let pairs = try SmartFilterParams.pairs(rest) + (profile.map { [("profile", $0)] } ?? [])
                let (opts, custom) = LensProfileOptions.split(pairs)
                var f = try SmartFilterParams.apply(custom, to: dlg.state.filter)
                f = try LensProfileOptions.apply(opts, to: f, context: ui.context, library: ui.library)
                dlg.state.filter = f
                if let p = f.lensProfile { ui.geometric = p.geometric; ui.chromatic = p.chromatic; ui.vignette = p.vignette; ui.autoScale = p.autoScale }
                dlg.apply()
            } catch { print("ps-lens-set:", error) }
        }
        if let g = value(a, "--ps-lens-grid") {
            let parts = g.split(separator: ",").map(String.init)
            if let n = Double(parts[0]) { ui.gridSize = n }
            if parts.count > 1, let c = LayersDemo.rgb(hex: parts[1]) { ui.gridColor = .init(red: c.r, green: c.g, blue: c.b) }
        }
        // keys, drags and clicks in the order given
        let side = LensCorrectionDialogLayout.side
        for (i, flag) in a.enumerated() where i + 1 < a.count {
            let spec = a[i + 1]
            switch flag {
            case "--ps-lens-key":
                for k in spec.split(separator: " ") { await postKey(String(k), to: dlg.panel) }
            case "--ps-lens-drag":
                let n = spec.split(separator: ",").compactMap { Double($0) }
                guard n.count == 4 else { continue }
                let p0 = CGPoint(x: n[0], y: n[1]), p1 = CGPoint(x: n[2], y: n[3])
                ui.pointer(.began, start: p0, at: p0, option: false, side: side)
                for j in 1...12 {
                    let t = CGFloat(j) / 12
                    ui.pointer(.changed, start: p0, at: CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t), option: false, side: side)
                }
                ui.pointer(.ended, start: p0, at: p1, option: false, side: side)
            case "--ps-lens-click":
                let parts = spec.split(separator: ",").map(String.init)
                guard parts.count >= 2, let x = Double(parts[0]), let y = Double(parts[1]) else { continue }
                let p = CGPoint(x: x, y: y), alt = parts.count > 2 && parts[2].hasPrefix("alt")
                ui.pointer(.began, start: p, at: p, option: alt, side: side)
                ui.pointer(.ended, start: p, at: p, option: alt, side: side)
            default: break
            }
        }
        if a.contains("--ps-lens-keycheck") { await keyCheck(dlg, ui: ui, session: session) }
        try? await Task.sleep(for: .milliseconds(300))          // the preview starts rendering the changes
        print("ps-lens:", "tab:", ui.tab.rawValue, "tool:", ui.tool.rawValue, "profiles:", ui.profiles?.count ?? -1,
              "matches:", ui.matches.prefix(3).map { "\($0.profile.displayName) [\($0.reason)]" },
              "criteria:", [ui.make, ui.model, ui.lens].map { $0.isEmpty ? "All" : $0 },
              "listed:", ui.listed.count, "profile:", dlg.state.filter.lensProfile.map { "\($0.summary) corrects \($0.activeParts)" } ?? "none",
              "angle:", dlg.state.filter.value("angle"), "distortion:", dlg.state.filter.value("distortion"),
              "grid:", ui.gridSize, ui.gridOffset, "zoom:", Int(dlg.state.zoom * 100), "notes:", ui.notes)
    }

    /// The dialog's keys stay in the dialog; the document's come back after it closes.
    private static func keyCheck(_ dlg: SmartFilterDialog, ui: LensCorrectionUIState, session: DocumentSession) async {
        func check(_ name: String, _ ok: Bool) { print("ps-lens-keycheck:", ok ? "PASS" : "FAIL", name) }
        session.tool = .move
        for (k, t) in [("a", LensCorrectionUIState.Tool.straighten), ("m", .moveGrid), ("h", .hand), ("z", .zoom), ("d", .removeDistortion)] {
            await postKey(k, to: dlg.panel)
            check("\(k.uppercased()) in the dialog picks \(t.label)", ui.tool == t)
        }
        check("the document's tool is untouched while the dialog has the keys", session.tool == .move)
        let z = dlg.state.zoom
        await postKey("cmd+=", to: dlg.panel)
        check("⌘+ zooms the dialog's preview", dlg.state.zoom > z)
        await postKey("cmd+0", to: dlg.panel)
        dlg.commit()
        try? await Task.sleep(for: .milliseconds(200))
        if let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
            await postKey("h", to: w)
            check("after OK, H on the document picks the Hand tool", session.tool == .hand)
            await postKey("v", to: w)
            check("after OK, V on the document picks the Move tool", session.tool == .move)
        }
    }

    /// Posts a key (e.g. "d", "cmd+=") to a window through the app's event queue, as a keyboard does.
    static func postKey(_ spec: String, to w: NSWindow) async {
        let combo = PSKeyCombo(spec)
        var mods: NSEvent.ModifierFlags = []
        if combo.command { mods.insert(.command) }
        if combo.shift { mods.insert(.shift) }
        if combo.option { mods.insert(.option) }
        if combo.control { mods.insert(.control) }
        guard case .char(let c) = combo.key else { return }
        let code = PSShortcutActions.baseCharacters.first { $0.value == c && $0.key < 65 }?.key ?? 0
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                                        isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(120))
    }
}
