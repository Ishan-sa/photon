import Foundation
import PhotonCore

/// Sync through a folder, as in File ▸ Sync Through a Folder….
///
///     photon-cli folder-sync                                          (how things stand)
///     photon-cli folder-sync on "~/Dropbox"
///     photon-cli folder-sync now
///     photon-cli folder-sync conflicts
///     photon-cli folder-sync settle <id> --mac Laptop
///     photon-cli folder-sync stop
///
/// While the app is open it does the syncing itself, since it has edits in memory that nobody else can see:
/// `now` asks it and waits.
enum FolderSyncTools {
    /// Changed by the tests only.
    @MainActor static var environment: () -> FolderSyncEnvironment = { FolderSyncEnvironment() }

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    private static let actions = ["status", "on", "now", "pause", "resume", "stop", "people", "conflicts", "settle", "earlier", "restore"]

    static let all: [Tool] = [
        Tool(name: "photon_folder_sync", command: "folder-sync",
             summary: "Keeps the edits of the same photos in step on several Macs through a folder they all reach (iCloud Drive, Dropbox, a NAS…). Develop settings, masks, snapshots, virtual copies, ratings, flags, labels, keywords, texts, places and collections go in it; photos never do. status (the default): how it stands, and what waits or is in the way. on: turns it on with `folder`. now: syncs. pause, resume, stop: stopping leaves every file as it is. conflicts: what two Macs changed without knowing of each other, both versions kept. settle: `id` with the `mac` whose version stays (without it, the one shown). earlier and restore: files as they were before sync replaced them. people: whether names of people and face areas sync too (off unless `enabled`).",
             properties: [
                "action": prop("string", "What to do (default status).", ["enum": .array(actions.map { .string($0) })]),
                "folder": prop("string", "on: the folder to sync through, one the other Mac reaches too. Photon makes “Photon Sync” in it."),
                "photos": prop(["array", "string"], "now: folders of photos to look through besides those Photon knows (opened in the app, or with photos in collections), so edits from the other Mac find their photos there.", ["items": ["type": "string"]]),
                "refill": prop("boolean", "now: the folder was emptied; put this Mac's edits in it again."),
                "resets": prop("string", "now: the edits of many photos disappeared here at once. bring-back takes them from the folder; accept resets those photos on the other Macs too.", ["enum": ["bring-back", "accept"]]),
                "id": prop("string", "settle: the conflict (from conflicts). restore: the earlier version (from earlier)."),
                "mac": prop("string", "settle: the Mac whose version stays, by name or id."),
                "enabled": prop("boolean", "people: true or false."),
             ], required: [], positionals: ["action", "folder"], aliases: [:], run: run),
    ]

