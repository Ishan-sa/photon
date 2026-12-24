import CryptoKit
import Foundation

/// Lightroom's View ▸ Sort: the order the Grid and the filmstrip show photos in, with
/// User Order (Lightroom's Custom Order) set by dragging photos in the Grid or filmstrip.
public enum LibrarySortCriterion: String, CaseIterable, Codable, Sendable {
    case captureTime, userOrder, rating, pick, labelText, labelColor, fileName, fileExtension, fileType

    /// The name in Lightroom's View ▸ Sort menu.
    public var label: String {
        switch self {
        case .captureTime: "Capture Time"
        case .userOrder: "User Order"
        case .rating: "Rating"
        case .pick: "Pick"
        case .labelText: "Label Text"
        case .labelColor: "Label Color"
        case .fileName: "File Name"
        case .fileExtension: "File Extension"
        case .fileType: "File Type"
        }
    }
}

/// A sort: what by, and which way.
public struct LibrarySort: Codable, Equatable, Sendable {
    public var criterion: LibrarySortCriterion
    public var ascending: Bool
    public init(_ criterion: LibrarySortCriterion = .fileName, ascending: Bool = true) {
        self.criterion = criterion; self.ascending = ascending
    }

    /// What the sort needs to know about a photo.
    public struct Entry: Sendable {
        public var id: URL
        public var master: URL
        public var copyIndex: Int?
        public var captureDate: Date?
        public var metadata: LibraryMetadata
        public init(id: URL, master: URL, copyIndex: Int? = nil, captureDate: Date? = nil, metadata: LibraryMetadata = LibraryMetadata()) {
            self.id = id; self.master = master; self.copyIndex = copyIndex; self.captureDate = captureDate; self.metadata = metadata
        }
    }

    /// The entries in this order. Ties fall back to the file name (a virtual copy after its photo);
    /// User Order puts photos in `userOrder` (ids) first, in that order, then the rest by name.
    public func sorted(_ list: [Entry], userOrder: [URL] = []) -> [Entry] {
        order(list, userOrder: userOrder).map { list[$0] }
    }

