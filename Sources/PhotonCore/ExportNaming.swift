import Foundation

public enum ExportPreset: String, CaseIterable, Sendable, Identifiable {
    case mls, fullRes
    public var id: String { rawValue }
    public var label: String { self == .mls ? "MLS (logo, ≤ 2 MB)" : "Full-res JPEG" }
    public var folderSuffix: String { self == .mls ? " - MLS" : " - Export" }
}

public enum ExportNaming {
    private static let straightened = try! NSRegularExpression(pattern: " - straightened( \\d+)?$", options: [.caseInsensitive])

    /// `X - straightened 2.jpg` → `X.jpg`; RAW → `.jpg`.
    public static func outputName(for item: PhotoItem) -> String {
        let base = item.master.deletingPathExtension().lastPathComponent
        let r = NSRange(base.startIndex..., in: base)
        return straightened.stringByReplacingMatches(in: base, range: r, withTemplate: "") + ".jpg"
    }

    static func isStraightened(_ item: PhotoItem) -> Bool {
        let base = item.master.deletingPathExtension().lastPathComponent
        return straightened.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)) != nil
    }

    /// Resolves output-name clashes. A "straightened" version beats the plain one.
    public static func plan(_ items: [PhotoItem]) -> (keep: [PhotoItem], skipped: [(PhotoItem, String)]) {
        var chosen: [String: PhotoItem] = [:]
        var skipped: [(PhotoItem, String)] = []
        var order: [String] = []
        for item in items {
            let key = outputName(for: item).lowercased()
            if let existing = chosen[key] {
                let winner = isStraightened(item) && !isStraightened(existing) ? item : existing
                let loser = winner == item ? existing : item
                chosen[key] = winner
                skipped.append((loser, "same output name as \(winner.master.lastPathComponent)"))
            } else {
                chosen[key] = item
                order.append(key)
            }
        }
        return (order.map { chosen[$0]! }, skipped)
    }

    public static func exportFolder(for folder: URL, preset: ExportPreset) -> URL {
        let f = folder.standardizedFileURL
        return f.deletingLastPathComponent().appendingPathComponent(f.lastPathComponent + preset.folderSuffix, isDirectory: true)
    }
}