    @MainActor private static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.optString("action") ?? "status"
        guard actions.contains(action) else { throw AgentError.badArgument("The action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        // `settle <id>` and `restore <id>`: the second word is the id there
        let word = try a.optString("folder"), id = try a.optString("id") ?? word
        let mac = try a.optString("mac"), refill = try a.bool("refill"), resets = try a.optString("resets")
        if let r = resets, r != "bring-back", r != "accept" { throw AgentError.badArgument("`resets` is bring-back or accept.") }
        let enabled = a.has("enabled") ? try a.bool("enabled") : word.flatMap { ["on": true, "true": true, "off": false, "false": false][$0.lowercased()] }
        let folder = word.map { Operations.path($0) }
        var env = environment()
        env.folders += try a.strings("photos").map(Operations.path)
        do {
            // reading photos takes a while: never on the main thread
            return try await Task.detached(priority: .utility) { [env] in
                let sync = FolderSync(env)
                func need(_ v: String?, _ what: String) throws -> String {
                    guard let v, !v.isEmpty else { throw AgentError.badArgument(what) }
                    return v
                }
                switch action {
                case "on":
                    guard let folder else { throw AgentError.badArgument("Say which folder: folder-sync on <folder>.") }
                    try sync.setUp(folder: folder)
                    return ToolOutput(json(sync.status(), sync, note: "On. `folder-sync now` syncs; the app does it by itself while it's open."))
                case "now":
                    guard sync.settings.on else { throw FolderSyncError.off }
                    if sync.appIsOpen {
                        guard !refill, resets == nil else { throw AgentError.badArgument("Photon is open: answer that in File ▸ Sync Through a Folder…, or quit it first.") }
                        return ToolOutput(json(try sync.askApp(), sync))
                    }
                    return ToolOutput(json(try sync.sync(FolderSyncRequest(refill: refill, resets: resets.map { $0 == "accept" ? .accept : .bringBack })), sync))
                case "pause": try sync.setPaused(true)
                case "resume": try sync.setPaused(false)
                case "stop":
                    try sync.stop()
                    return ToolOutput(json(sync.status(), sync, note: "Every file here and in the folder stays as it is."))
                case "people":
                    guard let enabled else { throw AgentError.badArgument("Say on or off: folder-sync people on. Names of people and where their faces are count as biometric data, so they stay on this Mac unless you turn this on.") }
                    try sync.setPeople(enabled)
                case "conflicts":
                    return ToolOutput(.object(["conflicts": .array(sync.conflicts().map(json))]))
                case "settle":
                    let id = try need(id, "Say which conflict: folder-sync settle <id> (folder-sync conflicts lists them).")
                    var choice: String?
                    if let mac {
                        guard let c = sync.conflicts().first(where: { $0.id == id }) else { throw FolderSyncError.notFound(id) }
                        let l = c.choices.filter { $0.id == mac || $0.mac.localizedCaseInsensitiveCompare(mac) == .orderedSame }
                        guard l.count == 1 else { throw AgentError.badArgument("Name one of: \(c.choices.map { "\($0.mac) (\($0.id))" }.joined(separator: ", ")).") }
                        choice = l[0].id
                    }
                    try sync.settle(id, mac: choice)
                    return ToolOutput(.object(["settled": .string(id), "conflicts": .number(Double(sync.conflicts().count)), "note": "It's put on the photo and sent at the next sync (folder-sync now)."]))
                case "earlier":
                    return ToolOutput(.object(["earlier": .array(sync.earlier().map { .object(["id": .string($0.id), "file": .string($0.path), "date": .string($0.date.formatted(.iso8601))]) })]))
                case "restore":
                    let u = try sync.restore(try need(id, "Say which one: folder-sync restore <id> (folder-sync earlier lists them)."))
                    return ToolOutput(.object(["restored": .string(u.path)]))
                default: break
                }
                return ToolOutput(json(sync.status(), sync))
            }.value
        } catch let e as FolderSyncError {
            if case .notFound = e { throw AgentError.notFound(e.localizedDescription) }
            throw AgentError.badArgument(e.localizedDescription)
        }
    }

    private static func json(_ st: FolderSyncStatus, _ sync: FolderSync, note: String? = nil) -> JSON {
        var o: [String: JSON] = ["state": .string(st.state.rawValue), "message": .string(st.message)]
        func list(_ k: String, _ l: [String]) { if !l.isEmpty { o[k] = .array(l.map { .string($0) }) } }
        func count(_ k: String, _ n: Int) { if n > 0 { o[k] = .number(Double(n)) } }
        if st.state != .off {
            o["folder"] = .string(st.folder)
            o["people"] = .bool(sync.settings.people)
            if let d = st.lastSync { o["lastSync"] = .string(d.formatted(.iso8601)) }
            o["macs"] = .array(st.macs.map { .object(["name": .string($0.name), "id": .string($0.id), "lastSeen": .string($0.date.formatted(.iso8601))]) })
            o["conflicts"] = .number(Double(st.conflicts))
            o["filesSent"] = .number(Double(st.sent)); o["filesReceived"] = .number(Double(st.received))
            count("photosNotOnThisMac", st.photosWaiting); list("waiting", st.waitingNames)
            count("photosToRead", st.photosToRead); count("filesArriving", st.filesArriving)
            list("uncertain", st.uncertain); list("problems", st.problems)
            switch st.question {
            case .emptied: o["question"] = "The folder was emptied. `folder-sync now --refill` puts this Mac's edits in it again; nothing was removed here."
            case .resets: o["question"] = "The edits of many photos disappeared here at once. `folder-sync now --resets bring-back` takes them from the folder, `--resets accept` resets those photos on the other Macs too."
            case nil: break
            }
        }
        if let note { o["note"] = .string(note) }
        return .object(o)
    }

    private static func json(_ c: FolderSyncConflict) -> JSON {
        var o: [String: JSON] = ["id": .string(c.id), "item": .string(c.item), "what": .string(c.what), "otherIsASnapshot": .bool(c.hasSnapshot),
                                 "versions": .array(c.choices.map { .object(["mac": .string($0.mac), "id": .string($0.id), "date": .string($0.date.formatted(.iso8601)), "value": .string($0.value), "shown": .bool($0.shown)]) })]
        if let p = c.path { o["photo"] = .string(p) }
        return .object(o)
    }
}
