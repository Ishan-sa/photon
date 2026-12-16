import Foundation

public enum SidecarError: Error, LocalizedError {
    case cannotWrite(URL)
    case unreadable(URL, backup: URL)
    public var errorDescription: String? {
        switch self {
        case .cannotWrite(let u): "Can't save edits in “\(u.deletingLastPathComponent().lastPathComponent)” (the folder is read-only or the drive was unplugged)."
        case .unreadable(let u, let b): "The saved edits for \(u.lastPathComponent) couldn't be read. The file was kept as “\(b.lastPathComponent)” and the photo starts unedited."
        }
    }
}

/// Edits live next to each photo as `<filename>.photon.json` (like Lightroom's .xmp).
/// Sidecars from before the rename (`.infocus.json`) are still read, and replaced on the next save.
public enum Sidecar {
    public static let suffix = ".photon.json"
    public static let legacySuffix = ".infocus.json"

    public static func url(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + suffix)
    }

    static func legacyURL(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + legacySuffix)
    }

    /// nil when the photo has no sidecar. Throws (after moving the file aside to `.bak`, so it
    /// is never overwritten) when a sidecar exists but can't be read.
    public static func load(for photo: URL) throws -> EditSettings? {
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        guard let data = try? Data(contentsOf: u) else { return nil }
        do {
            return try JSONDecoder().decode(EditSettings.self, from: data)
        } catch {
            var bak = u.appendingPathExtension("bak")
            var n = 2
            while FileManager.default.fileExists(atPath: bak.path) { bak = u.appendingPathExtension("bak\(n)"); n += 1 }
            try? FileManager.default.moveItem(at: u, to: bak)
            FileHygiene.dropAppleDouble(for: u)
            throw SidecarError.unreadable(photo, backup: bak)
        }
    }

    /// Writes the sidecar, or removes it when the settings are back to default.
    public static func save(_ s: EditSettings, for photo: URL) throws {
        let u = url(for: photo)
        let fm = FileManager.default
        let legacy = legacyURL(for: photo)
        if fm.fileExists(atPath: legacy.path) {
            try? fm.removeItem(at: legacy)
            FileHygiene.dropAppleDouble(for: legacy)
        }
        if s.isDefault {
            if fm.fileExists(atPath: u.path) {
                try? fm.removeItem(at: u)
                FileHygiene.dropAppleDouble(for: u)
            }
            return
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try FileHygiene.write(try enc.encode(s), to: u) } catch { throw SidecarError.cannotWrite(u) }
    }
}
