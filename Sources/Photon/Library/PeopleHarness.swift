import AppKit
import PhotonCore

/// Library ▸ People, driven as a person would:
///   --lr-people-suite <dir>   prints PASS/FAIL lines and leaves snapshots in <dir>/snapshots.
/// Finding needs photos with faces: those in PHOTON_SUITE_FACES=<folder> are copied in and used; without it only drawn faces are.
enum PeopleHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-people-suite"), i + 1 < a.count else { return }
        await PeopleSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

@MainActor private final class PeopleSuite {
    let dir: URL, m: LibraryModel
    var passed = 0, failed = 0
    var p: PeopleModel { m.people }
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failed += 1 } }
    func settle(_ ms: Int = 600) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 120, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    /// Does something, and waits for who's who to be worked out again.
    func sorted(_ body: () -> Void) async { let n = p.worked; body(); await wait("sorting") { self.p.worked > n }; await settle(300) }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    var unnamed: Int { p.unnamed.reduce(0) { $0 + $1.faces.count } }

    func run() async {
        let photos = dir.appendingPathComponent("photos", isDirectory: true), fm = FileManager.default
        try? fm.createDirectory(at: photos, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dir.appendingPathComponent("snapshots"), withIntermediateDirectories: true)
        for (n, k) in [("room1", CleanupScenes.Kind.livingRoom), ("room2", .bedroom)] { try? CleanupScenes.make(k, seed: 5, width: 1500).write(to: photos.appendingPathComponent(n + ".jpg"), fNumber: 8) }
        let from = ProcessInfo.processInfo.environment["PHOTON_SUITE_FACES"].map { URL(fileURLWithPath: $0) }
        let faces = from.flatMap { try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?.filter { $0.pathExtension == "jpg" } ?? []
        for f in faces { try? fm.copyItem(at: f, to: photos.appendingPathComponent(f.lastPathComponent)) }
        p.finding = .off
        m.open(photos)
        await wait("the folder") { self.m.items.count == 2 + faces.count }
        m.goToGrid(); await settle(900)

        LibraryHarness.press("o"); await settle(900)
        check(m.viewLayout == .people && m.module == .library, "O opens People")
        check(p.progress == nil && p.index.photos.isEmpty && p.named.isEmpty && p.unnamed.isEmpty, "nothing is looked for until it's turned on")
        snap("welcome")
        if faces.isEmpty { print("SKIP finding: no PHOTON_SUITE_FACES") } else { await found(faces.count + 2) }
        await drawn()
        LibraryHarness.press("o"); await settle(500)
        LibraryHarness.press("e"); await settle(400)
        check(m.viewLayout == .single, "E leaves People for the Loupe")
        LibraryHarness.press("o"); await settle(400); LibraryHarness.press("g"); await settle(400)
        check(m.viewLayout == .grid, "and G for the Grid")
        LibraryHarness.press("o"); await settle(400); LibraryHarness.press("d"); await settle(700)
        check(m.module == .develop && m.viewLayout == .single, "D goes to Develop")
        await sorted { p.forget(m) }
        let left = p.unnamed.flatMap(\.faces).filter { f in !m.metadata(f.photo).faces.contains { $0.id == f.id } }
        check(p.index.photos.isEmpty && left.isEmpty && p.named.map(\.name).contains("Ben Okafor") && p.finding == .off, "Forget Found Faces leaves only the ones somebody said something about (\(unnamed) without a name)")
        m.flushSaves()
        print("people suite: \(passed) passed, \(failed) failed")
    }

    func found(_ photos: Int) async {
        let t = Date()
        p.finding = .asNeeded
        p.photosChanged(m)
        check(p.progress != nil, "Only Find Faces in People View starts looking, in the background")
        await wait("faces", seconds: 300) { self.p.progress == nil }
        await settle(1500)
        check(p.index.photos.count == photos && unnamed > 5, "\(unnamed) faces on \(photos) photos in \(p.unnamed.count) stacks, \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
        check(["room1.jpg", "room2.jpg"].allSatisfy { n in p.index[m.items.first { $0.id.lastPathComponent == n }!.id]?.faces.isEmpty == true }, "and none on the empty rooms")
        check(p.unnamed.allSatisfy { s in Set(s.faces.map(\.photo)).count == s.faces.count }, "no stack has two from one photo")
        snap("found")
        guard let s = p.unnamed.first(where: { $0.faces.count > 1 }) ?? p.unnamed.first else { return }
        // naming a stack
        let steps = StepClock.now, before = unnamed
        await sorted { p.name(s.faces, "  Ana Reyes ", m) }
        check(p.named.map(\.name) == ["Ana Reyes"] && p.named[0].faces.count == s.faces.count && unnamed == before - s.faces.count, "a name moves the stack to Named People")
        check(s.faces.allSatisfy { m.metadata($0.photo).keywords.contains("Ana Reyes") } && KeywordStore().load()["Ana Reyes"]?.person == true, "and is a person keyword on its photos")
        check(StepClock.now == steps + 1, "one step in History")
        snap("named")
        await sorted { m.undoLast() }
        check(p.named.isEmpty && s.faces.allSatisfy { !m.metadata($0.photo).keywords.contains("Ana Reyes") }, "⌘Z takes the name and the keyword back")
        await sorted { m.redoLast() }
        check(p.named.first?.faces.count == s.faces.count, "⇧⌘Z gives them again")
        // confirming what's suggested
        if let g = p.unnamed.first(where: { $0.suggestion == "Ana Reyes" }) {
            let n = p.named[0].faces.count
            await sorted { p.confirm(g, m) }
            check(p.named[0].faces.count == n + g.faces.count, "confirming a suggested name adds the face")
        } else { print("  (no face was like enough for a suggestion)") }
        p.person = "Ana Reyes"; await settle(700)
        snap("one-person")
        p.person = nil
        if let one = p.named.first?.faces.last {
            let n = p.named[0].faces.count
            await sorted { p.unname([one], m) }
            check((p.named.first?.faces.count ?? 0) == n - 1 && !m.metadata(one.photo).keywords.contains("Ana Reyes"), "Remove Name takes the keyword off that photo")
            let u = unnamed
            await sorted { p.remove([one], m) }
            check(unnamed == u - 1, "Remove Face takes the face away")
            await sorted { m.undoLast() }
            check(unnamed == u, "and ⌘Z brings it back")
        }
        // in the Loupe
        if let f = p.named.first?.faces.first {
            m.select(f.photo); m.selection = [f.photo]
            p.showsRegions = true; m.goToLoupe()
            await wait("the photo") { self.m.currentID == f.photo && self.m.source != nil }
            await settle(1200)
            snap("regions")
            p.showsRegions = false
        }
    }

    func drawn() async {
        let room = m.items.first { $0.id.lastPathComponent == "room1.jpg" }!
        m.select(room.id); m.selection = [room.id]
        await wait("the photo") { self.m.currentID == room.id && self.m.source != nil }
        await settle()
        p.draw(m); await settle(400)
        check(m.viewLayout == .single && p.showsRegions, "Draw Face Region goes to the Loupe")
        guard case .rect(_, let done)? = m.pendingPick else { check(false, "and asks for a box"); return }
        m.pendingPick = nil
        await sorted { done(CGRect(x: 0.4, y: 0.3, width: 0.1, height: 0.15)) }
        let f = m.metadata(room.id).faces
        check(f.count == 1 && f[0].drawn && p.naming == f[0].id, "a box drawn is a face, and its name is asked for")
        await settle(500)
        snap("drawn")
        p.naming = nil
        if let who = p.faces(on: room.id, m).first { await sorted { p.name([who], "Ben Okafor", m) } }
        check(p.named.contains { $0.name == "Ben Okafor" } && m.metadata(room.id).keywords == ["Ben Okafor"], "named, it's a keyword too")
        await settle(500)
        snap("drawn-named")
        m.keywords.show("Ben Okafor", model: m); await settle(900)
        check(m.items.count == 1 && m.currentID?.lastPathComponent == "room1.jpg", "Show Photos shows theirs: \(m.items.count)")
        m.open(room.id.deletingLastPathComponent()); await settle(1200)
        p.showsRegions = false
        m.flushSaves()
        check(Sidecar.metadata(for: room.id)?.people == ["Ben Okafor"], "the face is in the sidecar")
    }
}
