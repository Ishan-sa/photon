import Foundation

/// On exFAT/FAT drives (like external SSDs) macOS stores extended attributes in hidden
/// "._name" AppleDouble files. The system tags new files with com.apple.provenance,
/// so every write would leave one behind. We delete them right after writing.
public enum FileHygiene {
    public static func dropAppleDouble(for url: URL) {
        let dot = url.deletingLastPathComponent().appendingPathComponent("._" + url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dot.path) { try? FileManager.default.removeItem(at: dot) }
    }

    /// Writes data with plain POSIX calls (no xattrs from us), atomically via rename. The temporary
    /// name is its own, so two programs writing the same file never share one.
    public static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: nil) else {
            let full = errno == ENOSPC
            try? fm.removeItem(at: tmp)          // what fitted on a full disk
            throw CocoaError(full ? .fileWriteOutOfSpace : .fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        dropAppleDouble(for: tmp)
        if rename(tmp.path, url.path) != 0 {
            try? fm.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        dropAppleDouble(for: url)
    }

    public static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        dropAppleDouble(for: url)
    }
}
