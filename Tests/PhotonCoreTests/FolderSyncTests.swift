import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// A made-up Mac: its own library folder, its own photo folder, and a clock that can be wrong.
final class SyncMac: @unchecked Sendable {
    let name: String, library: URL, photos: URL
    var env: FolderSyncEnvironment
    var clock = 0.0, lateBy = 0.0
    var sync: FolderSync { FolderSync(env) }
    static let start = 1_780_000_000.0

    init(_ name: String, in root: URL) {
        self.name = name
        library = root.appendingPathComponent("\(name)/Library", isDirectory: true)
        photos = root.appendingPathComponent("\(name)/Pictures of \(name)", isDirectory: true)
        for u in [library, photos] { try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        env = FolderSyncEnvironment(library: library, folders: [photos], macName: name, hardware: "hw-" + name)
        env.download = { _ in }
        env.now = { [unowned self] in clock += 60; return Date(timeIntervalSince1970: Self.start + clock + lateBy) }
    }

    func photo(_ n: String) -> URL { photos.appendingPathComponent(n, isDirectory: false) }
    func edit(_ n: String, _ change: (inout EditSettings) -> Void) throws {
        var s = try Sidecar.load(for: photo(n)) ?? EditSettings()
        change(&s)
        try Sidecar.save(s, for: photo(n))
    }
    func mark(_ n: String, _ change: (inout LibraryMetadata) -> Void) throws {
        var m = Sidecar.metadata(for: photo(n)) ?? LibraryMetadata()
        change(&m)
        try Sidecar.saveMetadata(m, for: photo(n))
    }
    func snapshot(_ n: String, _ name: String, exposure: Double) throws -> UUID {
        var e = EditSettings(); e.light.exposure = exposure
        let s = Snapshot(name: name, settings: e, date: Date(timeIntervalSince1970: Self.start))
        try Sidecar.save(settings(n), snapshots: Sidecar.snapshots(for: photo(n)) + [s], for: photo(n))
        return s.id
    }
    func settings(_ n: String) -> EditSettings { Sidecar.peek(for: photo(n)) ?? EditSettings() }
    func marks(_ n: String) -> LibraryMetadata { Sidecar.metadata(for: photo(n)) ?? LibraryMetadata() }
    var collections: CollectionStore { CollectionStore(folder: library) }
    @discardableResult func go(_ r: FolderSyncRequest = .init()) throws -> FolderSyncStatus { try sync.sync(r) }

    /// Everything its files say, by photo content, for comparing Macs.
    func everything(_ names: [String]) throws -> [String: [String: SyncValue]] {
        var out: [String: [String: SyncValue]] = [:]
        for n in names {
            for (i, u) in ([photo(n)] + VirtualCopy.indices(of: photo(n)).map { VirtualCopy.id(for: photo(n), index: $0) }).enumerated() {
                let u2 = Sidecar.url(for: u)
                guard let d = try? Data(contentsOf: u2) else { continue }
                var v = try SyncPhoto.values(JSONDecoder().decode(Sidecar.Document.self, from: d))
                for k in v.keys where k.hasPrefix("kw/") { v[k] = SyncPhoto.plain(k, v[k]) }
                let key = i == 0 ? n : n + "~" + SyncValue.object(v).hash16
                if i > 0 || !v.isEmpty { out[key] = v }
            }
        }
        return out
    }
}

final class SyncWorld {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("photon-foldersync-\(UUID().uuidString)", isDirectory: true)
    var folder: URL { root.appendingPathComponent("Shared", isDirectory: true) }
    var a: SyncMac, b: SyncMac
    init() {
        a = SyncMac("Studio", in: root); b = SyncMac("Laptop", in: root)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    static func bytes(_ seed: String, _ n: Int = 5000) -> Data {
        var out = Data(), h = Data(seed.utf8)
        while out.count < n { h = Data(SyncFolder.sha(h).utf8); out += h }
        return out.prefix(n)
    }
    func put(_ name: String, _ data: Data? = nil, on macs: [SyncMac]? = nil) {
        for m in macs ?? [a, b] { try! (data ?? Self.bytes(name)).write(to: m.photo(name)) }
    }
    func on(_ macs: [SyncMac]? = nil) throws { for m in macs ?? [a, b] { try m.sync.setUp(folder: folder) } }
    /// Until nobody has anything new.
    func settle(_ macs: [SyncMac]? = nil) throws { for _ in 0..<3 { for m in macs ?? [a, b] { try m.go() } } }
    func shared(_ m: SyncMac) -> URL { SyncFolder(root: folder).mac(m.sync.device().id) }
}

@Suite struct FolderSyncTests {
    /// Lens Blur and HDR aren't in a file while they're untouched, so turning them back is a part going
    /// missing: the other Mac has to turn them back too, and only them.
    @Test func lensBlurAndHDRArriveAndAreResetToo() throws {
        let w = SyncWorld()
        w.put("one.jpg")
        try w.on()
        try w.a.edit("one.jpg") { $0.light.exposure = 0.7; $0.lensBlur.active = true; $0.lensBlur.amount = 80; $0.hdr.enabled = true; $0.hdr.limit = 2 }
        try w.settle()
        #expect(w.b.settings("one.jpg") == w.a.settings("one.jpg") && w.b.settings("one.jpg").lensBlur.amount == 80 && w.b.settings("one.jpg").hdr.limit == 2)
        try w.b.edit("one.jpg") { $0.lensBlur = LensBlurParams() }
        try w.settle()
        #expect(w.a.settings("one.jpg").lensBlur.isDefault && w.a.settings("one.jpg").hdr.enabled && w.a.settings("one.jpg").light.exposure == 0.7)
        try w.a.edit("one.jpg") { $0.hdr = HDRParams() }
        try w.settle()
        #expect(w.b.settings("one.jpg").hdr.isDefault && w.b.settings("one.jpg").lensBlur.isDefault && w.b.settings("one.jpg").light.exposure == 0.7)
        #expect(try w.b.go().conflicts == 0)
    }

    /// A painted mask goes over stroke for stroke; two painted at the same time are both kept.
    @Test func paintedMasksArriveAndBothAreKept() throws {
        func layer(_ name: String, _ x: Double) -> Layer {
            var l = Layer(.develop({ var d = LocalDevelop(); d.light.exposure = 1; return d }()), name: name)
            let points = (0..<200).map { CurvePoint(x + Double($0) / 700, 0.3 + sin(Double($0) / 9) / 11) }
            l.mask = Mask([MaskItem(.add, .stroke(BrushStroke(points: points, size: 0.07, hardness: 0.31, flow: 0.77))),
                           MaskItem(.subtract, .stroke(BrushStroke(points: Array(points.prefix(40)), size: 0.02))),
                           MaskItem(.add, .linear(x1: 0.1, y1: 0, x2: 0.1, y2: 0.4))])
            return l
        }
        let w = SyncWorld()
        w.put("one.jpg")
        try w.on()
        let sky = layer("Sky", 0.1)
        try w.a.edit("one.jpg") { $0.layers = [sky] }
        try w.settle()
        #expect(w.b.settings("one.jpg").layers == [sky])
        // both paint before either hears of the other
        let left = layer("Left", 0.2), right = layer("Right", 0.5)
        try w.a.edit("one.jpg") { $0.layers.append(left) }
        try w.b.edit("one.jpg") { $0.layers.append(right) }
        try w.settle()
        for m in [w.a, w.b] {
            let looks = [m.settings("one.jpg").layers] + Sidecar.snapshots(for: m.photo("one.jpg")).map(\.settings.layers)
            #expect(looks.contains([sky, left]) && looks.contains([sky, right]), "\(m.name): \(looks.map { $0.map(\.name) })")
        }
        #expect(w.a.settings("one.jpg") == w.b.settings("one.jpg"))
    }

