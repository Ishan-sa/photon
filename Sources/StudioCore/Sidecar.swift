import Foundation

public enum SidecarError: Error, LocalizedError {
    case cannotWrite(URL)
    public var errorDescription: String? {
        switch self {
        case .cannotWrite(let u): "Can't save edits in “\(u.deletingLastPathComponent().lastPathComponent)” (the folder is read-only or the drive was unplugged)."
        }
    }
}

/// Edits live next to each photo as `<filename>.infocus.json` (like Lightroom's .xmp).
public enum Sidecar {
    public static let suffix = ".infocus.json"

    public static func url(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + suffix)
    }

    public static func load(for photo: URL) -> EditSettings? {
        guard let data = try? Data(contentsOf: url(for: photo)) else { return nil }
        return try? JSONDecoder().decode(EditSettings.self, from: data)
    }

    /// Writes the sidecar, or removes it when the settings are back to default.
    public static func save(_ s: EditSettings, for photo: URL) throws {
        let u = url(for: photo)
        let fm = FileManager.default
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
