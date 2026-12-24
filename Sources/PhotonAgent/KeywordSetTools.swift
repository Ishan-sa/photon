import Foundation
import PhotonCore

/// Lightroom's keyword sets and keyword shortcut from the command line and MCP, the same ones as the
/// app's (`keyword-sets.json` in Photon's library folder).
///
///     photon-cli keyword-set list
///     photon-cli keyword-set create Dubai --keywords "Marina, Palm, , Downtown"      (nine places; blank: empty)
///     photon-cli keyword-set edit "Wedding Photography" --slot 3 --keywords Mehendi
///     photon-cli keyword-set use Dubai                                              (the one the app's panel shows)
///     photon-cli keyword-set apply Dubai a.jpg b.jpg --slot 1                       (the app's ⌥1)
///     photon-cli keyword-shortcut set --keywords "Dubai"
///     photon-cli keyword-shortcut toggle a.jpg b.jpg                                (the app's ⇧K)
enum KeywordSetTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let photos = prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1).", ["items": ["type": "string"]])
    private static let mode = prop("string", "toggle (default: added, or removed when all the photos have it), add or remove.", ["enum": ["toggle", "add", "remove"]])

    static let all: [Tool] = [
        Tool(name: "photon_keyword_sets", command: "keyword-set",
             summary: "Lightroom's keyword sets, as the app's Keywording panel has them: nine keywords under a name. There's Recent Keywords, Outdoor Photography, Portrait Photography and Wedding Photography, and the ones made here. Actions: list, show, create, edit (`keywords`, all nine or one `slot`; `to` renames), delete, restore (a built-in set's own keywords), use (the set the app shows), next / previous (the app's ⌥0 / ⌥⇧0), apply (puts the keyword in `slot` on `photos`, the app's ⌥1 to ⌥9; without `name`, from the set in use).",
             properties: ["action": prop("string", "list, show, create, edit, delete, restore, use, next, previous or apply.",
                                         ["enum": ["list", "show", "create", "edit", "delete", "restore", "use", "next", "previous", "apply"]]),
                          "name": prop("string", "The set (show and apply: the one in use when left out)."),
                          "to": prop("string", "edit: its new name."),
                          "keywords": prop("string", "create / edit: the nine keywords in order, comma-separated; a blank one leaves that place empty. With `slot`, that place's keyword."),
                          "slot": prop("integer", "apply / edit: which of the nine, 1 to 9."),
                          "photos": photos, "mode": mode],
             required: ["action"], positionals: ["action", "name", "photos"], aliases: [:], run: { try plain($0, sets) }),
        Tool(name: "photon_keyword_shortcut", command: "keyword-shortcut",
             summary: "Lightroom's keyword shortcut: the keyword the app's ⇧K puts on the selected photos (Metadata ▸ Set Keyword Shortcut…). Actions: show, set (`keywords`; one, or several comma-separated), clear, toggle (on `photos`, as ⇧K does: added, or removed when all the photos have it).",
             properties: ["action": prop("string", "show, set, clear or toggle.", ["enum": ["show", "set", "clear", "toggle"]]),
                          "photos": photos, "keywords": prop("string", "set: the keyword."), "mode": mode],
             required: ["action"], positionals: ["action", "photos"], aliases: [:], run: { try plain($0, shortcut) }),
    ]

    /// The reasons as the app words them.
    private static func plain(_ a: Arguments, _ body: (Arguments) throws -> ToolOutput) throws -> ToolOutput {
        do { return try body(a) } catch let e as KeywordSetError {
            if case .notFound = e { throw AgentError.notFound(e.localizedDescription) }
            throw AgentError.badArgument(e.localizedDescription)
        } catch let e as KeywordError { throw AgentError.badArgument(e.localizedDescription) }
    }

    private static func json(_ s: KeywordSet, _ all: KeywordSets) -> JSON {
        .object(["name": .string(s.name), "keywords": .array(s.keywords.map { .string($0) }), "inUse": .bool(s.id == all.current.id),
                 "builtIn": .bool(KeywordSets.isRecent(s.name) || KeywordSets.isBuiltIn(s.name)), "changed": .bool(all.isChanged(s.name))])
    }

    private static func sets(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased(), store = KeywordSetStore()
        let name = try a.optString("name")?.trimmingCharacters(in: .whitespaces) ?? ""
        func named() throws -> String {
            guard !name.isEmpty else { throw AgentError.badArgument("Name the keyword set.") }
            return name
        }
        func slot() throws -> Int? {
            guard let n = try a.optInt("slot") else { return nil }
            guard (1...KeywordSet.count).contains(n) else { throw AgentError.badArgument("The slot is 1 to 9, not \(n).") }
            return n
        }
        func set(_ s: KeywordSets) throws -> KeywordSet {
            if name.isEmpty { return s.current }
            guard let found = s[name] else { throw KeywordSetError.notFound(name) }
            return found
        }
        /// Nine typed in order; "Places > Dubai" puts Dubai inside Places in the Keyword List.
        func nine(_ text: String) throws -> [String] {
            let p = text.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            guard p.count <= KeywordSet.count else { throw AgentError.badArgument("A keyword set has nine keywords, not \(p.count).") }
            return try KeywordStore().update { l in try p.map { try l.typedPlace($0) } }
        }
        func changed(_ n: String, _ body: (inout KeywordSets) throws -> Void) throws -> ToolOutput {
            let s = try store.update { s -> KeywordSets in try body(&s); return s }
            guard let set = s[n] else { throw KeywordSetError.notFound(n) }
            return ToolOutput(json(set, s))
        }

        switch action {
        case "list":
            let s = store.load()
            return ToolOutput(["sets": .array(s.all.map { json($0, s) }), "inUse": .string(s.current.name), "shortcut": .array(s.shortcut.map { .string($0) })])
        case "show":
            let s = store.load()
            return ToolOutput(json(try set(s), s))
        case "create":
            let n = try named()
            if let there = store.load()[n] { throw KeywordSetError.taken(there.name) }
            let k = try nine(try a.optString("keywords") ?? "")
            return try changed(n) { try $0.create(KeywordSet(n, k)) }
        case "edit":
            let n = try named(), text = try a.optString("keywords"), to = try a.optString("to")?.trimmingCharacters(in: .whitespaces), slot = try slot()
            guard text != nil || to != nil else { throw AgentError.badArgument("Give --keywords, or a new name with --to.") }
            // looked at before a keyword of it can go in the Keyword List
            let there = try set(store.load())
            if KeywordSets.isRecent(there.name) { throw KeywordSetError.recent }
            let k = try text.map { t in try slot == nil ? nine(t) : [KeywordStore().update { try $0.typedPlace(t) }] }
            return try changed(to ?? n) { s in
                if let to { try s.rename(n, to: to) }
                guard var set = s[to ?? n] else { throw KeywordSetError.notFound(n) }
                if let k {
                    var all = set.keywords
                    if let slot { all[slot - 1] = k[0] } else { all = k }
                    set = KeywordSet(set.name, all)
                    try s.save(set)
                }
            }
        case "delete":
            let n = try named()
            let gone = try store.update { s -> String in let g = s[n]?.name ?? n; try s.delete(n); return g }
            return ToolOutput(["deleted": .string(gone)])
        case "restore": let n = try named(); return try changed(n) { try $0.restore(n) }
        case "use": let n = try named(); return try changed(n) { try $0.show(n) }
        case "next", "previous":
            let s = try store.update { s -> KeywordSets in s.cycle(back: action == "previous"); return s }
            return ToolOutput(json(s.current, s))
        case "apply":
            var refs = try a.has("photos") ? a.strings("photos") : []
            var s = try? set(store.load())
            // `apply a.jpg --slot 1`: no set named, the first word is a photo
            if s == nil, FileManager.default.fileExists(atPath: Operations.path(name).path) { refs.insert(name, at: 0); s = store.load().current }
            guard let s else { throw KeywordSetError.notFound(name) }
            guard let n = try slot() else { throw AgentError.badArgument("Say which keyword with --slot 1 to 9.") }
            guard let k = s.keyword(n) else { throw KeywordSetError.emptyPlace(n) }
            return try put([k], on: refs, a, inPlace: KeywordSets.isRecent(s.name))
        default: throw AgentError.badArgument("The action is list, show, create, edit, delete, restore, use, next, previous or apply, not “\(action)”.")
        }
    }

    private static func shortcut(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased(), store = KeywordSetStore()
        func report(_ k: [String]) -> ToolOutput { ToolOutput(["shortcut": .array(k.map { .string($0) })]) }
        switch action {
        case "show": return report(store.load().shortcut)
        case "set":
            // `set Dubai` reads as well as `set --keywords Dubai`
            let text = try a.optString("keywords") ?? (a.has("photos") ? a.strings("photos").joined(separator: ", ") : "")
            let k = try KeywordStore().update { try $0.typed(text) }
            guard !k.isEmpty else { throw AgentError.badArgument("Give the keyword with --keywords.") }
            return report(try store.update { $0.setShortcut(k); return $0.shortcut })
        case "clear": return report(try store.update { $0.setShortcut([]); return $0.shortcut })
        case "toggle", "apply":
            let k = store.load().shortcut
            guard !k.isEmpty else { throw AgentError.badArgument("There's no keyword shortcut yet: set one with keyword-shortcut set.") }
            return try put(k, on: a.has("photos") ? a.strings("photos") : [], a, inPlace: false)
        default: throw AgentError.badArgument("The action is show, set, clear or toggle, not “\(action)”.")
        }
    }

    /// Keywords put on photos, or taken off them, the way the app's keys do it.
    private static func put(_ keywords: [String], on photos: [String], _ a: Arguments, inPlace: Bool) throws -> ToolOutput {
        let refs = try photos.map(PhotoRef.resolve), mode = try a.optString("mode")?.lowercased() ?? "toggle"
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        guard ["toggle", "add", "remove"].contains(mode) else { throw AgentError.badArgument("The mode is toggle, add or remove, not “\(mode)”.") }
        let want = Set(keywords.map { $0.lowercased() })
        let on = mode == "add" || mode == "toggle" && !refs.allSatisfy { want.isSubset(of: RatingTools.current($0).0.keywords.map { $0.lowercased() }) }
        let words = on ? try KeywordStore().update { l in keywords.map { l.note($0); return l[$0]?.name ?? $0 } } : keywords
        let out = try LibraryExtrasTools.save(refs) { m in
            if on { m.keywords = LibraryMetadata.cleanKeywords(m.keywords + words) } else { m.keywords.removeAll { want.contains($0.lowercased()) } }
        }
        if on { try KeywordSetStore().update { $0.used(words, inPlace: inPlace) } }
        var o = out.json.object ?? [:]
        o[on ? "added" : "removed"] = .array(words.map { .string($0) })
        return ToolOutput(.object(o))
    }
}