    // MARK: Reading and joining

    @Test func aValueReadBackIsTheOneWritten() throws {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let d = Double(bitPattern: UInt64.random(in: 0...UInt64.max, using: &g))
            guard d.isFinite else { continue }
            let v = SyncValue.array([.number(d), .string("a\"\\\n\u{1F600}é"), .null, .bool(true), .object(["k": .int(-3)])])
            #expect(try SyncValue(data: v.data, limit: 10_000) == v)
        }
        #expect(try SyncValue(data: Data(#"{"a":[1.0,1,2e0],"b":"\ud83d\ude00\u0041"}"#.utf8), limit: 100) == .object(["a": .array([.int(1), .int(1), .int(2)]), "b": .string("\u{1F600}A")]))
        for bad in ["", "{", "[1,]", "{\"a\"}", "nul", "1-2", "0x10", "\"\\u12\"", "[1] 2", "+", "\"a"] {
            #expect(throws: (any Error).self) { try SyncValue(data: Data(bad.utf8), limit: 100) }
        }
        #expect(throws: (any Error).self) { try SyncValue(data: Data(String(repeating: "[", count: 100_000).utf8), limit: 1 << 20) }
        #expect(throws: (any Error).self) { try SyncValue(data: Data("[1,2,3]".utf8), limit: 3) }
    }

    @Test func joiningGivesTheSameInAnyOrder() {
        var g = SeededGenerator(seed: 11)
        let macs = ["aaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbb", "cccccccccccccccc"]
        for _ in 0..<300 {
            // three Macs writing one thing, sometimes having seen the others
            var regs = [SyncRegister?](repeating: nil, count: 3), n = [Int64](repeating: 0, count: 3), seenStates: [SyncRegister] = []
            for _ in 0..<12 {
                let i = Int.random(in: 0..<3, using: &g)
                if Bool.random(using: &g) {
                    n[i] += 1
                    let e = SyncEntry(mac: macs[i], n: n[i], at: Double.random(in: 0...5, using: &g).rounded(), value: Bool.random(using: &g) ? .int(Int64.random(in: 0...3, using: &g)) : nil)
                    let new = SyncRegister(e, over: regs[i]?.seen ?? [:])
                    regs[i] = regs[i]?.joined(new) ?? new
                } else if let o = regs[Int.random(in: 0..<3, using: &g)] { regs[i] = regs[i]?.joined(o) ?? o }
                if let r = regs[i] { seenStates.append(r) }
            }
            guard let first = seenStates.first else { continue }
            let one = seenStates.reduce(first) { $0.joined($1) }
            for _ in 0..<4 {
                let other = seenStates.shuffled(using: &g)
                #expect(other.reduce(other[0]) { $0.joined($1) } == one)
            }
            #expect(one.joined(one) == one && !one.entries.isEmpty)
        }
    }

    // MARK: Two Macs

    @Test func offUntilTurnedOn() throws {
        let w = SyncWorld()
        #expect(w.a.sync.status().state == .off)
        #expect(throws: FolderSyncError.off) { try w.a.go() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.folder.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: w.a.library.appendingPathComponent("sync").path))
        #expect(throws: (any Error).self) { try w.a.sync.setUp(folder: w.a.library) }
        #expect(throws: (any Error).self) { try w.a.sync.setUp(folder: w.root.appendingPathComponent("nowhere")) }
    }

