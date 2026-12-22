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
