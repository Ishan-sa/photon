import CryptoKit
import Foundation

// What folder sync keeps for each thing that can be changed on its own (a slider, a rating, one
// keyword, a collection's name). There is no server to put changes in order and clocks can't be
// trusted, so every change is numbered by the Mac that made it and says which other changes that
// Mac had seen. A change made with the other one in view replaces it; two made without knowing of
// each other are both kept until somebody chooses. Putting two copies together gives the same
// answer in any order and any number of times, so late, repeated and missing files do no harm.

/// One value somebody gave a thing: nil is "taken away" or "back to how it starts".
struct SyncEntry: Hashable, Sendable {
    var mac: String
    var n: Int64
    /// When, by that Mac's clock. Only for showing, and for which of two values shows meanwhile.
    var at: Double
    var value: SyncValue?

    /// A fixed order for "which one shows": every Mac picks the same.
    static func before(_ a: SyncEntry, _ b: SyncEntry) -> Bool {
        if a.at != b.at { return a.at < b.at }
        return a.mac != b.mac ? a.mac < b.mac : a.n < b.n
    }
}

struct SyncRegister: Hashable, Sendable {
    /// The values nobody has replaced: one, or several when Macs changed it without knowing of each other.
    var entries: [SyncEntry]
    /// Every change taken into account, by Mac: all of that Mac's up to this number.
    var seen: [String: Int64]

    init(entries: [SyncEntry] = [], seen: [String: Int64] = [:]) { self.entries = entries; self.seen = seen }

    /// A change by a Mac that had seen `seen` of this thing.
    init(_ e: SyncEntry, over seen: [String: Int64]) {
        entries = [e]
        self.seen = seen
        self.seen[e.mac] = max(e.n, seen[e.mac] ?? 0)
    }

    private func covers(_ e: SyncEntry) -> Bool { (seen[e.mac] ?? 0) >= e.n }

    func joined(_ o: SyncRegister) -> SyncRegister {
        if self == o { return self }
        func same(_ a: SyncEntry, _ b: SyncEntry) -> Bool { a.mac == b.mac && a.n == b.n }
        var out: [SyncEntry] = []
        for e in entries where !o.covers(e) || o.entries.contains(where: { same($0, e) }) { out.append(e) }
        for e in o.entries where !covers(e) { out.append(e) }
        // the same number with two values can only come from a damaged or restored Mac: a fixed pick
        for (i, e) in out.enumerated() {
            for x in o.entries where same(x, e) && x != e { out[i] = Self.pick(e, x) }
        }
        out.sort { $0.mac != $1.mac ? $0.mac < $1.mac : $0.n < $1.n }
        return SyncRegister(entries: out, seen: seen.merging(o.seen) { max($0, $1) })
    }

    private static func pick(_ a: SyncEntry, _ b: SyncEntry) -> SyncEntry {
        if a.at != b.at { return a.at > b.at ? a : b }
        let x = a.value?.data ?? Data(), y = b.value?.data ?? Data()
        return x.lexicographicallyPrecedes(y) ? b : a
    }

    /// The values that aren't the same as one another.
    var distinct: [SyncEntry] {
        var out: [SyncEntry] = []
        for e in entries.sorted(by: { SyncEntry.before($1, $0) }) where !out.contains(where: { $0.value == e.value }) { out.append(e) }
        return out
    }
    var isConflict: Bool { entries.count > 1 && distinct.count > 1 }

    /// The latest by the fixed order; with `keep`, a value goes before "taken away".
    func latest(keep: Bool = false) -> SyncEntry? {
        let list = keep && entries.contains(where: { $0.value != nil }) ? entries.filter { $0.value != nil } : entries
        return list.max(by: SyncEntry.before)
    }

    // MARK: JSON

    static let maxNumber: Int64 = 1 << 50

    var json: SyncValue {
        .object([
            "e": .array(entries.map { .array([.string($0.mac), .int($0.n), .number($0.at)] + ($0.value.map { [$0] } ?? [])) }),
            "s": .object(seen.mapValues { .int($0) }),
        ])
    }

