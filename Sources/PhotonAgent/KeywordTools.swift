import Foundation
import PhotonCore

/// Lightroom's Keyword List from the command line and MCP: the list the app's panel shows
/// (`keywords.json` in Photon's library folder), and the photos that have each keyword.
///
///     photon-cli keyword-list list
///     photon-cli keyword-list create Marina --inside Dubai --synonyms "harbour, yacht club"
///     photon-cli keyword-list edit Marina --to "Dubai Marina" --export false
///     photon-cli keyword-list move Marina --inside Dubai        (--inside "" for the top)
///     photon-cli keyword-list show Dubai                        (the photos with it, or one inside it)
///     photon-cli keyword-list delete Marina                     (from the list and every photo)
///     photon-cli keyword-list purge                             (the ones no photo has)
///     photon-cli keyword-list export --file keywords.txt        (Lightroom's format; import, the same way)
enum KeywordTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_keyword_list", command: "keyword-list",
             summary: "Lightroom's Keyword List, as the app's panel has it: every keyword in the library with how many photos have it, nested, with synonyms and export options. Actions: list, create, edit (rename with `to`; changes every photo that has it), move (`inside`: the keyword it goes in, blank for the top), delete (with those inside it, from the list and from every photo), show (the photos with it or one inside it), purge (takes out the ones no photo has), import / export (`file`: Lightroom's keyword text file). Photos are looked for in every folder Photon's library knows, and `folder`. To put keywords on photos use photon_keywords.",
             properties: ["action": prop("string", "list, create, edit, move, delete, show, purge, import or export.",
                                         ["enum": ["list", "create", "edit", "move", "delete", "show", "purge", "import", "export"]]),
                          "name": prop("string", "The keyword."),
                          "to": prop("string", "edit: its new name."),
                          "inside": prop("string", "create / edit / move: the keyword it goes inside (blank: the top of the list)."),
                          "synonyms": prop("string", "create / edit: comma-separated synonyms, exported with it."),
                          "export": prop("boolean", "create / edit: Include on Export (default true)."),
                          "export_containing": prop("boolean", "create / edit: Export Containing Keywords (default true)."),
                          "export_synonyms": prop("boolean", "create / edit: Export Synonyms (default true)."),
                          "folder": prop("string", "Look for photos in this folder too."),
                          "file": prop("string", "import / export: the text file."),
                          "replace": prop("boolean", "export: replace the file if it's there.")],
             required: ["action"], positionals: ["action", "name"],
             aliases: ["export-containing": "export_containing", "export-synonyms": "export_synonyms"], run: run),
    ]

    private static func photos(_ a: Arguments) throws -> [PhotoItem] {
        var folders = CollectionStore().load().catalogFolders
        if let f = try a.optString("folder") {
            let u = Operations.path(f)
            guard FileManager.default.fileExists(atPath: u.path) else { throw AgentError.notFound("There's no folder at \(u.path).") }
            folders.append(CollectionLibrary.folderKey(u))
        }
        return SmartCatalog.items(inFolders: folders)
    }

    private static func json(_ t: KeywordTag, _ list: KeywordList, count: Int? = nil) -> JSON {
        var o: [String: JSON] = ["name": .string(t.name), "path": .string(list.path(of: t.name)), "synonyms": .array(t.synonyms.map { .string($0) }),
                                 "export": .bool(t.export), "exportContaining": .bool(t.exportContaining), "exportSynonyms": .bool(t.exportSynonyms)]
        if let p = t.parent { o["inside"] = .string(p) }
        if let count { o["photos"] = .number(Double(count)) }
        return .object(o)
    }

    /// The options given, on top of what the keyword has.
    private static func options(_ a: Arguments, _ tag: KeywordTag) throws -> KeywordTag {
        var t = tag
        if a.has("inside") { let p = try a.optString("inside")?.trimmingCharacters(in: .whitespaces) ?? ""; t.parent = p.isEmpty ? nil : p }
        if let s = try a.optString("synonyms") { t.synonyms = LibraryMetadata.parseKeywords(s) }
        if a.has("export") { t.export = try a.bool("export") }
        if a.has("export_containing") { t.exportContaining = try a.bool("export_containing") }
        if a.has("export_synonyms") { t.exportSynonyms = try a.bool("export_synonyms") }
        return t
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        do { return try act(a) } catch let e as KeywordError { throw AgentError.badArgument(e.localizedDescription) }
    }

    private static func act(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased(), store = KeywordStore()
        func name() throws -> String {
            guard let n = try a.optString("name"), !n.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("Name the keyword.") }
            return n.trimmingCharacters(in: .whitespaces)
        }
        /// A keyword in the list, or one only photos have.
        func known(_ n: String, _ list: KeywordList, _ tally: @autoclosure () -> KeywordTally) throws {
            if list[n] == nil, tally().count(n) == 0 { throw AgentError.notFound("No keyword “\(n)”.") }
        }
        func tally(_ items: [PhotoItem], _ list: KeywordList) -> KeywordTally { KeywordTally(items.map { KeywordPhotos.marks($0).keywords }, in: list) }
        func failures(_ f: [URL]) -> [String: JSON] { f.isEmpty ? [:] : ["failed": .array(f.map { .string($0.path) })] }

        switch action {
        case "list":
            let list = store.load(), t = tally(try photos(a), list)
            return ToolOutput(["keywords": .array(t.rows(list).map { json(list[$0.name] ?? KeywordTag($0.name), list, count: $0.count) })])
        case "create":
            let n = try name()
            let (t, list) = try store.update { l -> (KeywordTag, KeywordList) in try l.create(try options(a, KeywordTag(n))); return (l[n]!, l) }
            return ToolOutput(json(t, list))
        case "edit", "rename", "move":
            let n = try name(), items = try photos(a)
            if action == "move", !a.has("inside") { throw AgentError.badArgument("Say which keyword it goes in with --inside (blank for the top).") }
            let to = try a.optString("to")
            if action == "rename", to == nil { throw AgentError.badArgument("Give the new name with --to.") }
            let before = store.load(), counts = tally(items, before)
            try known(n, before, counts)
            let old = before[n]?.name ?? n
            if let to, to.lowercased() != old.lowercased(), counts.count(to) > 0 { throw KeywordError.taken(to) }
            let (t, list) = try store.update { l -> (KeywordTag, KeywordList) in
                var t = try options(a, l[n] ?? KeywordTag(n))
                if let to { t.name = to }
                try l.edit(n, to: t)
                return (l[t.name]!, l)
            }
            if t.name != old { try KeywordSetStore().update { $0.renamed(old, to: t.name) } }
            let done = t.name == old ? (changed: [], failed: []) : KeywordPhotos.apply(KeywordPhotos.renaming(old, to: t.name), to: items)
            var o = json(t, list).object ?? [:]
            o["photosChanged"] = .number(Double(done.changed.count))
            return ToolOutput(.object(o.merging(failures(done.failed)) { $1 }))
        case "delete":
            let n = try name(), items = try photos(a), before = store.load()
            try known(n, before, tally(items, before))
            let gone = try store.update { $0.delete([n]) }
            try KeywordSetStore().update { $0.deleted(gone) }
            let done = KeywordPhotos.apply(KeywordPhotos.deleting(gone), to: items)
            return ToolOutput(.object(["deleted": .array(gone.map { .string($0) }), "photosChanged": .number(Double(done.changed.count))].merging(failures(done.failed)) { $1 }))
        case "show":
            let n = try name(), items = try photos(a), list = store.load()
            let names = Set(([n] + list.descendants(of: n)).map { $0.lowercased() })
            let found = items.filter { KeywordPhotos.marks($0).keywords.contains { names.contains($0.lowercased()) } }
            if found.isEmpty, list[n] == nil { throw AgentError.notFound("No keyword “\(n)”.") }
            return ToolOutput(["name": .string(list[n]?.name ?? n), "count": .number(Double(found.count)), "photos": .array(found.map { .string($0.id.path) })])
        case "purge":
            let used = tally(try photos(a), store.load()).used
            let gone = try store.update { $0.purge(used: Set(used)) }
            return ToolOutput(["purged": .array(gone.map { .string($0) }), "count": .number(Double(gone.count))])
        case "import":
            guard let f = try a.optString("file") ?? a.optString("name") else { throw AgentError.badArgument("Give the keyword file with --file.") }
            let u = Operations.path(f)
            guard FileManager.default.fileExists(atPath: u.path) else { throw AgentError.notFound("There's no file at \(u.path).") }
            guard let text = try? String(contentsOf: u, encoding: .utf8) else { throw KeywordError.notAList }
            let (n, total) = try store.update { l -> (Int, Int) in (try l.read(text), l.tags.count) }
            return ToolOutput(["added": .number(Double(n)), "keywords": .number(Double(total))])
        case "export":
            guard let f = try a.optString("file") ?? a.optString("name") else { throw AgentError.badArgument("Say where to with --file.") }
            let u = Operations.path(f), list = store.load()
            let replace = a.has("replace") ? try a.bool("replace") : false
            if FileManager.default.fileExists(atPath: u.path), !replace { throw AgentError.badArgument("\(u.lastPathComponent) is there already. Give --replace true to replace it.") }
            let text = list.text(also: tally(try photos(a), list).used)
            try Data(text.utf8).write(to: u, options: .atomic)
            return ToolOutput(["file": .string(u.path), "keywords": .number(Double(text.split(separator: "\n").filter { !$0.drop { $0 == "\t" }.hasPrefix("{") }.count))])
        default: throw AgentError.badArgument("The action is list, create, edit, move, delete, show, purge, import or export, not “\(action)”.")
        }
    }
}
