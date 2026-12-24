import Foundation

/// Remembers what each photo's sidecar held when the app last read or wrote it, so edits saved by
/// another program (photon-cli, an agent through photon-mcp, a sync service) can be noticed and shown.
public struct SidecarTracker {
    /// A sidecar file's identity on disk: cheap to read, and different after any rewrite.
    struct Stamp: Equatable {
        var inode: UInt64, size: Int64, seconds: Int, nanos: Int
    }
    private var known: [URL: (settings: EditSettings, stamp: Stamp?)] = [:]

    public init() {}

    /// The file that holds this photo's edits right now (the legacy name until the next save).
    static func file(for photo: URL) -> URL {
        let u = Sidecar.url(for: photo)
        if FileManager.default.fileExists(atPath: u.path) { return u }
        let legacy = Sidecar.legacyURL(for: photo)
        return FileManager.default.fileExists(atPath: legacy.path) ? legacy : u
    }

    static func stamp(_ url: URL) -> Stamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return Stamp(inode: UInt64(st.st_ino), size: Int64(st.st_size), seconds: st.st_mtimespec.tv_sec, nanos: st.st_mtimespec.tv_nsec)
    }

    /// Call after loading or saving `settings` for `photo`.
    public mutating func record(_ settings: EditSettings, for photo: URL) {
        known[photo] = (settings, Self.stamp(Self.file(for: photo)))
    }

    public mutating func forget(_ photo: URL) { known[photo] = nil }
    public mutating func forgetAll() { known = [:] }
    public var tracked: [URL] { Array(known.keys) }

    /// Photos (among those recorded) whose sidecar now holds different settings, with those settings.
    /// Nothing changes until the caller records what it took in. A sidecar that can't be read
    /// (half-written, or damaged) is skipped and left alone; a deleted one means "no edits".
    public mutating func changes() -> [(photo: URL, settings: EditSettings)] {
        var out: [(URL, EditSettings)] = []
        for photo in known.keys { if let disk = change(of: photo) { out.append((photo, disk)) } }
        return out.sorted { $0.0.path < $1.0.path }
    }

    /// The same for one photo: its sidecar's settings when they're no longer those recorded.
    public mutating func change(of photo: URL) -> EditSettings? {
        guard let k = known[photo] else { return nil }
        let file = Self.file(for: photo)
        let now = Self.stamp(file)
        if now == k.stamp { return nil }
        let disk: EditSettings
        if now == nil {
            disk = EditSettings()
        } else {
            guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(EditSettings.self, from: data) else { return nil }
            disk = s
        }
        guard disk == k.settings else { return disk }
        known[photo] = (k.settings, now)     // rewritten with the same edits
        return nil
    }
}
