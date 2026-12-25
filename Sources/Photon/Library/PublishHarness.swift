import AppKit
import PhotonCore

/// `--lr-publish-suite <scratch folder>`: the Publish Services panel, on copies of the open photos.
/// Files it takes away go into the scratch folder, not the Trash. Leaves the panel and the bar up for
/// the picture. With `--lr-publish-dialog`: the Set Up dialog open (out.sheet.png).
enum PublishHarness {
    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-publish-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true), fm = FileManager.default, p = m.publish
        let shoot = out.appendingPathComponent("shoot"), site = out.appendingPathComponent("site"), bin = out.appendingPathComponent("bin")
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func until(_ seconds: Double = 25, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        func ls(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }
        func looked() async { p.refresh(m); _ = await until { !p.isLooking } }
        func counts(_ id: UUID) -> [Int] { p.status[id].map { [$0.new.count, $0.modified.count, $0.published.count, $0.removed.count] } ?? [] }
        func publish(_ id: UUID, again: Bool = false) async { p.publish(id, again: again, model: m); _ = await until(60) { p.running.isEmpty }; await looked() }
        do {
            for d in [shoot, bin] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
            for it in m.items.filter({ !$0.isVideo && !$0.isVirtualCopy }).prefix(4) { try fm.copyItem(at: it.master, to: shoot.appendingPathComponent(it.master.lastPathComponent)) }
        } catch { print("publish suite: 0 passed, 1 failed (\(error))"); return }
        Publisher.discard = { try fm.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString + "-" + $0.lastPathComponent)) }
        m.open(shoot)
        _ = await until { m.items.count >= 3 && m.folder?.lastPathComponent == "shoot" }
        m.goToGrid()
        let n = m.items.count
        check("photos are open", n >= 3)

        p.dialog = .service(nil)
        let up = await until(5) { NSApp.windows.contains { $0.attachedSheet != nil } }
        check("Set Up Hard Drive… opens its dialog", up)
        if a.contains("--lr-publish-dialog") { try? await Task.sleep(for: .milliseconds(700)); return }
        p.dialog = nil
        _ = await until(5) { !NSApp.windows.contains { $0.attachedSheet != nil } }

        var o = ExportOptions(); o.resize = .longEdge; o.resizeValue = 400
        check("a service without a folder isn't made", !p.save(nil, name: "Website", path: "", options: o, model: m) && p.lib.services.isEmpty)
        m.alert = nil
        p.save(nil, name: "Website", path: site.path, options: o, model: m)
        guard let s = p.lib.services.first, let f = s.folders.collections.first?.id else { print("publish suite: \(passed) passed, \(failed + 1) failed (no service)"); return }
        p.add(m.items.map(\.id), to: f, model: m)
        await looked()
        check("photos dropped on it are new", counts(f) == [n, 0, 0, 0])
        p.click(f, model: m)
        let shown = await until { m.collections.shownPublished == f && m.visibleItems.count == n }
        check("a click shows its photos", shown && p.shown(m)?.name == "Photos")
        await publish(f)
        let made = ls(site.appendingPathComponent("Photos"))
        check("Publish makes the files", made.count == n && counts(f) == [0, 0, n, 0] && p.last.added == n && p.last.problems.isEmpty)

        // edited in the app, not saved yet: Publish saves it first
        guard let first = m.visibleItems.first else { return }
        m.select(first.id)
        m.changeEach([first.id], label: "Exposure") { _, e in var e = e; e.light.exposure = 0.7; return e }
        _ = await until { m.settings(for: first.id).light.exposure == 0.7 }
        await publish(f)
        check("an edit is published again, the others aren't", p.last.updated == 1 && p.last.added == 0 && ls(site.appendingPathComponent("Photos")) == made)
        m.selection = [first.id]
        p.mark(current: false, m)
        await looked()
        check("Mark to Republish", counts(f) == [0, 1, n - 1, 0])
        p.show(only: .modified, model: m)
        check("the bar shows only those", m.visibleItems.map(\.id) == [first.id])
        p.show(only: .modified, model: m)
        check("and all again", m.visibleItems.count == n)
        m.selection = [first.id]
        p.mark(current: true, m)
        await looked()
        check("Mark as Up-To-Date", counts(f) == [0, 0, n, 0])

        m.select(first.id)
        check("Delete takes it out of the folder", m.collections.removeSelectedFromActive(model: m) && m.items.count == n - 1 && fm.fileExists(atPath: first.master.path))
        await looked()
        check("its file is to be removed", counts(f) == [0, 0, n - 1, 1])
        await publish(s.id)
        check("Publish on the service takes it away", ls(site.appendingPathComponent("Photos")).count == n - 1 && ls(bin).count == 1 && p.last.removed == 1)

        check("a new name", p.edit(f, name: "Front", model: m))
        await publish(f)
        check("is the folder's on disk too", ls(site) == ["Front"] && ls(site.appendingPathComponent("Front")).count == n - 1)
        let smart = p.create("Best", kind: .smart, in: s.id, parent: nil, rules: SmartRuleGroup(match: .all, rules: [SmartRule(.rating, .is, "5")]), model: m)
        m.collections.leave(model: m)
        let back = await until { m.collections.active == nil && m.items.count == n }
        check("All Photographs goes back", back)
        if let smart {
            await looked()
            check("a smart folder starts empty", counts(smart) == [0, 0, 0, 0])
            if let same = m.items.first(where: { $0.id.lastPathComponent == first.id.lastPathComponent }) { m.select(same.id) }   // (/tmp is /private/tmp)
            m.applyLibrary(.rating(5))
            LibraryCatalog.finishWrites()
            await looked()
            check("and follows its rules", counts(smart) == [1, 0, 0, 0])
        }
        p.click(f, model: m)
        _ = await until { m.collections.shownPublished == f }
        p.delete(folder: f, model: m)
        let gone = await until { p.folder(f) == nil && m.collections.active == nil }
        check("deleted: its files are gone and the folder's photos are shown again", gone && ls(site).isEmpty && ls(bin).count == n)
        check("no alert", m.alert == nil)
        if let smart { p.click(smart, model: m); _ = await until { m.collections.shownPublished == smart } }
        await looked()
        print("publish suite: \(passed) passed, \(failed) failed")
    }
}
