import AppKit
import PhotonCore

/// Harness flags for the Keyword List panel, done in order after the folder opens. Use
/// PHOTON_LIBRARY_DIR=<scratch>.
///   --lr-kw-select a.jpg,b.jpg       select photos
///   --lr-kw-type "Places > Dubai, x" the Keywording field
///   --lr-kw-create "Name[<Parent][=syn, syn][:photos]"  Create Keyword Tag (on the selected photos too)
///   --lr-kw-rename Old=New  --lr-kw-move "Name[<Parent]"  --lr-kw-delete Name  --lr-kw-purge
///   --lr-kw-toggle Name              the tick beside it
///   --lr-kw-show Name                the arrow beside it (waits for its photos)
///   --lr-kw-all                      All Photographs
///   --lr-kw-undo  --lr-kw-redo
///   --lr-kw-close Name  --lr-kw-filter text  --lr-kw-pick Name (click its row)
///   --lr-kw-import f.txt  --lr-kw-export f.txt
///   --lr-kw-dialog create|Name       open the dialog (its snapshot: out.sheet.png)
///   --lr-kw-find text                the Library Filter's text (blank: none)
///   --lr-kw-set Name                 the panel's Keyword Set pop-up
///   --lr-kw-save-set "Name=a|b||d"   Edit Set…: a new set, or a set's keywords    --lr-kw-sheet edit|shortcut   open its dialog
///   --lr-kw-shortcut "a, b"          Set Keyword Shortcut… (blank: none)
///   --lr-kw-keys "opt+1 shift+k"     real key presses, in turn with the rest       --lr-kw-numbers   ⌥ held
///   --lr-kw-menu                     print the Metadata menu and its submenus
///   --lr-kw-sets                     print the set shown, its ticks, the sets, the recent ones and the shortcut
///   --lr-kw-dump                     print the rows, ticks and the photos' keywords
enum KeywordsHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard a.contains(where: { $0.hasPrefix("--lr-kw-") }) else { return }
        let k = m.keywords, c = m.collections
        if m.module != .library { m.goToGrid() }
        for _ in 0..<200 where !k.isCounted { try? await Task.sleep(for: .milliseconds(50)) }
        func settle() async {
            for _ in 0..<200 where k.working > 0 || c.isReading { try? await Task.sleep(for: .milliseconds(30)) }
            c.refresh(m)
            for _ in 0..<200 where c.isReading { try? await Task.sleep(for: .milliseconds(30)) }
            try? await Task.sleep(for: .milliseconds(200))
        }
        func split(_ s: String) -> (String, String?) {
            let p = s.split(separator: "<", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return (p[0], p.count > 1 ? p[1] : nil)
        }
        for (i, flag) in a.enumerated() where flag.hasPrefix("--lr-kw-") {
            let v = i + 1 < a.count ? a[i + 1] : ""
            switch flag {
            case "--lr-kw-select":
                let names = v.split(separator: ",").map(String.init), ids = m.items.map(\.id).filter { names.contains($0.lastPathComponent) }
                if let f = ids.first { m.select(f); m.selection = Set(ids) }
            case "--lr-kw-type": let w = k.take(v, model: m); if !w.isEmpty { m.applyLibrary(.addKeywords(w)) }
            case "--lr-kw-create":
                let on = v.hasSuffix(":photos"), s = (on ? String(v.dropLast(7)) : v).split(separator: "=", maxSplits: 1).map(String.init), (n, p) = split(s[0])
                k.create(KeywordTag(n, parent: p, synonyms: s.count > 1 ? LibraryMetadata.parseKeywords(s[1]) : []), onPhotos: on, model: m)
            case "--lr-kw-rename":
                let s = v.split(separator: "=").map(String.init)
                var t = k.list[s[0]] ?? KeywordTag(s[0]); t.name = s[1]
                k.edit(s[0], to: t, model: m)
            case "--lr-kw-move": let (n, p) = split(v); k.move(n, into: p, model: m)
            case "--lr-kw-delete": k.delete(v, model: m)
            case "--lr-kw-purge": k.purge(model: m)
            case "--lr-kw-toggle": k.toggle(v, model: m)
            case "--lr-kw-show":
                let n = c.evaluations
                k.show(v, model: m)
                for _ in 0..<200 where c.evaluations == n { try? await Task.sleep(for: .milliseconds(30)) }
            case "--lr-kw-all": c.leave(model: m); try? await Task.sleep(for: .milliseconds(600))
            case "--lr-kw-undo": m.undoLast()
            case "--lr-kw-redo": m.redoLast()
            case "--lr-kw-close": k.closed.insert(v.lowercased())
            case "--lr-kw-filter": k.filter = v
            case "--lr-kw-pick": k.selected = v
            case "--lr-kw-import": k.importList(URL(fileURLWithPath: v), model: m)
            case "--lr-kw-export": k.export(to: URL(fileURLWithPath: v), model: m)
            case "--lr-kw-find": m.updateFilter { $0.text = v }
            case "--lr-kw-set": k.sets.show(v, model: m)
            case "--lr-kw-save-set":
                let p = v.split(separator: "=", maxSplits: 1).map(String.init)
                if let why = k.sets.save(p[0], was: k.sets.sets[p[0]]?.name, places: p[1].components(separatedBy: "|"), model: m) { print("save set:", why) }
            case "--lr-kw-sheet": k.sets.dialog = KeywordSetDialog(rawValue: v)
            case "--lr-kw-shortcut": if let why = k.sets.setShortcut(v, model: m) { print("shortcut:", why) }
            case "--lr-kw-numbers": k.sets.showsNumbers = true
            case "--lr-kw-keys":
                for key in v.split(separator: " ") {
                    LibraryHarness.press(String(key))
                    try? await Task.sleep(for: .milliseconds(200))
                    print("  \(key):", m.catalog.toast?.text ?? "")
                }
            case "--lr-kw-menu":
                guard let menu = NSApp.mainMenu?.item(withTitle: "Metadata")?.submenu else { print("menu: no Metadata menu"); continue }
                // SwiftUI fills a menu when it opens, a moment after it's asked. (In a hidden app it only does so once: save the sets first.)
                func fill(_ m: NSMenu) async {
                    m.delegate?.menuNeedsUpdate?(m); m.update(); m.delegate?.menuWillOpen?(m)
                    try? await Task.sleep(for: .milliseconds(300))
                    m.delegate?.menuDidClose?(m)
                }
                await fill(menu)
                for i in menu.items where !i.isSeparatorItem {
                    if let sub = i.submenu { await fill(sub) }
                    print("menu:", i.title, i.isEnabled ? "" : "(dimmed)", i.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: " | ") ?? "")
                }
                continue
            case "--lr-kw-sets":
                await settle()
                let s = k.sets.sets, t = m.libraryTargets, on = k.onPhotos(t, m)
                print("set:", s.current.name, s.current.keywords.map { $0.isEmpty ? "-" : $0 + (k.has($0, t, on) == .all ? "✓" : k.has($0, t, on) == .some ? "–" : "") }.joined(separator: " | "))
                print("  sets:", s.all.map { $0.name + (s.isChanged($0.name) ? "*" : "") }.joined(separator: ", "), " recent:", s.recent.joined(separator: ","), " shortcut:", s.shortcut.joined(separator: ","), m.alert.map { "alert: \($0)" } ?? "")
                continue
            case "--lr-kw-dialog": k.dialog = v == "create" ? .create(inside: k.selected) : .edit(v)
            case "--lr-kw-dump":
                await settle()
                let t = m.libraryTargets, on = k.onPhotos(t, m)
                print("keywords:", k.rows.map { String(repeating: ">", count: $0.depth) + $0.name + " \($0.count)" + (k.has($0.name, t, on) == .all ? "✓" : k.has($0.name, t, on) == .some ? "–" : "") }.joined(separator: " | "))
                print("  shown:", m.sessionName ?? "folder", m.visibleItems.map { $0.id.lastPathComponent + "=" + m.metadata($0.id).keywords.joined(separator: "+") }.joined(separator: " "), m.alert.map { "alert: \($0)" } ?? "")
                m.alert = nil
                continue
            default: break
            }
            await settle()
        }
    }
}
