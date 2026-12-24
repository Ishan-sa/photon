import CryptoKit
import Darwin
import Foundation

/// The folder two Macs share, read as something anyone could have written to: names are checked, links aren't
/// followed, sizes are bounded, and a file counts only when it's complete.
///
///     <picked folder>/Photon Sync/macs/<mac id>/mac.json          its name and when it last wrote
///                                             /photos-00…ff.json  everything it knows, by the photo's id
///                                             /library.json       collections, sets and the keyword list
///                                             /fills/<UUID>.png   Remove pictures the edits use
///
/// A Mac writes only in its own folder, so two of them never write the same file.
struct SyncFolder: Sendable {
    static let name = "Photon Sync"
    static let format = 1
    static let maxFile = 64 << 20, maxFill = 512 << 20, maxMacs = 64, maxFiles = 2_000

    enum Problem: Error, Equatable {
        case missing, truncated, newer, notOurs, tooLarge, unreadable, placeholder
    }

    let root: URL
    var isPlaceholder: @Sendable (URL) -> Bool = SyncFolder.isDataless

    var top: URL { root.appendingPathComponent(Self.name, isDirectory: true) }
    var macs: URL { top.appendingPathComponent("macs", isDirectory: true) }
    func mac(_ id: String) -> URL { macs.appendingPathComponent(id, isDirectory: true) }

    /// A file the cloud service hasn't brought down yet: reading it would wait for the network.
    static let isDataless: @Sendable (URL) -> Bool = { u in
        var s = stat()
        return lstat(u.path, &s) == 0 && s.st_flags & UInt32(SF_DATALESS) != 0
    }

    private static func kind(_ u: URL) -> mode_t? {
        var s = stat()
        return lstat(u.path, &s) == 0 ? s.st_mode & S_IFMT : nil
    }
    static func isFolder(_ u: URL) -> Bool { kind(u) == S_IFDIR }

    var isThere: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &d) && d.boolValue && access(root.path, R_OK | X_OK) == 0
    }

    /// The Macs with a folder here (real folders with a Mac's id for a name).
    func macIDs() -> [String] {
        guard Self.isFolder(top), Self.isFolder(macs) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: macs.path)) ?? []
        return Array(names.filter { SyncRegister.isMac($0) && Self.isFolder(mac($0)) }.sorted().prefix(Self.maxMacs))
    }

    struct Listing { var files: [(url: URL, stamp: String)] = []; var arriving = 0 }

    /// A Mac's `.json` files, with a "conflicted copy" a cloud service made of one: joining it does no harm.
    func files(of id: String) -> Listing {
        var out = Listing()
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: mac(id).path)) ?? []).sorted().prefix(Self.maxFiles) {
            let u = mac(id).appendingPathComponent(n, isDirectory: false)
            if n.hasPrefix("."), n.hasSuffix(".json.icloud") { out.arriving += 1; continue }        // iCloud's stand-in for one not here yet
            guard !n.hasPrefix("."), n.lowercased().hasSuffix(".json"), Self.kind(u) == S_IFREG else { continue }
            if isPlaceholder(u) { out.arriving += 1; continue }
            if let s = SafeFiles.stamp(u) { out.files.append((u, s)) }
        }
        return out
    }

    // MARK: Whole files

    /// The bytes of a plain file, never through a link and never more than `limit`.
    static func bytes(_ u: URL, limit: Int) throws -> Data {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ENOENT ? Problem.missing : .unreadable }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw Problem.unreadable }
        guard s.st_size <= limit else { throw Problem.tooLarge }
        var out = Data(count: Int(s.st_size)), at = 0
        while at < out.count {
            let n = out.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + at, $0.count - at) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw Problem.truncated }
            at += n
        }
        return out
    }

    static func sha(_ d: Data) -> String { SyncValue.hex(SHA256.hash(data: d)) }

    /// A first line saying what follows (format, length, SHA-256), so half a file is never taken for a whole one.
    static func sealed(_ v: SyncValue) -> Data {
        let body = v.data
        return Data("PhotonSync \(format) \(body.count) \(sha(body))\n".utf8) + body
    }

    static func opened(_ d: Data, limit: Int = maxFile) throws -> SyncValue {
        guard !d.isEmpty else { throw Problem.truncated }
        guard let nl = d.prefix(200).firstIndex(of: 0x0A) else { throw d.count < 200 ? Problem.truncated : .notOurs }
        let head = String(decoding: d[d.startIndex..<nl], as: UTF8.self).split(separator: " ")
        guard head.count >= 2, head[0] == "PhotonSync", let f = Int(head[1]) else { throw Problem.notOurs }
        guard f <= format else { throw Problem.newer }
        guard head.count == 4, let count = Int(head[2]) else { throw Problem.notOurs }
        let body = Data(d[d.index(after: nl)...])
        guard body.count == count, sha(body) == head[3] else { throw Problem.truncated }
        do { return try SyncValue(data: body, limit: limit) } catch { throw Problem.notOurs }
    }

    static func read(_ u: URL) throws -> SyncValue { try opened(bytes(u, limit: maxFile)) }

    // MARK: Writing (this Mac's own folder only)

    /// Makes this Mac's folder; refused when anything on the way is a link or a file.
    func prepare(_ id: String) throws {
        for f in [top, macs, mac(id), mac(id).appendingPathComponent("fills", isDirectory: true)] {
            if Self.kind(f) == nil { guard mkdir(f.path, 0o755) == 0 || errno == EEXIST else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: f.path]) } }
            guard Self.isFolder(f) else { throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: f.path]) }
            FileHygiene.dropAppleDouble(for: f)
        }
    }

    func write(_ d: Data, name: String, mac id: String) throws {
        try prepare(id)
        try FileHygiene.write(d, to: mac(id).appendingPathComponent(name, isDirectory: false))
    }

    // MARK: Remove pictures

    /// `UUID.png` or `UUID.exr`, exactly.
    static func isFill(_ name: String) -> Bool {
        let p = name.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 2 && (p[1] == "png" || p[1] == "exr") && UUID(uuidString: String(p[0]))?.uuidString == p[0].uppercased() && p[0].count == 36
    }

    /// The picture from whichever Mac has it whole.
    func fill(_ name: String, size: Int, sha want: String) -> Data? {
        guard Self.isFill(name), size > 0, size <= Self.maxFill else { return nil }
        for m in macIDs() {
            let dir = mac(m).appendingPathComponent("fills", isDirectory: true)
            let u = dir.appendingPathComponent(name, isDirectory: false)
            guard Self.isFolder(dir), !isPlaceholder(u), let d = try? Self.bytes(u, limit: size), d.count == size, Self.sha(d) == want else { continue }
            return d
        }
        return nil
    }
}

/// Only one program syncs a library at a time; the others are told so instead of waiting.
enum SyncLock {
    static func hold<T>(_ folder: URL, _ body: () throws -> T) throws -> T? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: folder.path]) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        return try body()
    }
}
