import AppKit
import PhotonCore

/// Harness flags for the library side (Lightroom mode), run after the folder opens:
///   --lr-select a.jpg,b.jpg      select these photos (the first becomes current)
///   --lr-select-all
///   --lr-keys "3 shift+p 6 cmd+up ] x u ` right"   real key presses through the app's event queue
///   --lr-rate n  --lr-flag pick|reject|none  --lr-label red|…|none   on the selection
///   --lr-filter-flag pick[,none]  --lr-filter-rating '>=3'  --lr-filter-label red[,blue]
///   --lr-filter-kind raw[,virtualCopy]  --lr-filter-text IMG  --lr-filters-off  --lr-clear-filter
///   --lr-focus-search            ⌘F (cursor in the file name field)
///   --lr-toast-snapshot out.png  a snapshot right after the keys, while the message is up
///   --lr-wait ms                 wait before reporting (to see changes photon-cli makes meanwhile)
///   --lr-keys keys may be any letter, digit, = - , . / ' \\ ` [ ], space, tab, return, esc, delete,
///                home, end, f5–f8 and arrows, with shift+ cmd+ opt+ ctrl+ caps+ (e.g. "g cmd+b opt+cmd+1")
///   --lr-snap-after n:out.png    a snapshot after the n-th key (repeatable)
///   --lr-pins auto|always|selected|never   Show Pins   --lr-pin-menu  print the selected mask pin's right-click menu
///   --lr-sort <criterion>[:desc]  View ▸ Sort (captureTime, userOrder, rating, fileName…)   --lr-move a.jpg>b.jpg  drag a photo before another
///   --lr-nav fit|fill|1:1|3:1    a Navigator zoom preset   --lr-nav-click u,v  a click in the Navigator (0…1)
///   --lr-hover-preset <name>     the pointer over a preset in the Presets panel (Lightroom's hover preview)
///   --lr-edit-field <slider>     start typing into a Develop slider's value field (e.g. Exposure)
///   --lr-history-to-before n    History ▸ Copy History Step Settings to Before on step n (0 = the first)
///   --lr-open a,b,…              open these photos and/or folders together (as File ▸ Open or a drop), then Reopen
///   --lr-enhance …               Photo ▸ Enhance… (flags in EnhanceHarness.swift)
enum LibraryHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        func list(_ flag: String) -> [String] { value(flag)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? [] }
        guard a.contains(where: { $0.hasPrefix("--lr-") }) else { return }
        try? await Task.sleep(for: .milliseconds(400))       // XMP read, thumbnails

        if let paths = value("--lr-open") {
            model.open(urls: paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
            print("opened: title “\(model.title)” items \(model.items.map(\.id.lastPathComponent)) folders \(model.folders.count) reopen “\(model.lastOpenedName ?? "-")”")
            model.reopenLast()
            print("reopened: title “\(model.title)” items \(model.items.count)")
        }
        if a.contains("--lr-clear-filter") { model.clearFilter() }
        let names = list("--lr-select")
        if !names.isEmpty {
            let ids = names.compactMap { n in model.items.first { $0.id.lastPathComponent == n || $0.master.lastPathComponent == n }?.id }
            if let first = ids.first { model.select(first); model.selection = Set(ids) }
        }
        if a.contains("--lr-select-all") { model.selection = Set(model.visibleItems.map(\.id)) }
        // --lr-grid : G, the Library's grid;  --lr-quick exposure=+1,shadows=-20 : Quick Develop's arrows;  --lr-quick-auto : its Auto
        if a.contains("--lr-grid") { model.goToGrid() }
        for s in list("--lr-quick") {
            let p = s.split(separator: "=").map(String.init)
            if p.count == 2, let c = QuickDevelop.Control(rawValue: p[0]), let v = Double(p[1]) { model.quickNudge(c, by: v) }
        }
        if a.contains("--lr-quick-auto") {
            model.quickAuto(tone: true)
            for _ in 0..<600 where model.quickAutoRunning { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if let r = value("--lr-rate").flatMap(Int.init) { model.applyLibrary(.rating(r)) }
        if let f = value("--lr-flag").flatMap(PhotoFlag.init(rawValue:)) { model.applyLibrary(.flag(f)) }
        if let l = value("--lr-label").flatMap(ColorLabel.init(rawValue:)) { model.applyLibrary(.label(l)) }
        await EnhanceHarness.run(a, model: model)      // --lr-enhance…: Photo ▸ Enhance…

        // --lr-history-to-before n : History ▸ right-click step n (0 = the import) ▸ Copy History Step Settings to Before
        if let n = value("--lr-history-to-before").flatMap(Int.init) { model.copyHistoryStepToBefore(n) }
        // --lr-sort <criterion>[:desc] : View ▸ Sort;  --lr-move a.jpg>b.jpg : drag a.jpg before b.jpg (">" alone: to the end)
        if let v = value("--lr-sort") {
            let p = v.split(separator: ":").map(String.init)
            model.setSort(LibrarySortCriterion(rawValue: p[0]), ascending: p.count > 1 ? p[1] != "desc" : nil)
        }
        for i in a.indices where a[i] == "--lr-move" && i + 1 < a.count {
            let p = a[i + 1].split(separator: ">", omittingEmptySubsequences: false).map(String.init)
            func id(_ n: String) -> URL? { model.items.first { $0.id.lastPathComponent == n }?.id }
            if p.count == 2, let from = id(p[0]) { model.moveInUserOrder(from, before: id(p[1])) }
        }
        // --lr-pins auto|always|selected|never : Show Pins;  --lr-pin-menu : the menu a right-click on the selected mask's pin opens
        if let v = value("--lr-pins").flatMap(PinVisibility.init(rawValue:)) { model.pinVisibility = v }
        // --lr-nav fit|fill|1:1|<n:d> : a Navigator zoom preset;  --lr-nav-click u,v : a click in the Navigator (0…1 of the photo)
        if let z = value("--lr-nav").flatMap(NavigatorZoom.init) {
            for _ in 0..<30 where model.canvas.full.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
            model.applyNavigatorZoom(z)
        }
        if let c = value("--lr-nav-click") {
            let n = c.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { model.navigatorCenter(on: CGPoint(x: n[0], y: n[1])) }
        }
        // --lr-hover-preset <name> : the pointer over that preset (its look previews until --lr-hover-preset -)
        if let n = value("--lr-hover-preset") {
            model.hoverPreset((Preset.builtIns + PresetLibrary.shared.presets).first { $0.name == n })
            try? await Task.sleep(for: .milliseconds(300))
        }
        // --lr-edit-field Exposure : click into that slider's value field (then Tab, ⇧Tab, ↑, ↓ in --lr-keys)
        if let f = value("--lr-edit-field") {
            for _ in 0..<30 where ValueFieldChain.shared.orderNames.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            ValueFieldChain.shared.edit(named: f)
            try? await Task.sleep(for: .milliseconds(400))
        }
        if let keys = value("--lr-keys") {
            let snaps: [Int: String] = Dictionary(a.indices.filter { a[$0] == "--lr-snap-after" && $0 + 1 < a.count }.compactMap { i -> (Int, String)? in
                let p = a[i + 1].split(separator: ":", maxSplits: 1).map(String.init)
                return p.count == 2 ? Int(p[0]).map { ($0, p[1]) } : nil
            }, uniquingKeysWith: { $1 })
            for (i, k) in keys.split(separator: " ").map(String.init).enumerated() {
                press(k)
                try? await Task.sleep(for: .milliseconds(160))
                if a.contains("--lr-trace") { print("after \(k):", state(model)) }
                if a.contains("--lr-trace-fields") { print("fields:", ValueFieldChain.shared.orderNames.prefix(12)) }
                if let out = snaps[i + 1] {
                    try? await Task.sleep(for: .milliseconds(900))
                    Debug.snapshot(model, to: URL(fileURLWithPath: out))
                }
            }
            if let out = value("--lr-toast-snapshot") {
                try? await Task.sleep(for: .milliseconds(250))
                Debug.snapshot(model, to: URL(fileURLWithPath: out))
            }
        }

        let flags = list("--lr-filter-flag").compactMap(PhotoFlag.init(rawValue:))
        if !flags.isEmpty { model.updateFilter { $0.flags = Set(flags) } }
        if let r = value("--lr-filter-rating").flatMap(LibraryFilter.parseRating) { model.updateFilter { $0.ratingOperator = r.0; $0.rating = r.1 } }
        let labels = list("--lr-filter-label").compactMap(ColorLabel.init(rawValue:))
        if !labels.isEmpty { model.updateFilter { $0.labels = Set(labels) } }
        let kinds = list("--lr-filter-kind").compactMap(PhotoKind.init(rawValue:))
        if !kinds.isEmpty { model.updateFilter { $0.kinds = Set(kinds) } }
        if let t = value("--lr-filter-text") { model.updateFilter { $0.text = t } }
        if a.contains("--lr-filters-off") { model.toggleFilters() }
        if a.contains("--lr-focus-search") { model.catalog.focusSearch += 1 }

        try? await Task.sleep(for: .milliseconds(300 + (value("--lr-wait").flatMap(Int.init) ?? 0)))
        let c = model.catalog
        print("library: filter \(c.filtersEnabled ? "on" : "off"): \(c.filter.summary); showing \(model.visibleItems.count) of \(model.items.count);",
              "current:", model.current?.id.lastPathComponent ?? "none", "selected:", model.selection.count, "toast:", c.toast?.text ?? "-")
        print("lightroom:", state(model))
        print("pins:", model.visiblePins().map { p in
            "\(model.edit.layers.first { $0.id == p.id }?.name ?? "?")@\(String(format: "%.3f,%.3f", p.at.x, p.at.y))\(p.selected ? "*" : "")" }.joined(separator: " "),
              "show=\(model.pinVisibility.rawValue) over=\(model.pointerOverPhoto) selectedLayer=\(model.selectedLayer?.name ?? "-")")
        if a.contains("--lr-pin-menu"), let l = model.selectedLayer { for line in LRMenuDump.lines(LRContextMenu.maskPin(model, l)) { print("  pin menu: " + line) } }
        print("order: \(model.librarySort.criterion.rawValue) \(model.librarySort.ascending ? "asc" : "desc"):", model.visibleItems.map(\.id.lastPathComponent).joined(separator: " "))
        for item in model.items {
            let m = model.metadata(item.id)
            var extra = ""
            if m.quick { extra += " QC" }
            if !m.keywords.isEmpty { extra += " keywords=\(m.keywords)" }
            if let st = m.stack { extra += " stack=\(st.id.prefix(4))\(st.top ? "(top)" : "")\(st.collapsed ? " collapsed" : "")" }
            print("  \(model.visibleItems.contains(item) ? "•" : " ") \(item.id.lastPathComponent): \(m.rating)★ \(m.flag.rawValue) \(m.label.rawValue)\(extra)")
        }
    }

    /// The view state the Lightroom keys change, on one line.
    @MainActor static func state(_ m: LibraryModel) -> String {
        let ws = WorkspaceController.shared
        let e = m.edit
        return "module=\(m.module.rawValue) view=\(m.viewLayout.rawValue) tool=\(m.tool.rawValue) mode=\(m.mode) current=\(m.current?.id.lastPathComponent ?? "-") "
            + "sel=\(m.selection.count) shown=\(m.visibleItems.count) lights=\(m.lightsOut) full=\(m.fullPreview) info=\(m.infoOverlay) help=\(m.showShortcutsHelp) "
            + "chrome=\(ws.chrome) left=\(ws.layout.left.visible) right=\(ws.layout.right.visible) film=\(ws.layout.filmstripVisible) optbar=\(ws.layout.optionsBarVisible) "
            + "zoom=\(m.zoom.map { String(format: "%.2f", $0) } ?? "fit") before=\(m.showOriginal) clip=\(m.showClipping) qcview=\(m.catalog.showingQuickCollection) "
            + "filters=\(m.catalog.filtersEnabled) gridbar=\(m.gridFilterBar) slider=\(m.focusedSlider.flatMap(BasicSliderKeys.title) ?? "-") "
            + "exp=\(e.light.exposure) bw=\(e.light.isMonochrome) crop=\(String(format: "%.3f,%.3f,%.3f,%.3f", e.crop.x, e.crop.y, e.crop.w, e.crop.h)) ratio=\(e.crop.ratio.rawValue) "
            + "guide=\(m.cropGuide.rawValue)/\(m.cropGuideOrientation) rotate=\(String(format: "%.2f", e.transform.rotate)) pins=\(m.showPins) "
            + "layers=\(e.layers.count) overlay=\(m.showMaskOverlay)/\(m.maskOverlayColor) brush=\(Int(m.brushSize))/\(Int(m.brushHardness)) "
            + "items=\(m.items.count) sheet=\(m.keywordSheet?.rawValue ?? m.settingsSheet?.rawValue ?? (m.presetSheet ? "preset" : m.exportSheet ? "export" : "-")) "
            + "snapshots=\(m.currentID.map { m.snapshots(for: $0).count } ?? 0) toast=\(m.catalog.toast?.text ?? "-") "
            + "canvas=\(Int(m.canvas.view.width))x\(Int(m.canvas.view.height))/\(Int(m.canvas.full.width))x\(Int(m.canvas.full.height)) pan=\(Int(m.pan.width)),\(Int(m.pan.height)) "
            + "nav=\(m.navigatorZoom?.description ?? "-") navFrame=\(String(format: "%.2f,%.2f,%.2f,%.2f", m.navigatorVisible.minX, m.navigatorVisible.minY, m.navigatorVisible.width, m.navigatorVisible.height)) "
            + "hover=\(m.hoverPreview.flatMap { h in (Preset.builtIns + PresetLibrary.shared.presets).first { $0.id == h.preset }?.name } ?? "-") shownExp=\(m.shownSettings.light.exposure) shownContrast=\(m.shownSettings.light.contrast) "
            + "field=\(ValueFieldChain.shared.editingName ?? "-") contrast=\(e.light.contrast) "
            + "beforeExp=\(m.customBefore(m.currentID).map { String($0.light.exposure) } ?? "default")"
    }

    /// "3", "shift+p", "cmd+up", "]", "`", "left": a key down and up through the event queue.
    @MainActor static func press(_ spec: String, in window: NSWindow? = nil) {
        var parts = spec.lowercased().split(separator: "+").map(String.init)
        let key = parts.removeLast()
        var mods: NSEvent.ModifierFlags = []
        for m in parts {
            switch m {
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.command)
            case "opt": mods.insert(.option)
            case "caps": mods.insert(.capsLock)
            case "ctrl": mods.insert(.control)
            default: break
            }
        }
        var codes: [String: (UInt16, String)] = [
            "]": (30, "]"), "[": (33, "["), "`": (50, "`"), "=": (24, "="), "-": (27, "-"), ",": (43, ","), ".": (47, "."),
            "/": (44, "/"), "'": (39, "'"), "\\": (42, "\\"), "space": (49, " "), "tab": (48, "\t"), "return": (36, "\r"),
            "esc": (53, "\u{1B}"), "delete": (51, "\u{7F}"), "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"),
            "f5": (96, "\u{F708}"), "f6": (97, "\u{F709}"), "f7": (98, "\u{F70A}"), "f8": (100, "\u{F70B}"), "f12": (111, "\u{F70F}"),
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
        ]
        for (i, c) in LRKeyCode.digits.enumerated() { codes["\(i)"] = (c, "\(i)") }
        for (code, name) in LRKeyCode.names where name.count == 1 && name.first!.isLetter { codes[name.lowercased()] = (code, name.lowercased()) }
        guard let (code, ch) = codes[key],
              let w = window ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: mods.contains(.shift) ? ch.uppercased() : ch,
                                        charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }
}
