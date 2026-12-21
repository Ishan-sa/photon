import CryptoKit
import Darwin
import Foundation

// Rules for writing files the user would miss: originals are never written over, a file is only
// replaced once the new one is complete, a library file that can't be read is kept before it's
// replaced, and two programs (the app, photon-cli, photon-mcp) changing one file take turns.

public enum SafeFiles {
    public enum Refusal: Error, LocalizedError, Equatable {
        case original(URL)
        case unreadable(URL)
        public var errorDescription: String? {
            switch self {
            case .original(let u): "“\(u.lastPathComponent)” is an original photo, or one with edits of its own, so it wasn't replaced. Choose another name or folder."
            case .unreadable(let u): "“\(u.lastPathComponent)” couldn't be read, so it wasn't replaced (check its permissions, or that its drive is connected)."
            }
        }
    }

    /// Whether two paths name the same file or folder on disk, whatever their spelling (upper and
    /// lower case, symlinks, /private/tmp and /tmp).
    public static func same(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.path == b.standardizedFileURL.path { return true }
        var x = stat(), y = stat()
        guard stat(a.path, &x) == 0, stat(b.path, &y) == 0 else { return false }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    /// Different after any rewrite of the file, cheap to read; nil when it isn't there.
    public static func stamp(_ url: URL) -> String? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return "\(s.st_ino)-\(s.st_size)-\(s.st_mtimespec.tv_sec)-\(s.st_mtimespec.tv_nsec)"
    }

    /// Whether the file there is a photo someone keeps, not something Photon made: a camera RAW,
    /// or a photo with edits of its own beside it.
    public static func isOriginal(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        if PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()) {
            return !(LinearDNG.probe(url)?.info != nil || Enhance.isEnhanced(url))      // Photon's own merges and enhanced photos can be made again
        }
        return fm.fileExists(atPath: Sidecar.url(for: url).path) || fm.fileExists(atPath: Sidecar.legacyURL(for: url).path)
    }

    /// Call before writing an export, render or merge to `out`: throws when that would replace one
    /// of the photos it's made from, or another original.
    public static func checkOutput(_ out: URL, madeFrom sources: [URL] = []) throws {
        if sources.contains(where: { FileManager.default.fileExists(atPath: out.path) && same($0, out) }) || isOriginal(out) { throw Refusal.original(out) }
    }

    /// Makes a file or folder at `url`: `make` writes it under a temporary name beside it, and only
    /// a complete one takes the place of what was there. A failure leaves the old one as it was.
    public static func replacing(_ url: URL, _ make: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString)\(ext)")
        do {
            try make(tmp)
            if !fm.fileExists(atPath: url.path) {
                try fm.moveItem(at: tmp, to: url)
            } else if renamex_np(tmp.path, url.path, UInt32(RENAME_SWAP)) == 0 {
                try? fm.removeItem(at: tmp)                      // now the old one
            } else {
                // a disk that can't swap names (exFAT): the old one steps aside until the new one is in
                let old = dir.appendingPathComponent(".\(UUID().uuidString)\(ext)")
                try fm.moveItem(at: url, to: old)
                do { try fm.moveItem(at: tmp, to: url) } catch { try? fm.moveItem(at: old, to: url); throw error }
                try? fm.removeItem(at: old)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// A name inside a folder, from a file name kept in a document or sidecar: never a path out of it.
    static func plainName(_ name: String) -> String {
        guard name.contains("/") || name == ".." || name == "." || name.isEmpty else { return name }
        let last = name.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty || last == ".." || last == "." ? "_" : last
    }

    /// `name` if no name in `taken` is the same on a Mac disk (which ignores case), else `name-2`,
    /// `name-3`…; the result is added to `taken`.
    public static func uniqueName(_ name: String, ext: String, taken: inout Set<String>) -> String {
        var out = name, n = 2
        while taken.contains((out + "." + ext).lowercased()) { out = "\(name)-\(n)"; n += 1 }
        taken.insert((out + "." + ext).lowercased())
        return out
    }
}

extension Double {
    /// Read from a file: within ±`limit`. A damaged document can say a layer is 1e308 px away, and
    /// sums, pixel counts and conversions to whole numbers stop working long before that.
    func within(_ limit: Double) -> Double { isFinite ? Swift.min(Swift.max(self, -limit), limit) : 0 }
}

extension Int {
    /// A pixel size read from a file: 1…300,000 (Photoshop's largest document).
    var asPixelSize: Int { Swift.min(Swift.max(self, 1), 300_000) }
}

extension PhotonDocument {
    /// The photos on disk the document was made from or links to: no export goes over them.
    public var sourceFiles: [URL] {
        ([source] + allLayers.map { l -> String? in if case .image(let i) = l.content { return i.linkedPath }; return nil })
            .compactMap { $0 }.map { URL(fileURLWithPath: $0) }
    }
}

// MARK: - Library files

/// Photon's own JSON files (collections, User Order, patterns, styles, sidecars…): what's in one
/// that can't be read, or only partly, is copied aside before a new one is written.
public enum LibraryFile {
    /// Told when an unreadable file was kept (the app shows it; photon-cli prints it).
    nonisolated(unsafe) public static var onKept: (@Sendable (_ file: URL, _ copy: URL) -> Void)?

    /// Decodes `data`, and whether anything in it was left out (`LossyArray` skips what it can't read).
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> (value: T, whole: Bool) {
        let count = DecodeLosses()
        let d = JSONDecoder()
        d.userInfo[DecodeLosses.key] = count
        let v = try d.decode(T.self, from: data)
        return (v, count.n == 0)
    }

    /// Copies `file` beside itself unless `readable` says all of it can be read. Throws when it's
    /// there and can't be opened, or the copy can't be made: then it mustn't be replaced.
    static func keep(_ file: URL, unless readable: (Data) -> Bool) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else { throw SafeFiles.Refusal.unreadable(file) }
        if data.isEmpty || readable(data) { return }
        let copy = backupURL(file)
        try FileHygiene.write(data, to: copy)
        onKept?(file, copy)
    }

    /// `<file>.bak`, or `.bak2`, `.bak3`… when that's taken.
    static func backupURL(_ file: URL) -> URL {
        var bak = file.appendingPathExtension("bak"), n = 2
        while FileManager.default.fileExists(atPath: bak.path) { bak = file.appendingPathExtension("bak\(n)"); n += 1 }
        return bak
    }

    /// Writes a library file whole or not at all, keeping one that `T` can't read all of.
    static func write<T: Decodable>(_ data: Data, to file: URL, replacing type: T.Type, current: (T) -> Bool = { _ in true }) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try keep(file) { d in (try? decode(T.self, d)).map { $0.whole && current($0.value) } ?? false }
        try data.write(to: file, options: .atomic)
    }
}