    /// The same order as `sorted`, as positions in `list` (for a caller that keeps something
    /// else alongside each entry: it doesn't have to look its things up again by id).
    public func order(_ list: [Entry], userOrder: [URL] = []) -> [Int] {
        let rank = Dictionary(userOrder.enumerated().map { ($1.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        func byName(_ a: Entry, _ b: Entry) -> Bool {
            let c = a.master.lastPathComponent.localizedStandardCompare(b.master.lastPathComponent)
            if c != .orderedSame { return c == .orderedAscending }
            if a.master.path != b.master.path { return a.master.path < b.master.path }
            return (a.copyIndex ?? 0) < (b.copyIndex ?? 0)
        }
        /// -1, 0, 1 by this criterion alone.
        func compare(_ a: Entry, _ b: Entry) -> Int {
            func cmp<T: Comparable>(_ x: T, _ y: T) -> Int { x < y ? -1 : x > y ? 1 : 0 }
            switch criterion {
            case .captureTime:
                switch (a.captureDate, b.captureDate) {
                case let (x?, y?): return cmp(x, y)
                case (nil, _?): return 1
                case (_?, nil): return -1
                default: return 0
                }
            case .userOrder:
                let x = rank[a.id.standardizedFileURL.path], y = rank[b.id.standardizedFileURL.path]
                switch (x, y) {
                case let (x?, y?): return cmp(x, y)
                case (nil, _?): return 1
                case (_?, nil): return -1
                default: return 0
                }
            case .rating: return cmp(a.metadata.rating, b.metadata.rating)
            case .pick: return cmp(a.metadata.flag, b.metadata.flag)
            case .labelText: return cmp(a.metadata.label.xmpValue ?? "", b.metadata.label.xmpValue ?? "")
            case .labelColor:
                let order = ColorLabel.allCases
                return cmp(order.firstIndex(of: a.metadata.label) ?? 0, order.firstIndex(of: b.metadata.label) ?? 0)
            case .fileName: return 0
            case .fileExtension: return cmp(a.master.pathExtension.lowercased(), b.master.pathExtension.lowercased())
            case .fileType:
                func kind(_ u: URL) -> Int { PhotoScanner.rawExtensions.contains(u.pathExtension.lowercased()) ? 0 : PhotoScanner.isVideo(u) ? 2 : 1 }
                return cmp(kind(a.master), kind(b.master))
            }
        }
        let up = list.indices.sorted { i, j in
            let a = list[i], b = list[j]
            let c = compare(a, b)
            return c != 0 ? c < 0 : byName(a, b)
        }
        return ascending ? up : up.reversed()
    }

    /// User Order after dragging `moving` (ids) to just before `target` (nil: the end), starting from
    /// the order shown now (`shown`, ids). Photos keep their order among themselves.
    public static func moving(_ moving: [URL], before target: URL?, in shown: [URL]) -> [URL] {
        let set = Set(moving.map { $0.standardizedFileURL.path })
        let moved = shown.filter { set.contains($0.standardizedFileURL.path) }
        var rest = shown.filter { !set.contains($0.standardizedFileURL.path) }
        let at = target.flatMap { t in rest.firstIndex { $0.standardizedFileURL.path == t.standardizedFileURL.path } } ?? rest.endIndex
        rest.insert(contentsOf: moved, at: at)
        return rest
    }

    /// The whole User Order to save after a drag: `moving` before `target` (nil: after the last photo
    /// shown) among the photos shown (`shown`, in their order). `order` is every photo's order now, those
    /// a filter hides included: they stay where they are, next to the same photos. `all` adds any it
    /// leaves out. Photos are matched by their standardized path, as the library file keeps them
    /// (/private/tmp/… is saved as /tmp/…), and each is listed once.
    public static func userOrder(moving: [URL], before target: URL?, shown: [URL], order: [URL], all: [URL]) -> [URL] {
        func key(_ u: URL) -> String { u.standardizedFileURL.path }
        var seen = Set<String>()
        var list = (order + all).filter { seen.insert(key($0)).inserted }
        // the shown ones as they're shown, in the places they take between the hidden ones
        let showing = Set(shown.map(key))
        var next = shown.filter { seen.contains(key($0)) }.makeIterator()
        for i in list.indices where showing.contains(key(list[i])) { if let u = next.next() { list[i] = u } }
        let set = Set(moving.map(key))
        let moved = list.filter { set.contains(key($0)) }
        list.removeAll { set.contains(key($0)) }
        let at: Int
        if let t = target.map(key), let i = list.firstIndex(where: { key($0) == t }) { at = i }
        else { at = list.lastIndex { showing.contains(key($0)) }.map { $0 + 1 } ?? list.endIndex }
        list.insert(contentsOf: moved, at: at)
        return list
    }

    /// Whether two photo ids are the same photo (the library file's standardized paths may differ
    /// from the scanned URLs).
    public static func same(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }
}

/// Where User Order is kept: one list of photos per source (a folder, or a set of photos opened
/// together), in Photon's library file (`~/Library/Application Support/Photon/Library/user-order.json`;
/// PHOTON_LIBRARY_DIR moves it). Photo folders are never written to. The app and photon-cli share it.
public struct LibraryOrderStore: Sendable {
    public let folder: URL

    public static var defaultFolder: URL {
        if let d = ProcessInfo.processInfo.environment["PHOTON_LIBRARY_DIR"] { return URL(fileURLWithPath: d, isDirectory: true) }
        // a harness run never touches the person's own library file
        if ProcessInfo.processInfo.arguments.contains("--harness") {
            return FileManager.default.temporaryDirectory.appending(path: "photon-harness-library", directoryHint: .isDirectory)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Photon/Library", directoryHint: .isDirectory)
    }

    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }

    var file: URL { folder.appending(path: "user-order.json", directoryHint: .notDirectory) }

    /// A folder's key.
    public static func key(folder: URL) -> String { "folder:" + folder.standardizedFileURL.path }
    /// A set of photos' key (the same photos give the same key, in any order).
    public static func key(photos: [URL]) -> String {
        let joined = photos.map { $0.standardizedFileURL.path }.sorted().joined(separator: "\n")
        return "photos:" + SHA256.hash(data: Data(joined.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private struct Saved: Codable { var orders: [String: [String]] = [:]; var sorts: [String: LibrarySort] = [:] }

    private func read() -> Saved {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    private func write(_ s: Saved) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try enc.encode(s), to: file, replacing: Saved.self)
    }

    /// The source's User Order (photo ids), [] when it has none.
    public func order(_ key: String) -> [URL] { (read().orders[key] ?? []).map { URL(fileURLWithPath: $0) } }

    public func setOrder(_ ids: [URL], for key: String) throws {
        try FileLock.hold(file) {
            var s = read()
            s.orders[key] = ids.isEmpty ? nil : ids.map { $0.standardizedFileURL.path }
            try write(s)
        }
    }

    /// The source's sort (Lightroom remembers it per folder / collection); nil when never set.
    public func sort(_ key: String) -> LibrarySort? { read().sorts[key] }

    public func setSort(_ sort: LibrarySort, for key: String) throws {
        try FileLock.hold(file) {
            var s = read()
            s.sorts[key] = sort
            try write(s)
        }
    }
}
