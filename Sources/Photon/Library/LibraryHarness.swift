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
enum LibraryHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        func list(_ flag: String) -> [String] { value(flag)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? [] }
        guard a.contains(where: { $0.hasPrefix("--lr-") }) else { return }
        try? await Task.sleep(for: .milliseconds(400))       // XMP read, thumbnails

        if a.contains("--lr-clear-filter") { model.clearFilter() }
        let names = list("--lr-select")
        if !names.isEmpty {
            let ids = names.compactMap { n in model.items.first { $0.id.lastPathComponent == n || $0.master.lastPathComponent == n }?.id }
            if let first = ids.first { model.select(first); model.selection = Set(ids) }
        }
        if a.contains("--lr-select-all") { model.selection = Set(model.visibleItems.map(\.id)) }
        if let r = value("--lr-rate").flatMap(Int.init) { model.applyLibrary(.rating(r)) }
        if let f = value("--lr-flag").flatMap(PhotoFlag.init(rawValue:)) { model.applyLibrary(.flag(f)) }
        if let l = value("--lr-label").flatMap(ColorLabel.init(rawValue:)) { model.applyLibrary(.label(l)) }

        if let keys = value("--lr-keys") {
            for k in keys.split(separator: " ").map(String.init) {
                press(k)
                try? await Task.sleep(for: .milliseconds(120))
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
        for item in model.items {
            let m = model.metadata(item.id)
            print("  \(model.visibleItems.contains(item) ? "•" : " ") \(item.id.lastPathComponent): \(m.rating)★ \(m.flag.rawValue) \(m.label.rawValue)")
        }
    }

    /// "3", "shift+p", "cmd+up", "]", "`", "left": a key down and up through the event queue.
    @MainActor static func press(_ spec: String) {
        var parts = spec.lowercased().split(separator: "+").map(String.init)
        let key = parts.removeLast()
        var mods: NSEvent.ModifierFlags = []
        for m in parts {
            switch m {
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.command)
            case "opt": mods.insert(.option)
            case "caps": mods.insert(.capsLock)
            default: break
            }
        }
        let codes: [String: (UInt16, String)] = [
            "0": (29, "0"), "1": (18, "1"), "2": (19, "2"), "3": (20, "3"), "4": (21, "4"), "5": (23, "5"),
            "6": (22, "6"), "7": (26, "7"), "8": (28, "8"), "9": (25, "9"), "]": (30, "]"), "[": (33, "["),
            "p": (35, "p"), "x": (7, "x"), "u": (32, "u"), "`": (50, "`"), "t": (17, "t"), "l": (37, "l"), "f": (3, "f"),
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
        ]
        guard let (code, ch) = codes[key],
              let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: mods.contains(.shift) ? ch.uppercased() : ch,
                                        charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }
}