/// Counts what `LossyArray` skipped while decoding.
final class DecodeLosses: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "photon.decodeLosses")!
    var n = 0
}

// MARK: - Taking turns

/// A lock on a file between programs (and between threads of one): read, change and write inside
/// `hold` and nobody else's change is lost. The locks are empty files in the user's temporary
/// folder, so nothing is left beside photos. A lock that isn't free within `wait` seconds is
/// passed over: a stuck program never stops a save.
public enum FileLock {
    /// What this task already holds (holding a lock twice would wait for itself).
    @TaskLocal private static var held: Set<String> = []

    static let folder: URL = {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        let tmp = n > 0 ? URL(fileURLWithPath: String(cString: buf), isDirectory: true) : FileManager.default.temporaryDirectory
        let f = tmp.appendingPathComponent("photon-locks", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()

    /// One of 256 locks per `kind`, picked by the file's path.
    private static func name(_ url: URL, _ kind: String) -> String {
        let dir = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let hash = Array(SHA256.hash(data: Data((dir + "/" + url.lastPathComponent).lowercased().utf8)))
        return kind + "-" + String(format: "%02x", hash[0])
    }

    private static func open(_ name: String) -> Int32 { Darwin.open(folder.appendingPathComponent(name).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600) }

    public static func hold<T>(_ url: URL, kind: String = "write", wait: Double = 3, _ body: () throws -> T) rethrows -> T {
        let n = name(url, kind)
        if held.contains(n) { return try body() }
        let fd = open(n)
        defer { if fd >= 0 { close(fd) } }                       // closing lets go of it
        let end = Date().addingTimeInterval(wait)
        while fd >= 0, flock(fd, LOCK_EX | LOCK_NB) != 0, Date() < end { usleep(1500) }
        return try $held.withValue(held.union([n])) { try body() }
    }

    /// The same for work that awaits.
    public static func hold<T: Sendable>(_ url: URL, kind: String, wait: Double, _ body: () async throws -> T) async throws -> T {
        let n = name(url, kind)
        if held.contains(n) { return try await body() }
        let fd = open(n)
        defer { if fd >= 0 { close(fd) } }
        let end = Date().addingTimeInterval(wait)
        while fd >= 0, flock(fd, LOCK_EX | LOCK_NB) != 0, Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        return try await $held.withValue(held.union([n])) { try await body() }
    }
}
