import Compression
import Foundation
import SQLite3

public enum LightroomCatalogError: Error, LocalizedError, Equatable {
    case notFound(URL), notACatalog(URL), cannotCopy(URL, String), damaged(URL, String), cancelled

    public var errorDescription: String? {
        switch self {
        case .notFound(let u): "There's no catalog at “\(u.path)”."
        case .notACatalog(let u): "“\(u.lastPathComponent)” isn't a Lightroom Classic catalog (a .lrcat file)."
        case .cannotCopy(let u, let why): "A working copy of “\(u.lastPathComponent)” couldn't be made: \(why)"
        case .damaged(let u, let why): "“\(u.lastPathComponent)” couldn't be read (\(why)). If Lightroom is open, quit it and try again; if not, let Lightroom check the catalog (it offers to when it opens)."
        case .cancelled: "Cancelled."
        }
    }
}

/// A private copy of a catalog's database, read with the system's SQLite. The catalog itself is only ever
/// copied: it, its `-wal` (changes Lightroom hasn't put into the catalog yet) and nothing else.
final class LightroomCatalogDatabase {
    let source: URL
    private let folder: URL
    private var db: OpaquePointer?
    private var columns: [String: Set<String>] = [:]

    init(copying url: URL) throws {
        source = url
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw LightroomCatalogError.notFound(url) }
        guard !isFolder.boolValue, Self.isDatabase(url) else { throw LightroomCatalogError.notACatalog(url) }
        folder = fm.temporaryDirectory.appending(path: "photon-lrcat-\(UUID().uuidString)", directoryHint: .isDirectory)
        let copy = folder.appendingPathComponent("catalog.lrcat")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.copyItem(at: url, to: copy)              // a clone where the disk can make one
            let wal = URL(fileURLWithPath: url.path + "-wal")
            if fm.fileExists(atPath: wal.path) { try fm.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal")) }
            // a locked catalog's copy is locked too, and SQLite makes files beside it
            for f in [copy.path, copy.path + "-wal"] where fm.fileExists(atPath: f) { try? fm.setAttributes([.immutable: false, .posixPermissions: 0o600], ofItemAtPath: f) }
        } catch {
            try? fm.removeItem(at: folder)
            throw LightroomCatalogError.cannotCopy(url, error.localizedDescription)
        }
        // SQLite can't open a write-ahead catalog read-only without making its index file, so the copy is opened for
        // writing and told never to
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let why = String(cString: sqlite3_errmsg(db))
            close()
            throw LightroomCatalogError.damaged(url, why)
        }
        do {
            for r in try rows("SELECT name FROM sqlite_master WHERE type = 'table'") {
                guard let n = r.text(0) else { continue }
                columns[n] = Set(try rows("PRAGMA table_info(\"\(n.replacingOccurrences(of: "\"", with: "\"\""))\")").compactMap { $0.text(1) })
            }
            _ = try rows("PRAGMA query_only = 1")
        } catch { close(); throw error }
        guard has("Adobe_images"), has("AgLibraryFile"), has("AgLibraryFolder"), has("AgLibraryRootFolder") else { close(); throw LightroomCatalogError.notACatalog(url) }
    }

    deinit { close() }

    private func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// Whether the file starts as a SQLite database does.
    static func isDatabase(_ url: URL) -> Bool {
        guard let f = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? f.close() }
        return (try? f.read(upToCount: 16)) == Data("SQLite format 3\0".utf8)
    }

    func has(_ table: String) -> Bool { columns[table] != nil }
    func has(_ table: String, _ column: String) -> Bool { columns[table]?.contains(column) == true }

    /// A row's values, by position.
    struct Row {
        enum Value { case int(Int64), real(Double), text(String), blob(Data), null }
        var values: [Value]
        subscript(_ i: Int) -> Value { i < values.count ? values[i] : .null }
        func text(_ i: Int) -> String? {
            switch self[i] {
            case .text(let s): s
            case .int(let n): String(n)
            case .real(let d): d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
            case .blob(let d): String(data: d, encoding: .utf8)
            case .null: nil
            }
        }
        func number(_ i: Int) -> Double? {
            let v: Double? = switch self[i] {
            case .int(let n): Double(n)
            case .real(let d): d
            case .text(let s): Double(s)
            default: nil
            }
            return v.flatMap { $0.isFinite ? $0 : nil }
        }
        func int(_ i: Int) -> Int64? { number(i).flatMap { abs($0) < 9e15 ? Int64($0) : nil } }
        func bool(_ i: Int) -> Bool { (number(i) ?? 0) != 0 }
        /// Text as it is, or as Lightroom compresses it.
        func unpacked(_ i: Int) -> String? {
            switch self[i] {
            case .text(let s): s
            case .blob(let d): LightroomCatalogDatabase.unpack(d)
            default: nil
            }
        }
    }

    /// Reads `wanted` columns of a table: a column this catalog doesn't have reads as null, a table it doesn't have as empty.
    func read(_ table: String, _ wanted: [String], _ rest: String = "", _ bind: [Int64] = [], each: (Row) throws -> Void) throws {
        guard has(table) else { return }
        try query("SELECT \(wanted.map { has(table, $0) ? $0 : "NULL" }.joined(separator: ", ")) FROM \(table) \(rest)", bind, each: each)
    }

    func count(_ table: String, _ rest: String = "") -> Int { has(table) ? Int((try? rows("SELECT count(*) FROM \(table) \(rest)"))?.first?.int(0) ?? 0) : 0 }

    func rows(_ sql: String, _ bind: [Int64] = []) throws -> [Row] {
        var out: [Row] = []
        try query(sql, bind) { out.append($0) }
        return out
    }

    private func query(_ sql: String, _ bind: [Int64], each: (Row) throws -> Void) throws {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw damaged() }
        defer { sqlite3_finalize(st) }
        for (i, b) in bind.enumerated() { sqlite3_bind_int64(st, Int32(i + 1), b) }
        let n = sqlite3_column_count(st)
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW:
                try each(Row(values: (0..<n).map { i in
                    switch sqlite3_column_type(st, i) {
                    case SQLITE_INTEGER: return .int(sqlite3_column_int64(st, i))
                    case SQLITE_FLOAT: return .real(sqlite3_column_double(st, i))
                    case SQLITE_TEXT: return .text(sqlite3_column_text(st, i).map { String(cString: $0) } ?? "")
                    case SQLITE_BLOB:
                        let c = Int(sqlite3_column_bytes(st, i))
                        return .blob(sqlite3_column_blob(st, i).map { Data(bytes: $0, count: c) } ?? Data())
                    default: return .null
                    }
                }))
            case SQLITE_DONE: return
            default: throw damaged()
            }
        }
    }

    private func damaged() -> LightroomCatalogError { .damaged(source, String(cString: sqlite3_errmsg(db))) }

    /// Lightroom's compressed text: its length in four bytes (big-endian), then a zlib stream. Plain text comes back as it is.
    static func unpack(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(6))
        // zlib's first two bytes: deflate, and a multiple of 31
        guard d.count > 10, b[4] & 15 == 8, (Int(b[4]) << 8 | Int(b[5])) % 31 == 0 else { return String(data: d, encoding: .utf8) }
        let size = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        // (deflate can't do better than about 1000 to 1: a length past that is a damaged one)
        guard size > 0, size <= min(d.count * 1100, 256 << 20) else { return size == 0 ? "" : nil }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size, i.bindMemory(to: UInt8.self).baseAddress! + 6, d.count - 6, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? String(data: out, encoding: .utf8) : nil
    }
}
