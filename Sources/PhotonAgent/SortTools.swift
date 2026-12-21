import Foundation
import PhotonCore

/// Lightroom's View ▸ Sort and Custom Order ("User Order") from the command line and MCP: the
/// same per-folder sort and order the app's Grid and filmstrip use (kept in Photon's library file,
/// never in the photo folder).
///
///     photon-cli sort ~/Pictures/Shoot                              (the folder in its sort)
///     photon-cli sort ~/Pictures/Shoot --by rating --descending
///     photon-cli sort ~/Pictures/Shoot --move c.jpg --before a.jpg  (User Order, as a drag)
///     photon-cli sort ~/Pictures/Shoot --move a.jpg,b.jpg --after d.jpg
///     photon-cli sort ~/Pictures/Shoot --order c.jpg,a.jpg          (these first, the rest after)
enum SortTools {
    static let all: [Tool] = [
        Tool(name: "photon_sort", command: "sort",
             summary: "A folder's photo order as the app's Grid and filmstrip show it (Lightroom's View ▸ Sort): returns the photos in order; `by` changes the sort (" + LibrarySortCriterion.allCases.map(\.rawValue).joined(separator: ", ") + "), `descending` its direction. User Order is your own order: `move` with `before` or `after` puts photos before or after another, keeping their order (as dragging in the Grid does; neither = the end), `order` lists photos to put first in that order. Either switches the sort to userOrder.",
             properties: [
                "folder": .object(["type": "string", "description": "The folder of photos."]),
                "by": .object(["type": "string", "description": .string("The sort: " + LibrarySortCriterion.allCases.map(\.rawValue).joined(separator: ", ") + "."),
                               "enum": .array(LibrarySortCriterion.allCases.map { .string($0.rawValue) })]),
                "descending": .object(["type": "boolean", "description": "Z–A (default A–Z)."]),
                "move": .object(["type": ["array", "string"], "items": ["type": "string"], "description": "User Order: photos to move (file names or paths)."]),
                "before": .object(["type": "string", "description": "User Order: the photo they go before (default: the end)."]),
                "after": .object(["type": "string", "description": "User Order: the photo they go after (instead of `before`)."]),
                "order": .object(["type": ["array", "string"], "items": ["type": "string"], "description": "User Order: photos to put first, in this order (comma-separated or a list)."]),
             ],
             required: ["folder"], positionals: ["folder"], aliases: ["desc": "descending", "sort": "by"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let folder = URL(fileURLWithPath: (try a.string("folder") as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        let items: [PhotoItem]
        do { items = try PhotoScanner.scan(folder, virtualCopies: true) } catch { throw AgentError.notFound("Can't read “\(folder.path)”: \(error.localizedDescription)") }
        let store = LibraryOrderStore(), key = LibraryOrderStore.key(folder: folder)
        var sort = store.sort(key) ?? LibrarySort()
        var userOrder = store.order(key)
        func photo(_ name: String) throws -> URL {
            let n = name.trimmingCharacters(in: .whitespaces)
            if let it = items.first(where: { $0.id.lastPathComponent.caseInsensitiveCompare(n) == .orderedSame || $0.id.path == (n as NSString).expandingTildeInPath }) { return it.id }
            throw AgentError.notFound("No photo “\(n)” in \(folder.lastPathComponent).")
        }
        if let by = try a.optString("by") {
            guard let c = LibrarySortCriterion(rawValue: by) else {
                throw AgentError.badArgument("The sort is one of \(LibrarySortCriterion.allCases.map(\.rawValue).joined(separator: ", ")), not “\(by)”.")
            }
            sort.criterion = c
        }
        if a.has("descending") { sort.ascending = !(try a.bool("descending")) }
        func entries() -> [LibrarySort.Entry] {
            items.map { it in
                let m = Sidecar.metadata(for: it.id) ?? (it.isVirtualCopy ? nil : LibraryMetadataXMP.read(it.master, companion: it.companion)) ?? LibraryMetadata()
                return LibrarySort.Entry(id: it.id, master: it.master, copyIndex: it.copyIndex,
                                         captureDate: sort.criterion == .captureTime ? PhotoImporter.captureDate(it.companion ?? it.master) : nil, metadata: m)
            }
        }
        let moving = try a.strings("move").flatMap { $0.split(separator: ",").map(String.init) }.map(photo)
        let first = try a.strings("order").flatMap { $0.split(separator: ",").map(String.init) }.map(photo)
        if !moving.isEmpty || !first.isEmpty {
            let shown = sort.sorted(entries(), userOrder: userOrder).map(\.id)
            if !moving.isEmpty {
                // the gap they drop into, as a drag's insertion bar: before a photo, after one, or the end
                let before = try a.optString("before").map(photo), after = try a.optString("after").map(photo)
                if before != nil && after != nil { throw AgentError.badArgument("Give `before` or `after`, not both.") }
                let gap = before.flatMap { b in shown.firstIndex { LibrarySort.same($0, b) } }
                    ?? after.flatMap { t in shown.firstIndex { LibrarySort.same($0, t) }.map { $0 + 1 } } ?? shown.count
                userOrder = LibraryDropSpot.order(dropping: moving, at: gap, in: shown)
            } else {
                userOrder = first + shown.filter { !first.contains($0) }
            }
            try store.setOrder(userOrder, for: key)
            sort = LibrarySort(.userOrder, ascending: true)
        }
        try store.setSort(sort, for: key)
        let list = sort.sorted(entries(), userOrder: userOrder)
        return ToolOutput(["folder": .string(folder.path), "sort": .string(sort.criterion.rawValue), "descending": .bool(!sort.ascending),
                           "photos": .array(list.map { .string($0.id.lastPathComponent) })])
    }
}