    /// nil when it isn't one (then it's left out, and the file is reported).
    init?(_ v: SyncValue) {
        guard let list = v["e"]?.array, let s = v["s"]?.object, (1...256).contains(list.count), s.count <= 256 else { return nil }
        seen = [:]
        for (m, n) in s {
            guard Self.isMac(m), let n = n.int, n > 0, n < Self.maxNumber else { return nil }
            seen[m] = n
        }
        entries = []
        for e in list {
            guard let a = e.array, a.count == 3 || a.count == 4, let m = a[0].string, Self.isMac(m), let n = a[1].int, n > 0, n <= (seen[m] ?? 0),
                  let at = a[2].number else { return nil }
            entries.append(SyncEntry(mac: m, n: n, at: at, value: a.count == 4 ? a[3] : nil))
        }
    }

    /// A Mac's id in the folder: 16 hex digits, so it's always a plain folder name.
    static func isMac(_ s: String) -> Bool { s.utf8.count == 16 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) } }
}

/// Everything known about one photo (or about the library), as it's kept here and in the folder.
struct SyncRecord: Hashable, Sendable {
    /// What the photo is, for people and for finding it: name, size, camera, time, quick look.
    var info: [String: SyncValue] = [:]
    /// Remove pictures its edits use: size and SHA-256.
    var fills: [String: SyncValue] = [:]
    var values: [String: SyncRegister] = [:]

    func joined(_ o: SyncRecord) -> SyncRecord {
        if self == o { return self }
        // a photo renamed on one Mac has two names: a fixed pick
        func one(_ a: SyncValue, _ b: SyncValue) -> SyncValue { a == b ? a : (a.data.lexicographicallyPrecedes(b.data) ? a : b) }
        return SyncRecord(info: info.merging(o.info, uniquingKeysWith: one), fills: fills.merging(o.fills, uniquingKeysWith: one),
                          values: values.merging(o.values) { $0.joined($1) })
    }

    var json: SyncValue {
        .object(["info": .object(info), "fills": .object(fills), "values": .object(values.mapValues(\.json))])
    }

    /// The record, and whether everything in it could be read.
    static func read(_ v: SyncValue) -> (record: SyncRecord, whole: Bool)? {
        guard let regs = v["values"]?.object, regs.count <= 2_000_000 else { return nil }
        var r = SyncRecord(info: v["info"]?.object ?? [:], fills: v["fills"]?.object ?? [:]), whole = true
        r.values.reserveCapacity(regs.count)
        for (k, x) in regs { if k.utf8.count <= 1024, let reg = SyncRegister(x) { r.values[k] = reg } else { whole = false } }
        return (r, whole)
    }

    /// The highest number `mac` has used anywhere in here.
    func highest(_ mac: String) -> Int64 { values.values.reduce(0) { max($0, $1.seen[mac] ?? 0) } }
}

/// What a Mac's own files held when they and the shared values last agreed: how a change made here is told from one that came in.
struct SyncShadow: Hashable, Sendable {
    struct Mark: Hashable, Sendable { var hash: String; var seen: [String: Int64] }
    var path = ""
    /// Virtual copies: their shared id to their number here.
    var copies: [String: Int] = [:]
    /// The library's: collections' ids here to their shared ones, and photos' paths here to the photo.
    var ids: [String: String] = [:]
    var members: [String: String] = [:]
    var marks: [String: Mark] = [:]

    var json: SyncValue {
        .object(["path": .string(path), "copies": .object(copies.mapValues { .int(Int64($0)) }),
                 "ids": .object(ids.mapValues { .string($0) }), "members": .object(members.mapValues { .string($0) }),
                 "marks": .object(marks.mapValues { .array([.string($0.hash), .object($0.seen.mapValues { .int($0) })]) })])
    }
    init(path: String = "") { self.path = path }
    init?(_ v: SyncValue) {
        guard let p = v["path"]?.string else { return nil }
        path = p
        for (k, n) in v["copies"]?.object ?? [:] { if let n = n.int { copies[k] = Int(n) } }
        ids = (v["ids"]?.object ?? [:]).compactMapValues(\.string)
        members = (v["members"]?.object ?? [:]).compactMapValues(\.string)
        for (k, m) in v["marks"]?.object ?? [:] {
            guard let a = m.array, a.count == 2, let h = a[0].string else { continue }
            marks[k] = Mark(hash: h, seen: (a[1].object ?? [:]).compactMapValues(\.int))
        }
    }
}

enum SyncID {
    /// The same id from the same words on every Mac.
    static func uuid(_ words: String...) -> UUID {
        var b = Array(SHA256.hash(data: Data(words.joined(separator: "\u{1}").utf8)).prefix(16))
        b[6] = b[6] & 0x0F | 0x50; b[8] = b[8] & 0x3F | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
    static func isPhoto(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) } }
}
