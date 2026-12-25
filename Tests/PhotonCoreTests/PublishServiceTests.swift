import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Publish Services: what's new, changed or gone, and that the folder on disk follows it, without
/// touching a file it didn't publish.
@Suite(.serialized) struct PublishServiceTests {
    let dir: URL, shoot: URL, site: URL, store: PublishStore, bin: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("publish-\(UUID().uuidString)")
        shoot = dir.appendingPathComponent("shoot"); site = dir.appendingPathComponent("site"); bin = dir.appendingPathComponent("bin")
        store = PublishStore(folder: dir.appendingPathComponent("library"))
        for d in [shoot, bin, store.folder] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        // a test's files go in its own bin
        let b = bin
        Publisher.discard = { try FileManager.default.moveItem(at: $0, to: b.appendingPathComponent(UUID().uuidString + "-" + $0.lastPathComponent)) }
    }

    @discardableResult func photo(_ name: String, _ c: CIColor = .red) throws -> URL {
        let u = shoot.appendingPathComponent(name)
        try CIContext().writePNGRepresentation(of: CIImage(color: c).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return u
    }
    func ls(_ u: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }
    func binned() -> [String] { ls(bin).map { String($0.dropFirst(37)) }.sorted() }
    func service(_ o: ExportOptions = ExportOptions()) throws -> (service: UUID, folder: UUID) {
        let id = try store.update { try $0.create("Website", path: site, options: o) }
        return (id, store.load()[id]!.folders.collections[0].id)
    }
    func change(_ s: UUID, _ body: (inout PublishService) throws -> Void) throws { try store.update { try body(&$0[s]!) } }
    func status(_ f: UUID) -> PublishStatus { Publisher.status(f, in: store.load().service(of: f)!, known: [shoot.path]) }
    func counts(_ f: UUID) -> [Int] { let s = status(f); return [s.new.count, s.modified.count, s.published.count, s.removed.count] }

    @Test func publishesOnlyWhatChanged() async throws {
        let (s, f) = try service(), a = try photo("a.png"), b = try photo("b.png"), c = try photo("c.png")
        try change(s) { try $0.folders.add([a, b], to: f) }
        #expect(counts(f) == [2, 0, 0, 0])
        var r = try await Publisher.publish(f, store: store)
        #expect(r.added == 2 && r.failed.isEmpty && ls(site) == ["Photos"] && ls(site.appendingPathComponent("Photos")) == ["a.jpg", "b.jpg"])
        #expect(counts(f) == [0, 0, 2, 0])
        let out = site.appendingPathComponent("Photos"), before = SafeFiles.stamp(out.appendingPathComponent("b.jpg"))

        // an edit, a caption, a photo added; a flag isn't in the file
        var e = EditSettings(); e.light.exposure = 1
        try Sidecar.save(e, for: a)
        var m = LibraryMetadata(); m.flag = .pick
        try Sidecar.saveMetadata(m, for: b)
        try change(s) { try $0.folders.add([c], to: f) }
        #expect(counts(f) == [1, 1, 1, 0])
        r = try await Publisher.publish(f, store: store)
        #expect(r.added == 1 && r.updated == 1 && ls(out) == ["a.jpg", "b.jpg", "c.jpg"] && SafeFiles.stamp(out.appendingPathComponent("b.jpg")) == before)
        m.keywords = ["kitchen"]
        try Sidecar.saveMetadata(m, for: b)
        #expect(counts(f) == [0, 1, 2, 0])

        // taken out: its file goes, to the Trash
        try change(s) { try $0.folders.remove([a], from: f) }
        #expect(counts(f) == [0, 1, 1, 1])
        r = try await Publisher.publish(f, store: store)
        #expect(r.removed == 1 && r.updated == 1 && ls(out) == ["b.jpg", "c.jpg"] && binned() == ["a.jpg"] && counts(f) == [0, 0, 2, 0])
        #expect(FileManager.default.fileExists(atPath: a.path))
        // a published file somebody took away is made again
        try FileManager.default.removeItem(at: out.appendingPathComponent("c.jpg"))
        #expect(counts(f) == [0, 1, 1, 0])
        r = try await Publisher.publish(f, store: store)
        #expect(r.updated == 1 && ls(out) == ["b.jpg", "c.jpg"])
        r = try await Publisher.publish(f, store: store, again: true)
        #expect(r.updated == 2 && ls(out) == ["b.jpg", "c.jpg"])
    }

    /// A file that was there before, or that somebody put there, is never replaced or removed.
    @Test func othersFilesStay() async throws {
        let (s, f) = try service(), a = try photo("a.png"), out = site.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: out.appendingPathComponent("a.jpg"))
        try change(s) { try $0.folders.add([a], to: f) }
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(out) == ["a 2.jpg", "a.jpg"])
        try Sidecar.save({ var e = EditSettings(); e.light.exposure = 1; return e }(), for: a)
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(out) == ["a 2.jpg", "a.jpg"])
        #expect(try Publisher.delete(f, store: store) == 1)
        #expect(ls(out) == ["a.jpg"] && (try? String(contentsOf: out.appendingPathComponent("a.jpg"), encoding: .utf8)) == "mine")
        #expect(store.load()[s]!.folders.collections.isEmpty && store.load()[s]!.published.isEmpty)
        // nor does it publish among the originals
        try store.update { try $0.create("Bad", path: dir, options: ExportOptions(), first: "shoot") }
        let g = store.load().services[1].folders.collections[0].id
        try store.update { try $0.services[1].folders.add([a], to: g) }
        let r = try await Publisher.publish(g, store: store)
        #expect(r.failed.count == 1 && r.added == 0 && counts(g) == [1, 0, 0, 0])
    }

    @Test func newSettingsAndNames() async throws {
        var o = ExportOptions(); o.naming = FileNameTemplate("{text}-{seq:3}", text: "maple")
        let (s, f) = try service(o), a = try photo("a.png"), b = try photo("b.png"), out = site.appendingPathComponent("Photos")
        try change(s) { try $0.folders.add([a], to: f) }
        _ = try await Publisher.publish(f, store: store)
        try change(s) { try $0.folders.add([b], to: f) }
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(out) == ["maple-001.jpg", "maple-002.jpg"])                                   // it goes on counting
        // another format: the same names, the old files gone
        o.format = .png
        try store.update { try $0.edit(s, options: o) }
        #expect(counts(f) == [0, 2, 0, 0])
        #expect(try Publisher.mark([a], current: true, in: f, store: store) == 1)
        #expect(counts(f) == [0, 1, 1, 0])
        #expect(try Publisher.mark([a], current: false, in: f, store: store) == 1)
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(out) == ["maple-001.png", "maple-002.png"] && counts(f) == [0, 0, 2, 0])
        // other names
        o.naming = nil
        try store.update { try $0.edit(s, options: o) }
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(out) == ["a.png", "b.png"])
        #expect(CGImageSourceCreateWithURL(out.appendingPathComponent("a.png") as CFURL, nil).map(CGImageSourceGetCount) == 1)
    }

    @Test func foldersFollowTheirNames() async throws {
        let (s, f) = try service(), a = try photo("a.png")
        var set = UUID()
        try change(s) { v in try v.folders.add([a], to: f); set = try v.folders.create("12 Maple St", kind: .set) }
        _ = try await Publisher.publish(f, store: store)
        try change(s) { v in try v.folders.move(f, into: set); try v.folders.rename(f, to: "../Front: day") }
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(site) == ["12 Maple St"] && ls(site.appendingPathComponent("12 Maple St")) == ["-Front- day"] && ls(site.appendingPathComponent("12 Maple St/-Front- day")) == ["a.jpg"])
        #expect(counts(f) == [0, 0, 1, 0])
        // another folder of that name isn't taken over
        try FileManager.default.createDirectory(at: site.appendingPathComponent("12 Maple St/Back"), withIntermediateDirectories: true)
        try change(s) { try $0.folders.rename(f, to: "Back") }
        await #expect(throws: PublishError.self) { try await Publisher.publish(f, store: store) }
        #expect(ls(site.appendingPathComponent("12 Maple St/-Front- day")) == ["a.jpg"])
        #expect(try Publisher.delete(set, store: store) == 1)
        #expect(ls(site) == ["12 Maple St"] && binned() == ["a.jpg"])                            // “Back” is somebody else's
    }

    @Test func smartFoldersAndDrivesThatAreAway() async throws {
        let (s, _) = try service(), a = try photo("a.png"), b = try photo("b.png")
        var m = LibraryMetadata(); m.rating = 5
        for u in [a, b] { try Sidecar.saveMetadata(m, for: u) }
        var g = UUID()
        try change(s) { g = try $0.folders.create("Best", kind: .smart, rules: SmartRuleGroup(match: .all, rules: [SmartRule(.rating, .is, "5")])) }
        var r = try await Publisher.publish(g, store: store, known: [shoot.path])
        #expect(r.added == 2)
        m.rating = 2
        try Sidecar.saveMetadata(m, for: b)
        #expect(counts(g) == [0, 0, 1, 1])
        // the photos' drive is away: nothing published is taken for deleted
        let away = dir.appendingPathComponent("away")
        try FileManager.default.moveItem(at: shoot, to: away)
        #expect(counts(g) == [0, 0, 0, 0] && status(g).missing.count == 2)
        try FileManager.default.moveItem(at: away, to: shoot)
        // the service's own folder is away: said, and nothing made in its place
        try FileManager.default.moveItem(at: site, to: away)
        #expect(counts(g) == [0, 0, 1, 1])
        await #expect(throws: PublishError.away(site.path)) { try await Publisher.publish(g, store: store, known: [shoot.path]) }
        #expect(!FileManager.default.fileExists(atPath: site.path) && refused { try Publisher.delete(g, store: store) })
        try FileManager.default.moveItem(at: away, to: site)
        r = try await Publisher.publish(g, store: store, known: [shoot.path])
        #expect(r.removed == 1 && ls(site.appendingPathComponent("Best")) == ["a.jpg"])
    }
    func refused(_ b: () throws -> Int) -> Bool { do { _ = try b(); return false } catch { return error is PublishError } }

    /// Moved in the Finder: found again, still published. Trashed in Photon: its file goes too.
    @Test func movedPhotos() async throws {
        let (s, f) = try service(), a = try photo("a.png"), b = try photo("b.png")
        try change(s) { try $0.folders.add([a, b], to: f) }
        _ = try await Publisher.publish(f, store: store)
        let now = dir.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: shoot, to: now)
        #expect(counts(f) == [0, 0, 0, 0] && status(f).missing.count == 2)
        #expect(try store.update { $0.locate(CollectionLibrary.key(a), at: now) } == 2)
        #expect(counts(f) == [0, 0, 2, 0] && status(f).missing.isEmpty)
        try store.update { $0.removeEverywhere([now.appendingPathComponent("a.png")]) }
        #expect(counts(f) == [0, 0, 1, 1])
        try FileManager.default.removeItem(at: now.appendingPathComponent("b.png"))
        #expect(try store.update { $0[s]!.folders.removeMissing(from: f) } == 1)
        #expect(counts(f) == [0, 0, 0, 2])
    }

    /// Stopped halfway, it goes on where it was: nothing is published twice.
    @Test func stoppedAndGoneOn() async throws {
        let (s, f) = try service(), all = try (0..<12).map { try photo("p\($0).png") }
        try change(s) { try $0.folders.add(all, to: f) }
        let n = Counter()
        let r = try await Publisher.publish(f, store: store, cancelled: { n.value >= 3 }) { d, _ in n.value = d }
        #expect(r.cancelled && r.added >= 3 && r.added < 12 && counts(f) == [12 - r.added, 0, r.added, 0])
        _ = try await Publisher.publish(f, store: store)
        #expect(ls(site.appendingPathComponent("Photos")).count == 12 && counts(f) == [0, 0, 12, 0])
    }
    final class Counter: @unchecked Sendable { private let l = NSLock(); private var v = 0; var value: Int { get { l.withLock { v } } set { l.withLock { v = max(v, newValue) } } } }

    @Test func servicesAreKept() throws {
        let (s, f) = try service()
        #expect(throws: (any Error).self) { try store.update { try $0.create(" website ", path: site, options: ExportOptions()) } }
        #expect(throws: (any Error).self) { try store.update { try $0.create(" ", path: site, options: ExportOptions()) } }
        try store.update { try $0.edit(s, name: "Site") }
        let l = PublishStore(folder: store.folder).load()
        #expect(l.find("SITE")?.id == s && l.service(of: f)?.id == s && l == store.load())
        // a setting a newer Photon adds doesn't make every photo a changed one: only what differs counts
        #expect(PublishStamp.hash(ExportOptions(), but: []) == PublishStamp.hash(ExportOptions(), only: []))
        #expect(try JSONDecoder().decode(PublishLibrary.self, from: Data(#"{"services":[{"name":"half"}],"hologram":1}"#.utf8)).services.isEmpty)
    }
}
