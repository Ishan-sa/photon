import AppKit
import PhotonCore

/// Harness flags for the Collections panel (run after the folder opens; repeatable ones in order).
/// Use PHOTON_LIBRARY_DIR=<scratch> (a harness run otherwise uses a temporary library folder).
///   --lr-col-set Name[@Parent]                 Create Collection Set…
///   --lr-col-create Name[@Set][:target][:copies]  Create Collection… with the selected photos (as new virtual copies; as the target)
///   --lr-col-smart "Name[@Set]=rating >= 4; …"   Create Smart Collection… (compact rules)
///   --lr-col-edit "Name=rules"                 Edit Smart Collection…
///   --lr-col-show Name                          click it in the panel (waits for its photos)
///   --lr-col-all                                click All Photographs (back to the folder)
///   --lr-col-target Name|quick                  Set as Target Collection
///   --lr-col-drop Name                          drop the selected photos on it (as a Grid drag does)
///   --lr-col-rename Old=New  --lr-col-duplicate Name  --lr-col-delete Name
///   --lr-col-remove                             Delete key in the collection shown (takes the selection out)
///   --lr-col-sort name|kind  --lr-col-filter text  --lr-col-collapse SetName
///   --lr-col-import file.lrsmcol                Import Smart Collection Settings…
///   --lr-col-dialog collection|smart|set|edit:Name|rename:Name|saveQuick   open a dialog (its snapshot: out.sheet.png)
///   --lr-col-select a.jpg,b.jpg  --lr-col-rate n  --lr-col-move a.jpg>b.jpg   in what's shown (after the flags above)
///   --lr-col-dump                               print the panel's rows, counts, the target, what's shown
///   --lr-col-perf                               the main thread's longest stall while counting and showing every smart collection
enum CollectionsHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard a.contains(where: { $0.hasPrefix("--lr-col-") }) else { return }
        let c = m.collections
        if m.module != .library { m.goToGrid() }
        print("collections: library folder", c.store.folder.path)
        func find(_ n: String) -> PhotoCollection? { c.lib.find(n) }
        func split(_ s: String) -> (String, UUID?) {
            let p = s.split(separator: "@", maxSplits: 1).map(String.init)
            return (p[0], p.count > 1 ? find(p[1])?.id : nil)
        }
        func waitCounts() async {
            for _ in 0..<200 where c.isReading || c.lib.collections.contains(where: { $0.kind == .smart && c.smartCounts[$0.id] == nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        func waitShown(_ before: Int) async {
            for _ in 0..<200 where c.evaluations == before { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        c.refresh(m)
        await waitCounts()

        var i = 0
        while i < a.count {
            let flag = a[i], v = i + 1 < a.count ? a[i + 1] : ""
            i += 1
            guard flag.hasPrefix("--lr-col-") else { continue }
            switch flag {
            case "--lr-col-set":
                let (n, p) = split(v)
                c.createSet(n, in: p, model: m)
            case "--lr-col-create":
                let parts = v.split(separator: ":").map(String.init)
                let (n, p) = split(parts[0])
                c.createCollection(n, in: p, includeSelected: !m.selection.isEmpty, virtualCopies: parts.contains("copies"),
                                   makeTarget: parts.contains("target"), model: m)
            case "--lr-col-smart", "--lr-col-edit":
                guard let eq = v.firstIndex(of: "=") else { print("collections: \(flag) needs Name=rules"); continue }
                let (n, p) = split(String(v[..<eq]))
                do {
                    let rules = try SmartRuleSyntax.parse(String(v[v.index(after: eq)...]))
                    if flag == "--lr-col-smart" { c.createSmart(n, in: p, rules: rules, model: m) }
                    else if let col = find(n) { c.editSmart(col.id, name: col.name, rules: rules, model: m) }
                } catch { print("collections: rules: \(error.localizedDescription)") }
            case "--lr-col-show":
                guard let col = find(v) else { print("collections: no “\(v)”"); continue }
                let before = c.evaluations
                StallWatch.shared.start(); StallWatch.shared.reset()
                let t0 = CACurrentMediaTime()
                c.show(col.id, model: m)
                await waitShown(before)
                print(String(format: "collections: showing “%@”: %d photos (%@) in %.0f ms, longest main-thread stall %.0f ms", col.name, m.items.count,
                             m.visibleItems.prefix(12).map(\.id.lastPathComponent).joined(separator: ","), (CACurrentMediaTime() - t0) * 1000 - 300, StallWatch.shared.snapshot().maxStall))
            case "--lr-col-all":
                c.leave(model: m)
                try? await Task.sleep(for: .milliseconds(400))
            case "--lr-col-target":
                if ["quick", "none"].contains(v.lowercased()) { if c.target != nil { c.toggleTarget(nil, model: m) } }
                else if let col = find(v), c.lib.target != col.id { c.toggleTarget(col.id, model: m) }
            case "--lr-col-drop":
                guard let col = find(v) else { continue }
                let shown = m.visibleItems.filter { m.selection.contains($0.id) }.map(\.id)
                c.add(shown, to: col.id, model: m)
            case "--lr-col-rename":
                let p = v.split(separator: "=", maxSplits: 1).map(String.init)
                if p.count == 2, let col = find(p[0]) { c.rename(col.id, to: p[1], model: m) }
            case "--lr-col-duplicate": if let col = find(v) { c.duplicate(col.id, model: m) }
            case "--lr-col-delete": if let col = find(v) { c.delete(col.id, model: m) }
            case "--lr-col-remove": _ = c.removeSelectedFromActive(model: m)
            case "--lr-col-select":
                let ids = v.split(separator: ",").compactMap { n in m.items.first { $0.id.lastPathComponent == n }?.id }
                if let first = ids.first { m.select(first); m.selection = Set(ids) }
            case "--lr-col-rate":
                if let n = Int(v) { m.applyLibrary(.rating(n)) }
                try? await Task.sleep(for: .milliseconds(300))
                print("collections: after rating \(v): showing \(m.visibleItems.map(\.id.lastPathComponent)), current \(m.currentID?.lastPathComponent ?? "-")")
            case "--lr-col-move":
                let p = v.split(separator: ">", omittingEmptySubsequences: false).map(String.init)
                func id(_ n: String) -> URL? { m.items.first { $0.id.lastPathComponent == n }?.id }
                if p.count == 2, let from = id(p[0]) { m.moveInUserOrder(from, before: id(p[1])) }
                print("collections: order \(m.visibleItems.map(\.id.lastPathComponent)) sort \(m.librarySort.criterion.rawValue) key \(m.sortKey ?? "-")")
            case "--lr-col-sort": c.setSortByKind(v == "kind", model: m)
            case "--lr-col-filter": c.filter = v
            case "--lr-col-collapse": if let col = find(v) { c.collapsedSets.insert(col.id) }
            case "--lr-col-import": c.importSettings(URL(fileURLWithPath: v), into: nil, model: m)
            case "--lr-col-dialog":
                let p = v.split(separator: ":", maxSplits: 1).map(String.init)
                switch p[0] {
                case "collection": c.dialog = .collection(parent: nil)
                case "smart": c.dialog = .smart(parent: nil)
                case "set": c.dialog = .set(parent: nil)
                case "saveQuick": c.dialog = .saveQuick
                case "edit": if p.count > 1, let col = find(p[1]) { c.dialog = .editSmart(col.id) }
                case "rename": if p.count > 1, let col = find(p[1]) { c.dialog = .rename(col.id) }
                default: break
                }
                try? await Task.sleep(for: .milliseconds(1200))       // the sheet up, its live count worked out
            case "--lr-col-dump":
                await waitCounts()
                dump(m)
            case "--lr-col-perf":
                await perf(m)
            default:
                continue
            }
            if !["--lr-col-remove", "--lr-col-all", "--lr-col-dump", "--lr-col-perf"].contains(flag) { i += 1 }
            try? await Task.sleep(for: .milliseconds(150))
        }
        await waitCounts()
        if !a.contains("--lr-col-dump") { dump(m) }
    }

    @MainActor static func dump(_ m: LibraryModel) {
        let c = m.collections
        for r in c.rows {
            let col = r.collection
            let n: String = c.count(col).map { String($0) } ?? "-"
            let indent = String(repeating: "  ", count: r.depth)
            let plus = c.lib.target == col.id ? " +" : ""
            let shown = c.active == col.id ? " ◀ shown" : ""
            var rules = ""
            if let g = col.rules { rules = " {" + g.match.rawValue + ": " + SmartRuleSyntax.format(g) + "}" }
            print("collections: \(indent)[\(col.kind.rawValue)] \(col.name)\(plus) (\(n))\(shown)\(rules)")
        }
        print("collections: target \(c.target?.name ?? "Quick Collection"); showing \(c.activeCollection?.name ?? "All Photographs") with \(m.visibleItems.count) of \(m.items.count) photos; sort key \(m.sortKey ?? "-"); title “\(m.title)”")
        if let t = m.catalog.toast { print("collections: toast “\(t.text)”") }
        if let al = m.alert { print("collections: alert “\(al)”") }
    }

    /// Counting every smart collection and showing each, with the main thread's longest stall.
    @MainActor static func perf(_ m: LibraryModel) async {
        let c = m.collections
        StallWatch.shared.start()
        StallWatch.shared.reset()
        let t0 = CACurrentMediaTime()
        c.refresh(m, needs: [.exif, .develop])
        for _ in 0..<1200 where c.isReading { try? await Task.sleep(for: .milliseconds(25)) }
        let read = (CACurrentMediaTime() - t0) * 1000
        for _ in 0..<200 where c.lib.collections.contains(where: { $0.kind == .smart && c.smartCounts[$0.id] == nil }) { try? await Task.sleep(for: .milliseconds(25)) }
        let counted = (CACurrentMediaTime() - t0) * 1000
        print(String(format: "collections perf: read %d photos (EXIF + edits) %.0f ms, counted %d smart collections by %.0f ms; longest main-thread stall %.0f ms",
                     c.universe.count, read, c.lib.collections.filter { $0.kind == .smart }.count, counted, StallWatch.shared.snapshot().maxStall))
        // the counts again with every photo's marks known (as after a rating change)
        StallWatch.shared.reset()
        let t1 = CACurrentMediaTime()
        c.count(m)
        try? await Task.sleep(for: .milliseconds(400))
        print(String(format: "collections perf: recount (in the background) %.0f ms wall; longest main-thread stall %.0f ms", (CACurrentMediaTime() - t1) * 1000 - 400, StallWatch.shared.snapshot().maxStall))
        for col in c.lib.collections where col.kind == .smart {
            StallWatch.shared.reset()
            let before = c.evaluations
            let t = CACurrentMediaTime()
            c.show(col.id, model: m)
            for _ in 0..<400 where c.evaluations == before { try? await Task.sleep(for: .milliseconds(10)) }
            let ready = (CACurrentMediaTime() - t) * 1000
            try? await Task.sleep(for: .milliseconds(500))           // the Grid drawn
            print(String(format: "collections perf: show “%@”: %d photos in %.0f ms; longest main-thread stall %.0f ms",
                         col.name, m.items.count, ready, StallWatch.shared.snapshot().maxStall))
        }
        // for comparison: All Photographs, the folder opened again (what any change of source costs)
        StallWatch.shared.reset()
        let t = CACurrentMediaTime()
        c.leave(model: m)
        try? await Task.sleep(for: .milliseconds(500))
        print(String(format: "collections perf: back to All Photographs (%d photos) %.0f ms; longest main-thread stall %.0f ms",
                     m.items.count, (CACurrentMediaTime() - t) * 1000 - 500, StallWatch.shared.snapshot().maxStall))
    }
}