    @Test func anEditArrives() throws {
        let w = SyncWorld()
        w.put("one.jpg"); w.put("two.jpg")
        try w.a.edit("one.jpg") { $0.light.exposure = 1.25; $0.light.whiteBalance.kelvin = 5200; $0.crop = CropRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5) }
        try w.a.mark("one.jpg") { $0.rating = 4; $0.flag = .pick; $0.label = .red; $0.keywords = ["Dubai", "Marina"]; $0.texts.title = "Dawn"; $0.location = GPSLocation(latitude: 1, longitude: 2).map { .set($0) } }
        let snap = try w.a.snapshot("one.jpg", "Warm", exposure: 2)
        try w.on()
        try w.a.go()
        let st = try w.b.go()
        #expect(st.state == .upToDate && st.received == 1 && st.conflicts == 0, "\(st)")
        #expect(w.b.settings("one.jpg") == w.a.settings("one.jpg"))
        #expect(w.b.marks("one.jpg") == w.a.marks("one.jpg"))
        #expect(Sidecar.snapshots(for: w.b.photo("one.jpg")) == Sidecar.snapshots(for: w.a.photo("one.jpg")))
        #expect(Sidecar.snapshots(for: w.b.photo("one.jpg")).map(\.id) == [snap])
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: w.b.photo("two.jpg")).path))
        #expect(try w.b.sync.status().macs.map(\.name) == ["Studio"])
        // and back
        try w.b.edit("one.jpg") { $0.light.exposure = -1; $0.crop = CropRect() }
        try w.b.go(); try w.a.go()
        #expect(w.a.settings("one.jpg").light.exposure == -1 && w.a.settings("one.jpg").crop.isFull)
        #expect(w.a.sync.conflicts().isEmpty)
        // a reset too
        try w.a.edit("one.jpg") { $0 = EditSettings() }
        try w.a.go(); try w.b.go()
        #expect(w.b.settings("one.jpg").isDefault && w.b.marks("one.jpg").rating == 4)
        #expect(Sidecar.snapshots(for: w.b.photo("one.jpg")).count == 1)
    }

    @Test func aSecondSyncWritesNothing() throws {
        let w = SyncWorld()
        for i in 0..<10 { w.put("p\(i).jpg"); try w.a.edit("p\(i).jpg") { $0.light.contrast = Double(i + 1) } }
        try w.on(); try w.settle()
        func stamps() -> [String] { [w.folder, w.a.photos, w.b.photos].flatMap { r in (FileManager.default.enumerator(at: r, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map { $0.path + (SafeFiles.stamp($0) ?? "") } }.sorted() }
        let before = stamps()
        for m in [w.a, w.b] { let st = try m.go(); #expect(st.sent == 0 && st.received == 0) }
        #expect(stamps() == before)
    }

    @Test func editsToDifferentThingsMerge() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 0.5 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 1; $0.toneCurve.lights = 20 }
        try w.a.mark("x.jpg") { $0.keywords += ["A"]; $0.texts.title = "T" }
        try w.b.edit("x.jpg") { $0.light.contrast = 30; $0.detail.sharpenAmount = 60 }
        try w.b.mark("x.jpg") { $0.rating = 5; $0.keywords += ["B"] }
        try w.settle()
        for m in [w.a, w.b] {
            let s = m.settings("x.jpg")
            #expect(s.light.exposure == 1 && s.light.contrast == 30 && s.toneCurve.lights == 20 && s.detail.sharpenAmount == 60)
            #expect(m.marks("x.jpg").rating == 5 && Set(m.marks("x.jpg").keywords) == ["A", "B"] && m.marks("x.jpg").texts.title == "T")
            #expect(m.sync.conflicts().isEmpty && Sidecar.snapshots(for: m.photo("x.jpg")).isEmpty)
        }
    }

    @Test func aRealClashKeepsBoth() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 0.5; $0.light.shadows = 10 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.b.edit("x.jpg") { $0.light.exposure = -1; $0.light.contrast = 9 }
        try w.a.mark("x.jpg") { $0.rating = 3; $0.texts.caption = "From A" }
        try w.b.mark("x.jpg") { $0.rating = 5; $0.texts.caption = "From B" }
        try w.settle()
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg"))
        #expect(w.a.marks("x.jpg") == w.b.marks("x.jpg"))
        let shown = w.a.settings("x.jpg").light.exposure, lost = shown == 1 ? -1.0 : 1.0
        for m in [w.a, w.b] {
            let snaps = Sidecar.snapshots(for: m.photo("x.jpg"))
            #expect(snaps.count == 1 && snaps[0].settings.light.exposure == lost && snaps[0].settings.light.shadows == 10, "\(snaps.map(\.name))")
            #expect(snaps.first?.name.hasPrefix(lost == 1 ? "Studio," : "Laptop,") == true)
            let c = m.sync.conflicts()
            #expect(c.map(\.what).sorted() == ["Caption", "Exposure", "Rating"])
            #expect(c.allSatisfy { $0.choices.count == 2 && $0.choices.filter(\.shown).count == 1 && $0.item == "x.jpg" })
            #expect(m.sync.status().conflicts == 3)
        }
        // chosen on one Mac, settled on both
        let c = w.b.sync.conflicts()
        let look = c.first { $0.what == "Exposure" }!, rating = c.first { $0.what == "Rating" }!, caption = c.first { $0.what == "Caption" }!
        try w.b.sync.settle(look.id, mac: look.choices.first { !$0.shown }!.id)
        try w.b.sync.settle(rating.id, mac: rating.choices.first { !$0.shown }!.id)
        try w.b.sync.settle(caption.id)
        let was = w.a.marks("x.jpg")
        try w.b.go(); try w.a.go(); try w.settle()
        for m in [w.a, w.b] {
            #expect(m.sync.conflicts().isEmpty)
            #expect(m.settings("x.jpg").light.exposure == lost && m.settings("x.jpg").light.contrast == 9)
            #expect(m.marks("x.jpg").rating == (was.rating == 3 ? 5 : 3) && m.marks("x.jpg").texts.caption == was.texts.caption)
            #expect(Sidecar.snapshots(for: m.photo("x.jpg")).contains { $0.settings.light.exposure == shown }, "the look that was there is a snapshot now")
        }
        #expect(throws: (any Error).self) { try w.a.sync.settle(look.id) }
    }

    @Test func clashingLooksAreNeverMixed() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 0.1 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.a.go()
        try w.b.edit("x.jpg") { $0.light.exposure = 2; $0.light.contrast = 2 }
        // B's folder part arrives late: A goes on
        let hidden = w.root.appendingPathComponent("late")
        try w.b.go()
        try FileManager.default.moveItem(at: w.shared(w.b), to: hidden)
        for _ in 0..<5 { try w.a.edit("x.jpg") { $0.light.contrast += 1 }; try w.a.go() }
        try? FileManager.default.removeItem(at: w.shared(w.b))
        try FileManager.default.moveItem(at: hidden, to: w.shared(w.b))
        try w.settle()
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg"))
        let l = w.a.settings("x.jpg").light
        #expect((l.exposure, l.contrast) == (1, 5) || (l.exposure, l.contrast) == (2, 2), "\(l)")
        #expect(Sidecar.snapshots(for: w.a.photo("x.jpg")).contains { ($0.settings.light.exposure, $0.settings.light.contrast) == (l.exposure == 1 ? (2, 2) : (1, 5)) })
    }

    @Test func bothEditedBeforeSyncWasEverOn() throws {
        let w = SyncWorld()
        w.put("x.jpg"); w.put("same.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.b.edit("x.jpg") { $0.light.contrast = 40 }
        for m in [w.a, w.b] { try m.edit("same.jpg") { $0.light.exposure = 2 } }
        try w.on(); try w.settle()
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg"))
        for m in [w.a, w.b] {
            let looks = Sidecar.snapshots(for: m.photo("x.jpg")).map { [$0.settings.light.exposure, $0.settings.light.contrast] }
            #expect(looks.contains([1, 0]) && looks.contains([0, 40]), "both looks as they were: \(looks)")
            #expect(Sidecar.snapshots(for: m.photo("same.jpg")).isEmpty && m.sync.conflicts().isEmpty)
        }
    }

    @Test func clocksAnHourApart() throws {
        for late in [-3600.0, 3600] {
            let w = SyncWorld()
            w.b.lateBy = late
            w.put("x.jpg")
            try w.a.edit("x.jpg") { $0.light.exposure = 0.5 }
            try w.on(); try w.settle()
            // one after the other, each having seen the last: the last always stands, whatever the clocks say
            for i in 1...4 {
                let (m, o) = i % 2 == 0 ? (w.a, w.b) : (w.b, w.a)
                try m.edit("x.jpg") { $0.light.exposure = Double(i) }
                try m.go(); try o.go()
                #expect(o.settings("x.jpg").light.exposure == Double(i))
            }
            #expect(w.a.sync.conflicts().isEmpty && Sidecar.snapshots(for: w.a.photo("x.jpg")).isEmpty)
            // without having seen each other: both are kept
            try w.a.edit("x.jpg") { $0.light.exposure = 10 }
            try w.b.edit("x.jpg") { $0.light.exposure = 11 }
            try w.settle()
            #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg") && w.a.sync.conflicts().count == 1)
        }
    }

    // MARK: Deleted things

    @Test func deletedStaysDeleted() throws {
        let w = SyncWorld()
        w.put("x.jpg"); w.put("y.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        _ = try w.a.snapshot("x.jpg", "S", exposure: 3)
        try w.a.mark("x.jpg") { $0.keywords = ["K", "L"] }
        try Sidecar.save(w.a.settings("x.jpg"), for: VirtualCopy.id(for: w.a.photo("x.jpg"), index: 1))
        let trip = try w.a.collections.update { l in
            let set = try l.create("Trips", kind: .set)
            return try l.create("Trip", kind: .collection, in: set, photos: [w.a.photo("x.jpg"), w.a.photo("y.jpg")])
        }
        try w.on(); try w.settle()
        #expect(VirtualCopy.indices(of: w.b.photo("x.jpg")) == [1])
        let there = w.b.collections.load()
        #expect(there.find("Trips/Trip")?.photos == [CollectionLibrary.key(w.b.photo("x.jpg")), CollectionLibrary.key(w.b.photo("y.jpg"))])
        #expect(there.collections.count == w.a.collections.load().collections.count, "Lightroom's own smart collections are one set, not two")

        try Sidecar.save(w.a.settings("x.jpg"), snapshots: [], for: w.a.photo("x.jpg"))
        try w.a.mark("x.jpg") { $0.keywords = ["L"] }
        try FileManager.default.removeItem(at: VirtualCopy.sidecarURL(for: w.a.photo("x.jpg"), index: 1))
        try w.a.collections.update { $0.delete(trip) }
        try w.settle(); try w.settle()
        for m in [w.a, w.b] {
            #expect(Sidecar.snapshots(for: m.photo("x.jpg")).isEmpty && m.marks("x.jpg").keywords == ["L"])
            #expect(VirtualCopy.indices(of: m.photo("x.jpg")).isEmpty)
            #expect(m.collections.load().find("Trip") == nil && m.collections.load().find("Trips") != nil)
        }
        #expect(w.b.sync.earlier().contains { $0.path.hasSuffix(".copy-1.photon.json") }, "what sync removed can be put back")
    }

    @Test func aChangeElsewhereOutlivesADeletion() throws {
        let w = SyncWorld()
        w.put("x.jpg"); w.put("y.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try Sidecar.save(w.a.settings("x.jpg"), for: VirtualCopy.id(for: w.a.photo("x.jpg"), index: 1))
        let c = try w.a.collections.update { try $0.create("C", kind: .collection, photos: [w.a.photo("x.jpg")]) }
        try w.on(); try w.settle()
        try FileManager.default.removeItem(at: VirtualCopy.sidecarURL(for: w.a.photo("x.jpg"), index: 1))
        try w.a.collections.update { $0.delete(c) }
        var e = w.b.settings("x.jpg"); e.light.contrast = 77
        try Sidecar.save(e, for: VirtualCopy.id(for: w.b.photo("x.jpg"), index: 1))
        try w.b.collections.update { l in _ = try l.add([w.b.photo("y.jpg")], to: l.find("C")!.id) }
        try w.settle()
        for m in [w.a, w.b] {
            let i = VirtualCopy.indices(of: m.photo("x.jpg"))
            #expect(i.count == 1 && Sidecar.peek(for: VirtualCopy.id(for: m.photo("x.jpg"), index: i.first ?? 1))?.light == e.light)
            #expect(m.collections.load().find("C")?.photos.count == 2)
        }
    }

    @Test func movingAPhotoToTheTrashKeepsItElsewhere() throws {
        let w = SyncWorld()
        w.put("x.jpg"); w.put("y.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.a.collections.update { _ = try $0.create("C", kind: .collection, photos: [w.a.photo("x.jpg"), w.a.photo("y.jpg")]) }
        try w.on(); try w.settle()
        for u in [w.a.photo("x.jpg"), Sidecar.url(for: w.a.photo("x.jpg"))] { try FileManager.default.removeItem(at: u) }
        try w.a.collections.update { $0.removeEverywhere([w.a.photo("x.jpg")]) }
        try w.settle()
        #expect(w.b.settings("x.jpg").light.exposure == 1 && w.b.collections.load().find("C")?.photos.count == 2)
        #expect(try w.a.go().waitingNames == ["x.jpg"])
        // the same between two syncs, with nobody having noticed it was gone
        for u in [w.b.photo("x.jpg"), Sidecar.url(for: w.b.photo("x.jpg"))] { try FileManager.default.removeItem(at: u) }
        w.put("x.jpg", on: [w.b])
        try w.settle()
        #expect(w.b.settings("x.jpg").light.exposure == 1)
        // a whole folder away, and back
        let aside = w.root.appendingPathComponent("drive")
        try FileManager.default.moveItem(at: w.b.photos, to: aside); try w.settle()
        try FileManager.default.moveItem(at: aside, to: w.b.photos)
        try w.b.edit("x.jpg") { $0.light.exposure = 1; $0.light.contrast = 3 }
        try w.settle()
        #expect(w.b.settings("x.jpg").light.exposure == 1 && w.b.settings("x.jpg").light.contrast == 3 && w.b.sync.conflicts().isEmpty)
        // back again, with its edits
        w.put("x.jpg", on: [w.a])
        try w.a.go()
        #expect(w.a.settings("x.jpg").light.exposure == 1 && w.a.collections.load().find("C")?.photos.count == 2)
    }

    // MARK: A folder in trouble

    @Test func anEmptyOrMissingFolderDeletesNothing() throws {
        let w = SyncWorld()
        for i in 0..<5 { w.put("p\(i).jpg"); try w.a.edit("p\(i).jpg") { $0.light.exposure = Double(i + 1) } }
        try w.a.collections.update { _ = try $0.create("C", kind: .collection, photos: [w.a.photo("p1.jpg")]) }
        try w.on(); try w.settle()
        let names = (0..<5).map { "p\($0).jpg" }, before = try w.a.everything(names), lib = w.b.collections.load()
        let aside = w.root.appendingPathComponent("aside")
        // the drive isn't connected
        try FileManager.default.moveItem(at: w.folder, to: aside)
        var st = try w.b.go()
        #expect(st.state == .waiting && st.message.contains("Shared") && !FileManager.default.fileExists(atPath: w.folder.path))
        #expect(w.b.sync.status().state == .waiting)
        // it's there and empty
        try FileManager.default.createDirectory(at: w.folder, withIntermediateDirectories: true)
        for m in [w.a, w.b] {
            st = try m.go()
            #expect(st.state == .needsYou && st.question == .emptied)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.folder.path).isEmpty, "and nothing is put in it unasked")
        // only its top folders
        try FileManager.default.createDirectory(at: SyncFolder(root: w.folder).macs, withIntermediateDirectories: true)
        #expect(try w.a.go().question == .emptied)
        #expect(try w.a.everything(names) == before && w.b.everything(names) == before && w.b.collections.load() == lib)
        // edits go on meanwhile, and refilling brings all of it back
        try w.a.edit("p0.jpg") { $0.light.exposure = 9 }
        #expect(try w.a.go(FolderSyncRequest(refill: true)).state == .upToDate)
        try w.settle()
        #expect(w.b.settings("p0.jpg").light.exposure == 9 && w.b.settings("p4.jpg").light.exposure == 5)
        // one Mac's part wiped: it's written again, and nobody loses anything
        try FileManager.default.removeItem(at: w.shared(w.a))
        #expect(try w.b.go().state == .upToDate)
        try w.settle()
        #expect(FileManager.default.fileExists(atPath: w.shared(w.a).appendingPathComponent("mac.json").path))
        #expect(try w.a.everything(names) == w.b.everything(names) && w.b.settings("p3.jpg").light.exposure == 4)
    }

    @Test func halfArrivedAndNewerFilesWait() throws {
        let w = SyncWorld()
        for i in 0..<6 { w.put("p\(i).jpg"); try w.a.edit("p\(i).jpg") { $0.light.exposure = Double(i + 1) } }
        try w.on(); try w.settle()
        for i in 0..<6 { try w.a.edit("p\(i).jpg") { $0.light.exposure = Double(i + 10) } }
        try w.a.go()
        let dir = w.shared(w.a), files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("photos-") }.sorted()
        let whole = try files.map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        // cut short at every kind of place
        for cut in [0, 1, 30, 90, whole[0].count / 2, whole[0].count - 1] {
            for (f, d) in zip(files, whole) { try d.prefix(min(cut, d.count - 1)).write(to: dir.appendingPathComponent(f)) }
            let st = try w.b.go()
            #expect(st.state == .problem && !st.problems.isEmpty, "\(cut) \(st)")
            for i in 0..<6 { #expect(w.b.settings("p\(i).jpg").light.exposure == Double(i + 1)) }
        }
        // from a Photon that doesn't exist yet
        for (f, d) in zip(files, whole) { try (Data("PhotonSync 2 \(d.count)\n".utf8) + d).write(to: dir.appendingPathComponent(f)) }
        var st = try w.b.go()
        #expect(st.state == .problem && st.message.contains("newer Photon"), "\(st)")
        // iCloud's stand-in for a file that isn't down yet
        for f in files { try FileManager.default.moveItem(at: dir.appendingPathComponent(f), to: dir.appendingPathComponent(".\(f).icloud")) }
        st = try w.b.go()
        #expect(st.state == .waiting && st.filesArriving == files.count)
        for i in 0..<6 { #expect(w.b.settings("p\(i).jpg").light.exposure == Double(i + 1)) }
        for f in files { try FileManager.default.removeItem(at: dir.appendingPathComponent(".\(f).icloud")) }
        // files marked "not here": not read
        for (f, d) in zip(files, whole) { try d.write(to: dir.appendingPathComponent(f)) }
        let real = w.b.env.isPlaceholder
        w.b.env.isPlaceholder = { $0.path.hasPrefix(dir.path) }
        #expect(try w.b.go().filesArriving > 0 && w.b.settings("p1.jpg").light.exposure == 2)
        w.b.env.isPlaceholder = real
        st = try w.b.go()
        #expect(st.state == .upToDate)
        for i in 0..<6 { #expect(w.b.settings("p\(i).jpg").light.exposure == Double(i + 10)) }
    }

    @Test func conflictedCopiesJustJoin() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.a.go()
        let dir = w.shared(w.a), f = try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasPrefix("photos-") }!
        let old = try Data(contentsOf: dir.appendingPathComponent(f))
        try w.a.edit("x.jpg") { $0.light.exposure = 2 }
        try w.a.go()
        try old.write(to: dir.appendingPathComponent(f.replacingOccurrences(of: ".json", with: " (Studio's conflicted copy 2026-12-24).json")))
        try old.write(to: dir.appendingPathComponent(f.replacingOccurrences(of: ".json", with: " 2.json")))
        try w.settle()
        #expect(w.b.settings("x.jpg").light.exposure == 2 && w.a.settings("x.jpg").light.exposure == 2 && w.b.sync.conflicts().isEmpty)
    }

    @Test func partsFromANewerPhotonWaitAndPassThrough() throws {
        let w = SyncWorld()
        let c = SyncMac("Third", in: w.root)
        w.put("x.jpg", on: [w.a, w.b, c])
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on([w.a, w.b, c]); try w.settle([w.a, w.b, c])
        // A's part says something this version doesn't know, and a treatment it can't show
        let dir = w.shared(w.a), f = try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasPrefix("photos-") }!
        var v = try SyncFolder.read(dir.appendingPathComponent(f))
        func set(_ v: inout SyncValue, _ path: [String], _ new: SyncValue) {
            guard case .object(var o) = v else { return }
            if path.count == 1 { o[path[0]] = new } else { var x = o[path[0]] ?? .object([:]); set(&x, Array(path.dropFirst()), new); o[path[0]] = x }
            v = .object(o)
        }
        let id = v["records"]!.object!.keys.first!, mac = w.a.sync.device().id
        let new = SyncRegister(SyncEntry(mac: mac, n: 5000, at: 1, value: .object(["mode": .string("dream"), "x": .int(1)])), over: [:]).json
        set(&v, ["records", id, "values", "m/d/light.dream"], new)
        set(&v, ["records", id, "values", "m/flag"], SyncRegister(SyncEntry(mac: mac, n: 5001, at: 1, value: .string("maybe")), over: [:]).json)
        try SyncFolder.sealed(v).write(to: dir.appendingPathComponent(f))
        try w.b.edit("x.jpg") { $0.light.contrast = 5 }
        let st = try w.b.go()
        #expect(st.problems.contains { $0.contains("newer Photon") }, "\(st)")
        #expect(w.b.settings("x.jpg").light.exposure == 1 && w.b.settings("x.jpg").light.contrast == 5 && w.b.marks("x.jpg").flag == .none)
        let g = w.shared(w.b).appendingPathComponent(f)
        #expect(try SyncFolder.read(g)["records"]?[id]?["values"]?["m/d/light.dream"] == new, "kept for the Mac that knows it")
    }

    // MARK: Which photo is which

    @Test func sameNameDifferentPhoto() throws {
        let w = SyncWorld()
        w.put("DSC0001.jpg", SyncWorld.bytes("a"), on: [w.a]); w.put("DSC0001.jpg", SyncWorld.bytes("b"), on: [w.b])
        try w.a.edit("DSC0001.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: w.b.photo("DSC0001.jpg")).path))
        var st = try w.b.go()
        #expect(st.photosWaiting == 1 && st.waitingNames == ["DSC0001.jpg"])
        try w.b.edit("DSC0001.jpg") { $0.light.exposure = -3 }
        try w.settle()
        #expect(w.a.settings("DSC0001.jpg").light.exposure == 1 && w.b.settings("DSC0001.jpg").light.exposure == -3 && w.b.sync.conflicts().isEmpty)
        // the same photo under another name, in a folder that's another one here
        w.put("renamed.jpg", SyncWorld.bytes("a"), on: [w.b])
        st = try w.b.go()
        #expect(w.b.settings("renamed.jpg").light.exposure == 1 && st.photosWaiting == 0)
        // the same size, start, middle and end isn't enough
        var x = SyncWorld.bytes("big", 1_000_000), y = x
        x[300_000] = 1; y[300_000] = 2
        w.put("big.tif", x, on: [w.a]); w.put("big.tif", y, on: [w.b])
        try w.a.edit("big.tif") { $0.light.exposure = 4 }
        try w.settle()
        #expect(w.b.settings("big.tif").isDefault)
    }

    @Test func oneFileTwiceOnAMac() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        w.put("copy of x.jpg", SyncWorld.bytes("x.jpg"), on: [w.b])
        try w.b.edit("x.jpg") { $0.light.exposure = 1 }
        try w.b.edit("copy of x.jpg") { $0.light.exposure = 2 }
        try w.a.edit("x.jpg") { $0.light.exposure = 3 }
        try w.on()
        try w.a.go()
        let st = try w.b.go()
        #expect(st.uncertain.count == 1 && w.b.settings("x.jpg").light.exposure == 1 && w.b.settings("copy of x.jpg").light.exposure == 2, "which one is meant isn't known: neither is touched")
    }

    @Test func aPhotoThatChangedPlaces() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        let other = w.b.photos.appendingPathComponent("Selects", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        w.b.env.folders.append(other)
        for u in [w.b.photo("x.jpg"), Sidecar.url(for: w.b.photo("x.jpg"))] { try FileManager.default.moveItem(at: u, to: other.appendingPathComponent(u.lastPathComponent)) }
        try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 5 }
        try w.settle()
        #expect(Sidecar.peek(for: other.appendingPathComponent("x.jpg"))?.light.exposure == 5)
        #expect(w.b.sync.conflicts().isEmpty && Sidecar.snapshots(for: other.appendingPathComponent("x.jpg")).isEmpty)
    }

    // MARK: Safety

    @Test func hostileFilesDoNothing() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        let bad = SyncFolder(root: w.folder).mac("dddddddddddddddd")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let id = try SyncPhoto.identity(w.b.photo("x.jpg"))!.id
        var n: Int64 = 0
        func reg(_ v: SyncValue) -> SyncValue { n += 1; return SyncRegister(SyncEntry(mac: "dddddddddddddddd", n: n, at: 9e9, value: v), over: [:]).json }
        let retouch: SyncValue = .object(["quarterTurns": .int(0), "crop": .object(["x": .int(0)]), "layers": .array([.object(["fills": .array([.object(["file": .string("../../../evil.png")])])])])])
        let values: [String: SyncValue] = [
            "m/kept/../../evil": reg(.string("x")), "c../../../x/copy": reg(.bool(true)), "cNOTANID/copy": reg(.bool(true)), "m/d/place": reg(retouch),
            "m/snap/nope": reg(.int(3)), "m/d/light.contrast": reg(.double(1e300)), "m/d/hsl": reg(.array([])), "m/rating": reg(.int(99)), "m/title": reg(.object(["file": .string("/etc/passwd")])),
            "m/d/lens": reg(.object(["profile": .object(["file": .string("/etc/passwd")])])),
        ]
        let rec: SyncValue = .object(["info": .object(["name": .string("../../x.jpg"), "size": .int(-5)]), "fills": .object(["../../../evil.png": .object(["size": .int(4), "sha": .string(SyncFolder.sha(Data("evil".utf8)))])]), "values": .object(values)])
        let part = String(id.prefix(2))
        try SyncFolder.sealed(.object(["kind": .string("photos"), "records": .object([id: rec, "../../../etc": rec, part + "zz": rec])])).write(to: bad.appendingPathComponent("photos-\(part).json"))
        let lib: [String: SyncValue] = ["col/../../x/kind": reg(.string("collection")), "col/\(UUID().uuidString)/kind": reg(.string("hologram")),
                                        "kw/a|b": reg(.object(["name": .string("a|b")])), "zzz": reg(.null)]
        try SyncFolder.sealed(.object(["kind": .string("library"), "records": .object(["library": .object(["info": .object([:]), "fills": .object([:]), "values": .object(lib)])])])).write(to: bad.appendingPathComponent("library.json"))
        try SyncFolder.sealed(.object(["kind": .string("mac"), "name": .string("Evil\n\u{1b}[2J" + String(repeating: "x", count: 5000)), "at": .double(1e308)])).write(to: bad.appendingPathComponent("mac.json"))
        // links out of the folder, pipes, and things that aren't files
        let secret = w.root.appendingPathComponent("secret.json")
        try SyncFolder.sealed(.object([:])).write(to: secret)
        try FileManager.default.createSymbolicLink(at: bad.appendingPathComponent("photos-aa.json"), withDestinationURL: secret)
        mkfifo(bad.appendingPathComponent("photos-ab.json").path, 0o644)
        try FileManager.default.createDirectory(at: bad.appendingPathComponent("photos-ac.json"), withIntermediateDirectories: true)
        try Data(count: 300).write(to: bad.appendingPathComponent("photos-ad.json"))
        try FileManager.default.createSymbolicLink(at: SyncFolder(root: w.folder).mac("eeeeeeeeeeeeeeee"), withDestinationURL: w.a.library)
        try FileManager.default.createDirectory(at: SyncFolder(root: w.folder).macs.appendingPathComponent("..hello"), withIntermediateDirectories: true)

        let before = Set((FileManager.default.enumerator(at: w.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map(\.path))
        let st = try w.b.go()
        #expect(st.state == .problem && !st.problems.isEmpty)
        #expect(w.b.settings("x.jpg").light.exposure == 1 && w.b.settings("x.jpg").light.contrast == 0 && w.b.settings("x.jpg").layers.isEmpty)
        #expect((0...5).contains(w.b.marks("x.jpg").rating))
        #expect(st.macs.first { $0.id.hasPrefix("dddd") }.map { $0.name.count <= 64 && !$0.name.contains("\n") } != false)
        let new = (FileManager.default.enumerator(at: w.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map(\.path).filter { !before.contains($0) }
        let ok = [w.b.library.path + "/sync/", w.b.photo("x.jpg").path + ".photon.json", w.shared(w.b).path]
        #expect(new.allSatisfy { p in ok.contains { p.contains($0) } }, "\(new)")
        try w.settle()
        #expect(w.a.settings("x.jpg").light.exposure == 1)
    }

    @Test func numbersLargeEnoughToStopAProgramAreLeftOut() {
        #expect(!SyncValue.object(["a": .array([.double(1e300)])]).isSafe && !SyncValue.object(["file": .string("a/b")]).isSafe && !SyncValue.object(["file": .string("..")]).isSafe)
        #expect(SyncValue.object(["a": .int(5), "file": .string("x.png")]).isSafe)
        #expect(!SyncFolder.isFill("../x.png") && !SyncFolder.isFill("x.png") && !SyncFolder.isFill(UUID().uuidString + ".png/") && SyncFolder.isFill(UUID().uuidString + ".exr"))
    }

    @Test func onlySidecarsAndLibraryFilesAreWritten() throws {
        let w = SyncWorld()
        w.put("x.arw"); w.put("y.jpg")
        try Data("<x:xmpmeta xmlns:x='adobe:ns:meta/'/>".utf8).write(to: w.b.photo("x.xmp"))
        try w.a.edit("x.arw") { $0.light.exposure = 1 }
        try w.a.mark("x.arw") { $0.rating = 5 }
        try w.on()
        let originals = ["x.arw", "y.jpg", "x.xmp"].map { SafeFiles.stamp(w.b.photo($0)) }
        try w.settle()
        #expect(["x.arw", "y.jpg", "x.xmp"].map { SafeFiles.stamp(w.b.photo($0)) } == originals)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: w.b.photos.path)) == ["x.arw", "y.jpg", "x.xmp", "x.arw.photon.json"])
        #expect(w.b.marks("x.arw").rating == 5)
        let all = FileManager.default.enumerator(at: w.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(all.allSatisfy { $0.hasDirectoryPath || $0.pathExtension == "json" })
        for f in all where f.pathExtension == "json" { #expect(!String(decoding: try Data(contentsOf: f), as: UTF8.self).contains(w.root.lastPathComponent), "no path of this Mac's is in the folder") }
    }

    @Test func whatItReplacesCanBePutBack() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.b.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 7 }
        try w.a.go(); try w.b.go()
        #expect(w.b.settings("x.jpg").light.exposure == 7)
        let e = try #require(w.b.sync.earlier().first { $0.name == "x.jpg.photon.json" })
        try w.b.sync.restore(e.id)
        #expect(w.b.settings("x.jpg").light.exposure == 1)
        try w.settle()
        #expect(w.a.settings("x.jpg").light.exposure == 1, "and it's an edit like any other")
        #expect(throws: (any Error).self) { try w.b.sync.restore("../../settings") }
    }

    @Test func aSaveInTheMeantimeIsNotOverwritten() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 2 }
        try w.a.go()
        nonisolated(unsafe) var once = true
        let b = w.b
        w.b.env.step = { s in if s == "state", once { once = false; try b.edit("x.jpg") { $0.light.exposure = 3 } } }
        try w.b.go()
        #expect(([w.b.settings("x.jpg").light.exposure] + Sidecar.snapshots(for: w.b.photo("x.jpg")).map(\.settings.light.exposure)).contains(3))
        w.b.env.step = nil
        try w.settle()
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg") && w.a.sync.conflicts().count == 1)
        let all = [w.a.settings("x.jpg").light.exposure] + Sidecar.snapshots(for: w.a.photo("x.jpg")).map(\.settings.light.exposure)
        #expect(Set(all) == [2, 3])
    }

    @Test func damagedOrNewerSidecarsAreLeftAlone() throws {
        let w = SyncWorld()
        w.put("x.jpg"); w.put("y.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }; try w.a.edit("y.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        let bad = Data("{ not json".utf8), newer = Data(#"{"version": 99, "light": {"exposure": 5}}"#.utf8)
        try bad.write(to: Sidecar.url(for: w.b.photo("x.jpg"))); try newer.write(to: Sidecar.url(for: w.b.photo("y.jpg")))
        for n in ["x.jpg", "y.jpg"] { try w.a.edit(n) { $0.light.exposure = 2 } }
        try w.a.go()
        let st = try w.b.go()
        #expect(st.state == .problem && st.problems.count == 2)
        #expect(try Data(contentsOf: Sidecar.url(for: w.b.photo("x.jpg"))) == bad && Data(contentsOf: Sidecar.url(for: w.b.photo("y.jpg"))) == newer)
        try w.a.go()
        #expect(w.a.settings("x.jpg").light.exposure == 2)
    }

    @Test func manyEditsGoneAtOnceIsAQuestion() throws {
        let w = SyncWorld()
        let names = (0..<30).map { "p\($0).jpg" }
        for n in names { w.put(n); try w.a.edit(n) { $0.light.exposure = 1 } }
        try w.on(); try w.settle()
        for n in names { try FileManager.default.removeItem(at: Sidecar.url(for: w.b.photo(n))) }
        for _ in 0..<2 {
            let st = try w.b.go()
            #expect(st.state == .needsYou && st.question == .resets, "\(st)")
            try w.a.go()
            #expect(names.allSatisfy { w.a.settings($0).light.exposure == 1 })
        }
        #expect(try w.b.go(FolderSyncRequest(resets: .bringBack)).state == .upToDate)
        #expect(names.allSatisfy { w.b.settings($0).light.exposure == 1 })
        for n in names { try FileManager.default.removeItem(at: Sidecar.url(for: w.b.photo(n))) }
        try w.b.go()
        try w.b.go(FolderSyncRequest(resets: .accept)); try w.a.go()
        #expect(names.allSatisfy { w.a.settings($0).isDefault })
        // a few are just resets
        try w.a.edit("p1.jpg") { $0.light.exposure = 3 }; try w.settle()
        try FileManager.default.removeItem(at: Sidecar.url(for: w.b.photo("p1.jpg")))
        try w.settle()
        #expect(w.a.settings("p1.jpg").isDefault)
    }

    @Test func aLostCollectionsFileIsNotADeletion() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.collections.update { _ = try $0.create("C", kind: .collection, photos: [w.a.photo("x.jpg")]) }
        try w.on(); try w.settle()
        try FileManager.default.removeItem(at: w.b.collections.file)
        try w.settle()
        #expect(w.a.collections.load().find("C") != nil && w.b.collections.load().find("C")?.photos.count == 1)
        // the app starts one with Lightroom's defaults as soon as it looks
        try FileManager.default.removeItem(at: w.b.collections.file)
        _ = w.b.collections.load()
        try w.settle()
        #expect(w.a.collections.load().find("C") != nil && w.b.collections.load().find("C")?.photos.count == 1)
        #expect(w.b.collections.load().collections.count == w.a.collections.load().collections.count)
        // a damaged one is left alone
        try Data("nope".utf8).write(to: w.b.collections.file)
        #expect(try w.b.go().state == .problem)
        try w.a.go()
        #expect(try Data(contentsOf: w.b.collections.file) == Data("nope".utf8) && w.a.collections.load().find("C") != nil)
    }

    // MARK: Library

    /// A collection's own stacks go to the other Mac, change there and come back, and come apart.
    @Test func stacksInACollection() throws {
        let w = SyncWorld(), names = ["x.jpg", "y.jpg", "z.jpg"]
        for n in names { w.put(n) }
        try w.a.collections.update { l in _ = try l.create("Best", kind: .collection, photos: names.map { w.a.photo($0) }) }
        try w.on(); try w.settle()
        func piles(_ m: SyncMac) -> [String] {
            let c = m.collections.load().find("Best")!
            return StackLayout.members(c.photos.map { ($0, c.stacks[$0]) }).map { $0.ids.map { ($0 as NSString).lastPathComponent.prefix(1) }.joined() }
        }
        func stack(_ m: SyncMac, _ order: [String]) throws {
            try m.collections.update { l in
                try l.setStacks(names.map { n in (m.photo(n), order.firstIndex(of: n).map { PhotoStack(id: "s", top: $0 == 0, collapsed: false, place: $0) }) }, in: l.find("Best")!.id)
            }
        }
        try stack(w.a, ["z.jpg", "x.jpg"]); try w.settle()
        #expect(piles(w.b) == ["zx"] && piles(w.a) == ["zx"])
        try stack(w.b, ["y.jpg", "z.jpg", "x.jpg"]); try w.settle()
        #expect(piles(w.a) == ["yzx"])
        try stack(w.a, []); try w.settle()
        #expect(piles(w.b) == [] && w.b.collections.load().find("Best")?.photos.count == 3 && w.b.collections.load().find("Best")?.stacks.isEmpty == true)
    }

    @Test func collectionsAndKeywords() throws {
        let w = SyncWorld()
        for n in ["x.jpg", "y.jpg"] { w.put(n) }
        try Sidecar.save(EditSettings(), for: VirtualCopy.id(for: w.a.photo("x.jpg"), index: 1))
        try w.a.collections.update { l in
            let s = try l.create("Work", kind: .set)
            _ = try l.create("Best", kind: .collection, in: s, photos: [VirtualCopy.id(for: w.a.photo("x.jpg"), index: 1), w.a.photo("y.jpg")])
            _ = try l.create("Red", kind: .smart, in: s, rules: SmartRuleGroup(rules: [SmartRule(.labelColor, .is, "red")]))
        }
        try w.b.collections.update { l in _ = try l.create("Best", kind: .collection, in: try l.create("Work", kind: .set), photos: [w.b.photo("x.jpg")]) }
        try KeywordStore(folder: w.a.library).update { try $0.create(KeywordTag("Places")); try $0.create(KeywordTag("Dubai", parent: "Places", synonyms: ["DXB"])) }
        try w.on(); try w.settle()
        let a = w.a.collections.load(), b = w.b.collections.load()
        #expect(Set(a.collections.map { a.path(of: $0.id) }) == Set(b.collections.map { b.path(of: $0.id) }))
        #expect(a.collections.filter { $0.name == "Work" }.count == 1 && a.collections.filter { $0.name.hasPrefix("Best") }.count == 2, "\(a.collections.map(\.name))")
        #expect(b.find("Work/Red")?.rules == a.find("Work/Red")?.rules)
        #expect(b.collections.filter { $0.name.hasPrefix("Best") }.map(\.photos.count).sorted() == [1, 2])
        #expect(KeywordStore(folder: w.b.library).load().path(of: "dubai") == "Places|Dubai")
        // a rename here and a move there are both kept
        try w.a.collections.update { l in try l.rename(l.find("Work/Red")!.id, to: "Crimson") }
        try w.b.collections.update { l in try l.move(l.find("Work/Red")!.id, into: nil) }
        try w.settle()
        for m in [w.a, w.b] { #expect(m.collections.load().find("Crimson")?.parent == nil && m.collections.load().find("Red") == nil) }
        // a set moved into each other can't make a circle
        for m in [w.a, w.b] { try m.collections.update { _ = try $0.create(m === w.a ? "S1" : "S2", kind: .set) }; try w.settle() }
        try w.a.collections.update { l in try l.move(l.find("S1")!.id, into: l.find("S2")!.id) }
        try w.b.collections.update { l in try l.move(l.find("S2")!.id, into: l.find("S1")!.id) }
        try w.settle()
        for m in [w.a, w.b] { let l = m.collections.load(); #expect(l.rows().count == l.collections.count) }
        #expect(w.a.collections.load().path(of: w.a.collections.load().find("S1")!.id) == w.b.collections.load().path(of: w.b.collections.load().find("S1")!.id))
    }

    @Test func peopleStayOutUntilAskedFor() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.mark("x.jpg") { $0.keywords = ["Beach", "Zed Person"]; $0.faces = [PhotoFace(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), name: "Zed Person")] }
        _ = try KeywordStore(folder: w.a.library).person("Zed Person")
        try w.on(); try w.settle()
        func inFolder() throws -> Bool { try (FileManager.default.enumerator(at: w.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }.contains { String(decoding: try Data(contentsOf: $0), as: UTF8.self).lowercased().contains("zed person") } }
        #expect(try !inFolder() && w.b.marks("x.jpg").keywords == ["Beach"] && w.b.marks("x.jpg").faces.isEmpty)
        try w.b.mark("x.jpg") { $0.rating = 2 }
        try w.settle()
        #expect(w.a.marks("x.jpg").faces.count == 1 && w.a.marks("x.jpg").rating == 2 && w.a.marks("x.jpg").keywords.count == 2)
        // on for one Mac: the other still doesn't take it in
        try w.a.sync.setPeople(true); try w.settle()
        #expect(try inFolder() && w.b.marks("x.jpg").faces.isEmpty && w.b.marks("x.jpg").keywords == ["Beach"])
        try w.b.sync.setPeople(true); try w.settle()
        #expect(w.b.marks("x.jpg").faces == w.a.marks("x.jpg").faces && Set(w.b.marks("x.jpg").keywords) == ["Beach", "Zed Person"])
        // off again takes nothing from anybody
        try w.a.sync.setPeople(false); try w.settle()
        #expect(w.b.marks("x.jpg").faces.count == 1 && w.a.marks("x.jpg").faces.count == 1)
    }

    @Test func removePicturesComeAlong() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        let name = UUID().uuidString + ".png", png = SyncWorld.bytes("fill", 3000)
        try FileHygiene.makeDirectory(FillStore.folder(for: w.a.photo("x.jpg")))
        try png.write(to: FillStore.folder(for: w.a.photo("x.jpg")).appendingPathComponent(name))
        var r = Retouch()
        r.fills = [FillPatch(file: name, x: 0.1, y: 0.1, w: 0.2, h: 0.2, engine: "test")]
        try w.a.edit("x.jpg") { $0.layers = [Layer(.retouch(r))] }
        try w.on(); try w.a.go()
        // the picture is late: the edit waits for it
        let f = w.shared(w.a).appendingPathComponent("fills/\(name)"), whole = try Data(contentsOf: f)
        try whole.prefix(1000).write(to: f)
        #expect(try w.b.go().state == .waiting && w.b.settings("x.jpg").layers.isEmpty)
        try whole.write(to: f)
        #expect(try w.b.go().state == .upToDate && w.b.settings("x.jpg").layers == w.a.settings("x.jpg").layers)
        #expect(try Data(contentsOf: FillStore.folder(for: w.b.photo("x.jpg")).appendingPathComponent(name)) == png)
    }

    @Test func pausedAndStopped() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        try w.b.sync.setPaused(true)
        try w.a.edit("x.jpg") { $0.light.exposure = 2 }
        try w.a.go()
        #expect(try w.b.go().state == .paused && w.b.settings("x.jpg").light.exposure == 1)
        try w.b.sync.setPaused(false); try w.b.go()
        #expect(w.b.settings("x.jpg").light.exposure == 2)
        let files = try FileManager.default.subpathsOfDirectory(atPath: w.folder.path)
        try w.b.sync.stop()
        #expect(w.b.sync.status().state == .off && w.b.settings("x.jpg").light.exposure == 2)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: w.folder.path) == files)
        // on again: what happened in between is taken up
        try w.b.edit("x.jpg") { $0.light.contrast = 8 }
        try w.a.edit("x.jpg") { $0.light.shadows = 8 }
        try w.b.sync.setUp(folder: w.folder); try w.settle()
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg") && w.a.settings("x.jpg").light.contrast == 8 && w.a.settings("x.jpg").light.shadows == 8 && w.a.sync.conflicts().isEmpty)
    }

    @Test func aLibraryCopiedToAnotherMacIsAMacOfItsOwn() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        let first = w.a.sync.device().id
        w.a.env.hardware = "another"
        #expect(w.a.sync.device().id != first)
        try w.a.edit("x.jpg") { $0.light.exposure = 2 }
        try w.settle()
        #expect(w.b.settings("x.jpg").light.exposure == 2 && w.b.sync.conflicts().isEmpty)
    }

    @Test func notesPutBackFromABackupDoNoHarm() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        let old = w.root.appendingPathComponent("old")
        try FileManager.default.copyItem(at: w.a.library, to: old)
        for i in 2...4 { try w.a.edit("x.jpg") { $0.light.exposure = Double(i) }; try w.settle() }
        try FileManager.default.removeItem(at: w.a.library)
        try FileManager.default.copyItem(at: old, to: w.a.library)
        try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 9 }
        try w.settle()
        #expect(w.a.settings("x.jpg").light.exposure == 9 && w.b.settings("x.jpg").light.exposure == 9)
        // and lost altogether
        try FileManager.default.removeItem(at: w.a.library.appendingPathComponent("sync"))
        try w.a.sync.setUp(folder: w.folder)
        try w.settle()
        #expect(w.a.settings("x.jpg").light.exposure == 9 && w.b.settings("x.jpg").light.exposure == 9 && w.a.sync.conflicts().isEmpty)
    }

    @Test func damagedNotesAreMadeAgain() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.a.collections.update { _ = try $0.create("C", kind: .collection, photos: [w.a.photo("x.jpg")]) }
        try w.on(); try w.settle()
        let state = w.a.library.appendingPathComponent("sync/state")
        for f in try FileManager.default.contentsOfDirectory(atPath: state.path) { try Data("{".utf8).write(to: state.appendingPathComponent(f)) }
        try Data("junk".utf8).write(to: w.a.library.appendingPathComponent("sync/index.json"))
        try w.b.edit("x.jpg") { $0.light.exposure = 2 }
        try w.b.go(); try w.a.go(); try w.settle()
        // without its notes a Mac can't know which came first, so both are kept
        #expect(w.a.settings("x.jpg") == w.b.settings("x.jpg"))
        let looks = [w.a.settings("x.jpg").light.exposure] + Sidecar.snapshots(for: w.a.photo("x.jpg")).map(\.settings.light.exposure)
        #expect(looks.contains(2), "\(looks)")
        #expect(w.a.collections.load().find("C")?.photos.count == 1 && w.b.collections.load().find("C")?.photos.count == 1)
        #expect(w.a.collections.load().collections.count == w.b.collections.load().collections.count)
    }

    @Test func aFolderThatCantBeWrittenIsSaid() throws {
        let w = SyncWorld()
        w.put("x.jpg")
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.settle()
        try w.a.edit("x.jpg") { $0.light.exposure = 2 }
        let dir = w.shared(w.a)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        let st = try w.a.go()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        #expect(st.state == .problem && !st.message.isEmpty && w.a.sync.status().state == .problem)
        #expect(try w.a.go().state == .upToDate)
        try w.b.go()
        #expect(w.b.settings("x.jpg").light.exposure == 2)
    }

    @Test func theSameNameAndMomentWithOtherBytesIsSaidNotTaken() throws {
        let w = SyncWorld()
        func jpeg(_ quality: Double) throws -> Data {
            let c = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1)); c.fill(CGRect(x: 5, y: 5, width: 40, height: 30))
            let d = NSMutableData(), dest = try #require(CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(c.makeImage()), [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:03:04 05:06:07"]] as CFDictionary)
            #expect(CGImageDestinationFinalize(dest))
            return d as Data
        }
        w.put("x.jpg", try jpeg(0.9), on: [w.a]); w.put("x.jpg", try jpeg(0.4), on: [w.b])
        try w.a.edit("x.jpg") { $0.light.exposure = 1 }
        try w.on(); try w.a.go()
        for _ in 0..<2 {
            let st = try w.b.go()
            #expect(st.uncertain.count == 1 && st.photosWaiting == 1, "\(st)")
        }
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: w.b.photo("x.jpg")).path))
    }

    @Test func theOpenAppIsAskedInsteadOfPassedBy() async throws {
        let w = SyncWorld()
        try w.on()
        #expect(!w.a.sync.appIsOpen)
        var claim = w.a.sync.claimForApp()
        #expect(claim != nil && w.a.sync.appIsOpen && w.a.sync.claimForApp() == nil)
        let a = w.a
        // The app is another program, so it gets a thread of its own: asking holds the one it's on, and on a busy
        // Mac the others Swift has for tasks can all be taken.
        let app = AsyncStream<Bool> { said in
            Thread.detachNewThread {
                let end = Date().addingTimeInterval(60)
                while Date() < end {
                    if a.sync.takeAsk() { said.yield((try? a.go()) != nil); break }
                    usleep(20_000)
                }
                said.finish()
            }
        }
        #expect(try w.a.sync.askApp(wait: 60).state == .upToDate)
        #expect(await app.first { _ in true } == true)
        #expect(throws: FolderSyncError.busy) { try w.a.sync.askApp(wait: 0.3) }
        #expect(!w.a.sync.takeAsk(), "nothing is left asking")
        claim = nil
        #expect(!w.a.sync.appIsOpen)
    }
}
