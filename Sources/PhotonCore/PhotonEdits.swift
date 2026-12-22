import Foundation

/// The files next to a photo that hold what was done to it in Photon, for copying it somewhere else:
/// `<file>.photon.json` (edits, snapshots, rating), a virtual copy's `<file>.copy-N.photon.json`, the
/// `.infocus.json` of before the rename, and the hidden folder of Remove fills.
enum PhotonEdits {
    /// A folder's files, its virtual copies' found once for all its photos.
    struct Listing {
        let names: Set<String>
        private(set) var copies: [String: [String]] = [:]
        init(_ list: [String]) {
            names = Set(list)
            for n in list where n.hasSuffix(Sidecar.suffix) && n.contains(VirtualCopy.marker) {
                let id = URL(fileURLWithPath: "/" + n.dropLast(Sidecar.suffix.count))
                if let (master, _) = VirtualCopy.parse(id) { copies[master.lastPathComponent, default: []].append(n) }
            }
        }
    }

    /// Those of `photo` in its folder; its partner JPEG's too, when it goes along.
    static func files(of photo: URL, partner: URL? = nil, in folder: Listing) -> [URL] {
        let dir = photo.deletingLastPathComponent()
        return [photo, partner].compactMap { $0 }.flatMap { p -> [String] in
            let file = p.lastPathComponent
            return [file + Sidecar.suffix, file + Sidecar.legacySuffix, FillStore.folder(for: p).lastPathComponent].filter(folder.names.contains)
                + (folder.copies[file] ?? []).sorted()
        }.map { dir.appendingPathComponent($0) }
    }

    /// Where such a file goes when its photo `from` is copied as `to` (its partner takes the same new name).
    static func target(_ file: URL, from: URL, to: URL) -> URL {
        let old = from.deletingPathExtension().lastPathComponent, new = to.deletingPathExtension().lastPathComponent
        let name = file.lastPathComponent
        let dot = name.hasPrefix("." + old) ? "." : ""
        return to.deletingLastPathComponent().appendingPathComponent(dot + new + name.dropFirst(dot.count + old.count))
    }
}
