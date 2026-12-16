import Foundation
import PhotonCore

/// Virtual copies (extra, independent sets of edits for one photo) and snapshots (named
/// versions saved in a photo's sidecar), as the app's Versions features keep them.
extension Operations {
    // MARK: Virtual copies

    static func copyJSON(_ item: PhotoItem) -> JSON {
        ["photo": .string(item.id.path), "copy": item.copyIndex.map { .number(Double($0)) } ?? .null,
         "edited": .bool(PhotoRef.peek(item.id).map { !$0.isDefault } ?? false)]
    }

    static func listCopies(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let original = ref.original
        let all = [original] + VirtualCopy.indices(of: original.master).map { original.virtualCopy($0) }
        return ToolOutput(["image": .string(original.master.path), "versions": .array(all.map(copyJSON))])
    }

    static func createCopy(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let from = try a.optString("from") ?? "current"
        guard ["current", "original"].contains(from) else { throw AgentError.badArgument("“from” is current (this version's settings) or original (no edits).") }
        let n = (VirtualCopy.indices(of: ref.master).max() ?? 0) + 1
        let copy = ref.original.virtualCopy(n)
        let settings = from == "current" ? try ref.settings() : EditSettings()
        try Sidecar.save(settings, snapshots: [], for: copy.id)
        return ToolOutput(["photo": .string(copy.id.path), "copy": .number(Double(n)), "from": .string(from)])
    }

    static func removeCopy(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        guard let n = ref.item.copyIndex else {
            throw AgentError.badArgument("\(ref.id.lastPathComponent) is the photo itself, not a virtual copy; only copies can be removed.")
        }
        let file = Sidecar.url(for: ref.id)
        let fm = FileManager.default
        // to the Trash like the app does, deleted only where there is no Trash
        if (try? fm.trashItem(at: file, resultingItemURL: nil)) == nil { try fm.removeItem(at: file) }
        FileHygiene.dropAppleDouble(for: file)
        return ToolOutput(["removed": .string(ref.id.path), "copy": .number(Double(n))])
    }

    // MARK: Snapshots

    static func snapshotJSON(_ s: Snapshot, index: Int, current: EditSettings) -> JSON {
        ["index": .number(Double(index)), "id": .string(s.id.uuidString), "name": .string(s.name),
         "date": .string(ISO8601DateFormatter().string(from: s.date)), "matchesCurrent": .bool(s.settings == current)]
    }

    /// A snapshot by index, id or name (ignoring case).
    static func snapshotIndex(_ list: [Snapshot], _ key: String) throws -> Int {
        if let i = Int(key) {
            guard list.indices.contains(i) else { throw AgentError.notFound("No snapshot \(i): there are \(list.count).") }
            return i
        }
        if let i = list.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(key) == .orderedSame }) { return i }
        let named = list.indices.filter { list[$0].name.compare(key.trimmingCharacters(in: .whitespaces), options: .caseInsensitive) == .orderedSame }
        if named.count == 1 { return named[0] }
        throw AgentError.notFound(named.isEmpty ? "No snapshot “\(key)”: there are \(list.map(\.name).joined(separator: ", "))." : "Several snapshots are called “\(key)”; use the index or id.")
    }

    static func listSnapshots(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let current = try ref.settings()
        let list = Sidecar.snapshots(for: ref.id)
        return ToolOutput(result(ref, ["snapshots": .array(list.enumerated().map { snapshotJSON($1, index: $0, current: current) })]))
    }

    static func createSnapshot(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let current = try ref.settings()
        let name = (try a.optString("name"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let snap = Snapshot(name: name.flatMap { $0.isEmpty ? nil : $0 } ?? Snapshot.defaultName(), settings: current)
        let list = Sidecar.snapshots(for: ref.id) + [snap]
        try Sidecar.save(current, snapshots: list, for: ref.id)
        return ToolOutput(result(ref, ["snapshot": snapshotJSON(snap, index: list.count - 1, current: current), "count": .number(Double(list.count))]))
    }

    static func applySnapshot(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let list = Sidecar.snapshots(for: ref.id)
        let snap = list[try snapshotIndex(list, try a.string("snapshot"))]
        try ref.save(snap.settings)
        return ToolOutput(result(ref, ["applied": .string(snap.name), "settings": try JSON(encoding: snap.settings)]))
    }

    static func deleteSnapshot(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var list = Sidecar.snapshots(for: ref.id)
        let gone = list.remove(at: try snapshotIndex(list, try a.string("snapshot")))
        try Sidecar.save(try ref.settings(), snapshots: list, for: ref.id)
        return ToolOutput(result(ref, ["deleted": .string(gone.name), "count": .number(Double(list.count))]))
    }
}
