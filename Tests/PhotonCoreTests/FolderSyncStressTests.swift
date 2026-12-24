import Foundation
import Testing
@testable import PhotonCore

struct SeededGenerator: RandomNumberGenerator {
    var s: UInt64
    init(seed: UInt64) { s = seed }
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Crashes, three Macs, a long random run, and how long it takes.
@Suite(.serialized) struct FolderSyncStressTests {
    struct Crash: Error {}

    @Test func aCrashBetweenAnyTwoWritesLosesNothing() throws {
        var n = 0, tried = 0
        while true {
            let w = SyncWorld()
            for p in ["x.jpg", "y.jpg"] { w.put(p); try w.a.edit(p) { $0.light.exposure = 0.5 } }
            try Sidecar.save(EditSettings(), for: VirtualCopy.id(for: w.a.photo("y.jpg"), index: 1))
            try w.a.collections.update { _ = try $0.create("C", kind: .collection, photos: [w.a.photo("x.jpg")]) }
            try w.on()
            try w.settle()
            // news on both sides, with one clash and one deletion
            try w.a.edit("x.jpg") { $0.light.exposure = 1 }
            try w.b.edit("x.jpg") { $0.light.exposure = 2 }
            try w.b.mark("x.jpg") { $0.rating = 3 }
            try w.a.mark("y.jpg") { $0.keywords = ["k"] }
            try FileManager.default.removeItem(at: VirtualCopy.sidecarURL(for: w.a.photo("y.jpg"), index: 1))
            try w.a.collections.update { l in _ = try l.add([w.a.photo("y.jpg")], to: l.find("C")!.id) }
            try w.a.go()
            nonisolated(unsafe) var left = n, crashed = false, at = ""
            for m in [w.b, w.a] {
                m.env.step = { s in if !crashed { if left == 0 { crashed = true; at = s; throw Crash() }; left -= 1 } }
            }
            for m in [w.b, w.a] {
                do { try m.go() } catch is Crash {
                    // both sides can be read as they stand
                    for x in [w.a, w.b] { for p in ["x.jpg", "y.jpg"] { #expect(throws: Never.self) { _ = try Sidecar.load(for: x.photo(p)) } } }
                    for f in (FileManager.default.enumerator(at: w.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []) where f.pathExtension == "json" { #expect(throws: Never.self) { _ = try SyncFolder.read(f) } }
                }
            }
            for m in [w.a, w.b] { m.env.step = nil }
            try w.settle()
            tried += crashed ? 1 : 0
            let a = try w.a.everything(["x.jpg", "y.jpg"]), b = try w.b.everything(["x.jpg", "y.jpg"])
            #expect(a == b, "after a stop at \(at) (\(n))")
            let looks = Set([w.a.settings("x.jpg").light.exposure] + Sidecar.snapshots(for: w.a.photo("x.jpg")).map(\.settings.light.exposure))
            #expect(looks == [1, 2], "\(at) \(looks)")
            #expect(Sidecar.snapshots(for: w.a.photo("x.jpg")).count == 1, "\(at)")
            #expect(w.a.marks("x.jpg").rating == 3 && w.b.marks("y.jpg").keywords == ["k"] && VirtualCopy.indices(of: w.b.photo("y.jpg")).isEmpty, "\(at)")
            #expect(w.b.collections.load().find("C")?.photos.count == 2 && w.a.collections.load().find("C")?.photos.count == 2, "\(at)")
            #expect(w.a.sync.conflicts().count == 1 && w.b.sync.conflicts().count == 1, "\(at)")
            if !crashed { break }
            n += 1
        }
        #expect(tried > 10, "stopped at \(tried) places")
        print("folder-sync: stopped at \(tried) places")
    }

    @Test func threeMacs() throws {
        let w = SyncWorld()
        let c = SyncMac("Mini", in: w.root), all = [w.a, w.b, c]
        w.put("x.jpg", on: all); w.put("y.jpg", on: [w.a, c])
        try w.a.edit("x.jpg") { $0.light.exposure = 0.5 }
        try w.on(all); try w.settle(all)
        #expect(c.settings("x.jpg").light.exposure == 0.5)
        // y isn't on B, which passes it on all the same
        try w.a.edit("y.jpg") { $0.light.exposure = 7 }
        try w.a.go(); try w.b.go()
        try FileManager.default.removeItem(at: w.shared(w.a))
        try c.go()
        #expect(c.settings("y.jpg").light.exposure == 7)
        for (i, m) in all.enumerated() { try m.edit("x.jpg") { $0.light.exposure = Double(i + 1) } }
        try w.settle(all)
        let s = all.map { $0.settings("x.jpg").light.exposure }
        #expect(Set(s).count == 1)
        for m in all {
            let looks = Sidecar.snapshots(for: m.photo("x.jpg")).map(\.settings.light.exposure)
            #expect(Set(looks + [s[0]]) == [1, 2, 3] && looks.count == 2, "\(looks)")
            #expect(m.sync.conflicts().first?.choices.count == 3)
        }
        try c.sync.settle(c.sync.conflicts()[0].id)
        try w.settle(all)
        #expect(all.allSatisfy { $0.sync.conflicts().isEmpty })
    }

    /// Many edits, syncs, and files that come late, twice, half or not at all; then everything arrives.
    @Test(arguments: [1, 2, 3, 4, 5, 6] as [UInt64]) func aLongRandomRunEndsTheSameEverywhere(seed: UInt64) throws {
        var g = SeededGenerator(seed: seed)
        // each Mac has its own copy of the folder, and a careless service carries files between them
        let w = SyncWorld()
        let c = SyncMac("Mini", in: w.root), all = [w.a, w.b, c]
        let names = (0..<6).map { "p\($0).jpg" }
        for n in names { w.put(n, on: all) }
        let folders = all.map { m in w.root.appendingPathComponent("cloud \(m.name)", isDirectory: true) }
        for (m, f) in zip(all, folders) { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true); try m.sync.setUp(folder: f) }
        w.b.lateBy = 3600; c.lateBy = -5000
        func own(_ i: Int) -> URL { SyncFolder(root: folders[i]).mac(all[i].sync.device().id) }
        func carry(_ i: Int, to j: Int, broken: Bool) throws {
            let from = own(i), to = SyncFolder(root: folders[j]).mac(all[i].sync.device().id)
            guard let list = try? FileManager.default.contentsOfDirectory(atPath: from.path) else { return }
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            for f in list where f.hasSuffix(".json") {
                var d = try Data(contentsOf: from.appendingPathComponent(f)), name = f
                if broken {
                    let r = Int.random(in: 0..<10, using: &g)
                    if r < 4 { continue }
                    if r == 4 { d = d.prefix(Int.random(in: 0..<d.count, using: &g)) }
                    if r == 5 { name = f.replacingOccurrences(of: ".json", with: " 2.json") }
                }
                try d.write(to: to.appendingPathComponent(name))
            }
        }
        var written: [String: Set<Double>] = [:], titles = 0, count = 0, seenBy: [String: Double] = [:]
        for _ in 0..<160 {
            let i = Int.random(in: 0..<3, using: &g), m = all[i], n = names.randomElement(using: &g)!
            switch Int.random(in: 0..<12, using: &g) {
            case 0...3:
                // one slider, to a value nobody else ever uses
                count += 1
                let v = Double(count) / 100
                let was = m.settings(n).light.exposure
                try m.edit(n) { $0.light.exposure = v }
                written[n, default: []].insert(v)
                written[n]!.remove(was); seenBy[n] = v          // replaced by somebody looking at it
            case 4: try m.edit(n) { $0.light.contrast = Double.random(in: -50...50, using: &g).rounded() }
            case 5: try m.mark(n) { $0.rating = Int.random(in: 0...5, using: &g) }
            case 6: titles += 1; let t = "k\(titles)"; try m.mark(n) { $0.keywords.append(t) }
            case 7: _ = try m.snapshot(n, "S\(count)", exposure: 50 + Double(titles))
            case 8:
                try m.collections.update { l in
                    let id = try l.find("C\(i)")?.id ?? l.create("C\(i)", kind: .collection)
                    _ = try l.add([m.photo(n)], to: id)
                }
            default:
                try m.go()
                try carry(i, to: (i + Int.random(in: 1...2, using: &g)) % 3, broken: true)
            }
        }
        for _ in 0..<5 { for i in 0..<3 { try all[i].go(); for j in 0..<3 where j != i { try carry(i, to: j, broken: false) } } }
        let one = try w.a.everything(names)
        for m in [w.b, c] { #expect(try m.everything(names) == one) }
        // no edit is missing: what nobody saw and replaced is showing or is a snapshot
        for n in names {
            let looks = Set([w.a.settings(n).light.exposure] + Sidecar.snapshots(for: w.a.photo(n)).map(\.settings.light.exposure))
            for v in written[n] ?? [] { #expect(looks.contains(v), "\(n) lost \(v), has \(looks.sorted())") }
        }
        let words = Set(names.flatMap { w.a.marks($0).keywords })
        #expect(words.count == titles, "every keyword is there")
        let lists = all.map { m -> [String: Set<String>] in let l = m.collections.load(); return Dictionary(uniqueKeysWithValues: l.collections.filter { $0.kind == .collection }.map { ($0.name, Set($0.photos.map { URL(fileURLWithPath: $0).lastPathComponent })) }) }
        #expect(lists[0] == lists[1] && lists[1] == lists[2])
        #expect(all.map { $0.sync.conflicts().map(\.id) }.allSatisfy { $0 == w.a.sync.conflicts().map(\.id) })
        for m in all { let st = try m.go(); #expect(st.sent == 0 && st.received == 0 && st.state == .upToDate, "\(st)") }
    }

    /// 20,000 photos, a quarter of them edited, nothing changed: how long the everyday sync takes.
    @Test func twentyThousandPhotosWithNothingNew() throws {
        let w = SyncWorld()
        for i in 0..<20_000 {
            try FileHygiene.write(Data("photo \(i)".utf8), to: w.a.photo(String(format: "DSC%05d.jpg", i)))
            if i % 4 == 0 { try w.a.edit(String(format: "DSC%05d.jpg", i)) { $0.light.exposure = Double(i % 40) / 10; $0.light.contrast = 5 } }
        }
        w.a.env.readingTime = 600
        try w.on([w.a])
        func time(_ body: () throws -> Void) rethrows -> Double { let t = Date(); try body(); return Date().timeIntervalSince(t) }
        let first = try time { try w.a.go() }, second = try time { try w.a.go() }
        var st = FolderSyncStatus()
        let again = try time { st = try w.a.go() }
        #expect(st.state == .upToDate && st.sent == 0 && st.received == 0)
        try w.a.edit("DSC00004.jpg") { $0.light.exposure = 3 }
        let one = try time { try w.a.go() }
        print("folder-sync 20,000 photos: first \(first) s, then \(second) s, nothing new \(again) s, one edit \(one) s")
        #expect(again < 20)
    }
}
