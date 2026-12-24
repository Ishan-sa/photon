import Foundation
import PhotonCore

// Several programs can change one photo or document at once: the app, photon-cli, photon-mcp, two
// agents. Commands on the same photo or document take turns (`Tool.turn`), and a command whose
// photo or document was changed by the app while it worked never saves over that change.

/// What this command read, to see whether it changed by the time it saves.
final class Seen: @unchecked Sendable {
    @TaskLocal static var current: Seen?
    private let lock = NSLock()
    private var photos: [URL: EditSettings] = [:]
    private var documents: [String: String] = [:]

    subscript(photo id: URL) -> EditSettings? {
        get { lock.withLock { photos[id] } }
        set { lock.withLock { photos[id] = newValue } }
    }
    subscript(document url: URL) -> String? {
        get { lock.withLock { documents[url.path] } }
        set { lock.withLock { documents[url.path] = newValue } }
    }
}

extension Tool {
    /// Commands that only look: they don't wait for each other.
    private static let looking: Set<String> = [
        "photo_info", "get_settings", "histogram", "detect_people", "list_copies", "list_snapshots", "render_preview",
        "photon_doc_info", "photon_doc_render", "photon_doc_export", "photon_doc_export_psd", "photon_doc_sample_color",
    ]

    /// How long a command waits for the ones before it. One that crashed holds nobody up (the system lets
    /// go of its lock), so this is only for one that hangs; a queue of slow ones needs its time.
    private static let turnWait: Double = 600

    /// Runs `body` when no other program's command is changing the same photo or document.
    func turn(_ a: Arguments, _ body: () async throws -> ToolOutput) async throws -> ToolOutput {
        func work() async throws -> ToolOutput { try await Seen.$current.withValue(Seen()) { try await body() } }
        guard !Self.looking.contains(name) else { return try await work() }
        if let d = (try? a.optString("doc")) ?? nil { return try await FileLock.hold(Operations.path(d), kind: "tool", wait: Self.turnWait, work) }
        if let p = (try? a.optString("photo")) ?? nil {
            // a RAW and its JPEG are one photo
            return try await FileLock.hold(Operations.path(p).deletingPathExtension(), kind: "tool", wait: Self.turnWait, work)
        }
        // ratings, flags, labels, keywords, stacks: a command reads the marks of all its photos, then saves each
        if ["photon_rate", "photon_flag", "photon_label", "photon_keywords", "photon_keyword_list", "photon_keyword_sets", "photon_keyword_shortcut", "photon_quick_collection", "photon_stack", "photon_texts", "photon_lightroom_catalog"].contains(name) {
            return try await FileLock.hold(URL(fileURLWithPath: "/marks"), kind: "tool", wait: Self.turnWait, work)
        }
        return try await work()
    }
}

/// Three-way merge of settings: what a command changed, onto what the app saved meanwhile.
enum SettingsMerge {
    /// nil when both changed the same thing.
    static func merge(base: EditSettings, ours: EditSettings, theirs: EditSettings) -> EditSettings? {
        guard let b = try? JSON(encoding: base), let o = try? JSON(encoding: ours), let t = try? JSON(encoding: theirs) else { return nil }
        do { return try merge(b, o, t)?.decode(EditSettings.self) } catch { return nil }
    }

    private struct Conflict: Error {}

    static func merge(_ base: JSON?, _ ours: JSON?, _ theirs: JSON?) throws -> JSON? {
        if ours == theirs || theirs == base { return ours }
        if ours == base { return theirs }
        if case .object(let o)? = ours, case .object(let t)? = theirs {
            let b = base?.object ?? [:]
            var out: [String: JSON] = [:]
            for k in Set(o.keys).union(t.keys) { out[k] = try merge(b[k], o[k], t[k]) }
            return .object(out)
        }
        // layers: by id, ours in our order, then the ones they added
        if let o = keyed(ours), let t = keyed(theirs), let b = keyed(base ?? .array([])) {
            func find(_ l: [(String, JSON)], _ id: String) -> JSON? { l.first { $0.0 == id }?.1 }
            let mine = Set(o.map(\.0))
            let kept = try o.compactMap { try merge(find(b, $0.0), $0.1, find(t, $0.0)) }
            let added = try t.filter { !mine.contains($0.0) }.compactMap { try merge(find(b, $0.0), nil, $0.1) }
            return .array(kept + added)
        }
        throw Conflict()
    }

    private static func keyed(_ j: JSON?) -> [(String, JSON)]? {
        guard let a = j?.array else { return nil }
        let ids = a.compactMap { $0["id"]?.string }
        return ids.count == a.count && Set(ids).count == ids.count ? Array(zip(ids, a)) : nil
    }
}
