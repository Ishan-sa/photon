import Foundation
import PhotonCore

/// Lightroom's Collections panel from the command line and MCP: the same collections, smart
/// collections and collection sets the app shows (Photon's library file, `collections.json`).
///
///     photon-cli collection list
///     photon-cli collection create "Portfolio" a.jpg b.jpg [--set Travel] [--kind set]
///     photon-cli collection add Portfolio c.jpg             (remove, the same way)
///     photon-cli collection rename Portfolio --to "Portfolio 2026"
///     photon-cli collection set-target Portfolio            (B adds to it; "quick" for the Quick Collection)
///     photon-cli collection show Portfolio                  (its photos)
///     photon-cli collection locate Portfolio --to ~/Pictures/Moved   (photos moved in the Finder)
///     photon-cli collection delete Portfolio
///     photon-cli smart-collection create "Best Beach" --rules "rating >= 4; keywords contains beach"
///     photon-cli smart-collection edit "Best Beach" --match any --rules "…"
///     photon-cli smart-collection show "Best Beach" [--folder ~/Pictures/Shoot]
///     photon-cli smart-collection list
///     photon-cli smart-collection export "Best Beach" --file best.lrsmcol   (Lightroom's format)
///     photon-cli smart-collection import --file best.lrsmcol
enum CollectionTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_collection", command: "collection",
             summary: "Lightroom's collections and collection sets, as the app's Collections panel has them. Actions: list (everything, with counts and the target), create (a collection, with photos; kind set for a collection set; `set` puts it inside one), add / remove photos, rename (`to`), duplicate, move (`set`: into that set, blank for the top), delete (a set with all it holds; photos aren't touched), set-target (B in the app adds to it; quick = the Quick Collection again), show (its photos), locate (`to`: where photos moved in the Finder are now; the others that moved with them are found too), remove-missing.",
             properties: ["action": prop("string", "list, create, add, remove, rename, duplicate, move, delete, set-target, show, locate or remove-missing.",
                                         ["enum": ["list", "create", "add", "remove", "rename", "duplicate", "move", "delete", "set-target", "show", "locate", "remove-missing"]]),
                          "name": prop("string", "The collection: its name, Set/Name path, or id."),
                          "photos": prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1).", ["items": ["type": "string"]]),
                          "kind": prop("string", "create: collection (default) or set.", ["enum": ["collection", "set"]]),
                          "set": prop("string", "create / move: the collection set it goes in."),
                          "to": prop("string", "rename: the new name. locate: where the missing photos are now (one of their files, or a folder to look in).")],
             required: ["action"], positionals: ["action", "name", "photos"], aliases: [:], run: collection),
        Tool(name: "photon_smart_collection", command: "smart-collection",
             summary: "Lightroom's smart collections: photos that match rules, looked for in every folder Photon's library knows (or `folder`). Actions: list, create, edit, show (the matching photos), export (Lightroom's .lrsmcol), import (.lrsmcol or Photon's JSON). Rules are one line, `;` between them, groups as any(…), all(…), none(…): e.g. \"rating >= 4; label is red; keywords contains beach; capture inLast 2 weeks; any(camera contains sony; lens words 35mm)\". Fields: " + SmartField.allCases.map(\.rawValue).joined(separator: ", ") + ". Operators: is, isNot, >, <, >=, <=, range a b, contains, containsAll, words, !contains, startsWith, endsWith, empty, notEmpty, true, false, after, before, inLast n unit, notInLast n unit, today. Keywords also match by the ones they're inside: \"keywords contains Places\" finds a photo that only has Dubai, inside Places, and !contains leaves it out. Or give `rules_json`: {match, rules: [{field, operator, value, value2, unit}]}.",
             properties: ["action": prop("string", "list, create, edit, show, export or import.", ["enum": ["list", "create", "edit", "show", "export", "import"]]),
                          "name": prop("string", "The smart collection: its name, Set/Name path, or id."),
                          "rules": prop("string", "The rules in one line (see above)."),
                          "rules_json": prop(["object", "string"], "The rules as JSON: {\"match\": \"all\", \"rules\": [{\"field\": \"rating\", \"operator\": \"atLeast\", \"value\": \"4\"}]}."),
                          "match": prop("string", "Match all (default), any or none of the rules.", ["enum": ["all", "any", "none"]]),
                          "set": prop("string", "create / import: the collection set it goes in."),
                          "to": prop("string", "edit: a new name."),
                          "folder": prop("string", "show: look in this folder only (default: every folder the library knows)."),
                          "replace": prop("boolean", "export: replace the file if it's there."), "file": prop("string", "export / import: the .lrsmcol (or .json) file.")],
             required: ["action"], positionals: ["action", "name"], aliases: ["rules-json": "rules_json"], run: smart),
    ]

    static var store: CollectionStore { CollectionStore() }

    private static func find(_ lib: CollectionLibrary, _ a: Arguments) throws -> PhotoCollection {
        guard let n = try a.optString("name"), !n.isEmpty else { throw AgentError.badArgument("Name the collection.") }
        guard let c = lib.find(n) else { throw AgentError.notFound("No collection “\(n)”.") }
        return c
    }

    private static func parentSet(_ lib: CollectionLibrary, _ a: Arguments) throws -> UUID? {
        guard let s = try a.optString("set"), !s.isEmpty else { return nil }
        guard let c = lib.find(s) else { throw AgentError.notFound("No collection set “\(s)”.") }
        guard c.kind == .set else { throw AgentError.badArgument("“\(c.name)” isn't a collection set.") }
        return c.id
    }

    private static func photos(_ a: Arguments) throws -> [URL] {
        // a comma can separate photos, or be part of a name
        try a.strings("photos").flatMap { s in
            s.contains(",") && (try? PhotoRef.resolve(s)) == nil ? s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : [s]
        }.map { try PhotoRef.resolve($0).id }
    }

    static func json(_ c: PhotoCollection, _ lib: CollectionLibrary) -> JSON {
        var o: [String: JSON] = ["id": .string(c.id.uuidString), "name": .string(c.name), "kind": .string(c.kind.rawValue),
                                 "path": .string(lib.path(of: c.id))]
        if let p = c.parent { o["set"] = .string(lib.path(of: p)) }
        switch c.kind {
        case .collection:
            let gone = c.photos.filter(CollectionLibrary.isMissing).count
            o["count"] = .number(Double(c.photos.count - gone))
            if gone > 0 { o["missing"] = .number(Double(gone)) }        // moved, deleted, or on a drive that isn't connected
            o["target"] = .bool(lib.target == c.id)
        case .smart:
            o["match"] = .string(c.rules?.match.rawValue ?? "all")
            o["rules"] = .string(c.rules.map(SmartRuleSyntax.format) ?? "")
            o["summary"] = .string(c.rules?.summary ?? "")
        case .set:
            o["contains"] = .number(Double(lib.children(of: c.id).count))
        }
        return .object(o)
    }

    private static func wrap<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as CollectionError { throw AgentError.badArgument(e.localizedDescription) }
    }

    // MARK: collection

    static func collection(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        let s = store
        return try wrap {
            switch action {
            case "list":
                let lib = s.load()
                return ToolOutput(["collections": .array(lib.rows().map { json($0.collection, lib) }),
                                   "target": .string(lib.targetCollection.map { lib.path(of: $0.id) } ?? "Quick Collection")])
            case "create":
                guard let name = try a.optString("name") else { throw AgentError.badArgument("Name the new collection.") }
                let kind: CollectionKind = try a.optString("kind") == "set" ? .set : .collection
                let pics = try photos(a)
                if kind == .set, !pics.isEmpty { throw AgentError.badArgument("A collection set holds collections, not photos.") }
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let id = try lib.create(name, kind: kind, in: try parentSet(lib, a), photos: pics)
                    return (lib[id]!, lib)
                }
                return ToolOutput(json(c, lib))
            case "add", "remove":
                let pics = try photos(a)
                guard !pics.isEmpty else { throw AgentError.badArgument("Name the photos to \(action).") }
                let (n, c, lib) = try s.update { lib -> (Int, PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a)
                    let n = action == "add" ? try lib.add(pics, to: c.id) : try lib.remove(pics, from: c.id)
                    return (n, lib[c.id]!, lib)
                }
                var o = json(c, lib).object ?? [:]
                o[action == "add" ? "added" : "removed"] = .number(Double(n))
                return ToolOutput(.object(o))
            case "rename":
                guard let to = try a.optString("to") else { throw AgentError.badArgument("Give the new name with --to.") }
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a); try lib.rename(c.id, to: to); return (lib[c.id]!, lib)
                }
                return ToolOutput(json(c, lib))
            case "duplicate":
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let id = try lib.duplicate(try find(lib, a).id); return (lib[id]!, lib)
                }
                return ToolOutput(json(c, lib))
            case "move":
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a); try lib.move(c.id, into: try parentSet(lib, a)); return (lib[c.id]!, lib)
                }
                return ToolOutput(json(c, lib))
            case "delete":
                let (name, gone) = try s.update { lib -> (String, Int) in
                    let c = try find(lib, a)
                    let n = 1 + lib.descendants(of: c.id).count, path = lib.path(of: c.id)
                    lib.delete(c.id)
                    return (path, n)
                }
                return ToolOutput(["deleted": .string(name), "count": .number(Double(gone))])
            case "set-target", "target":
                let n = try a.optString("name") ?? "quick"
                let lib = try s.update { lib -> CollectionLibrary in
                    if ["quick", "quick collection", "none", ""].contains(n.lowercased()) { try lib.setTarget(nil) } else { try lib.setTarget(try find(lib, a).id) }
                    return lib
                }
                return ToolOutput(["target": .string(lib.targetCollection.map { lib.path(of: $0.id) } ?? "Quick Collection")])
            case "show":
                let lib = s.load()
                let c = try find(lib, a)
                guard c.kind == .collection else {
                    if c.kind == .smart { throw AgentError.badArgument("“\(c.name)” is a smart collection: use smart-collection show.") }
                    return ToolOutput(["name": .string(c.name), "collections": .array(lib.children(of: c.id).map { json($0, lib) })])
                }
                let items = SmartCatalog.items(of: c)
                var o = json(c, lib).object ?? [:]
                o["photos"] = .array(items.map { .string($0.id.path) })
                o["missing"] = .number(Double(c.photos.count - items.count))
                let stacks = StackLayout.members(c.photos.map { ($0, c.stacks[$0]) })
                if !stacks.isEmpty { o["stacks"] = .array(stacks.map { .object(["photos": .array($0.ids.map { .string($0) }), "collapsed": .bool($0.collapsed)]) }) }
                return ToolOutput(.object(o))
            case "locate":
                guard let to = try a.optString("to") else { throw AgentError.badArgument("Say where the photos are now with --to: a missing photo's file, or a folder to look in.") }
                let place = Operations.path(to)
                guard FileManager.default.fileExists(atPath: place.path) else { throw AgentError.notFound("There's nothing at \(place.path).") }
                let wanted = try a.strings("photos"), before = try find(s.load(), a).photos
                let (n, c, lib) = try s.update { lib -> (Int, PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a)
                    var n = 0
                    // the photo named, or each missing one until none is found there
                    for k in c.photos where CollectionLibrary.isMissing(k) {
                        let name = VirtualCopy.master(of: URL(fileURLWithPath: k)).lastPathComponent
                        guard lib[c.id]!.photos.contains(k), wanted.isEmpty || wanted.contains(k) || wanted.contains(name) else { continue }
                        var dir: ObjCBool = false
                        // a file stands for the photo of its name, or the one named
                        if FileManager.default.fileExists(atPath: place.path, isDirectory: &dir), !dir.boolValue, wanted.isEmpty, place.lastPathComponent != name { continue }
                        n += lib.locate(k, at: place)
                    }
                    return (n, lib[c.id]!, lib)
                }
                if n > 0 { try PublishTools.locate(before.filter { !c.photos.contains($0) }, at: place) }     // published folders have them too
                var o = json(c, lib).object ?? [:]
                o["found"] = .number(Double(n))
                return ToolOutput(.object(o))
            case "remove-missing":
                let (n, c, lib) = try s.update { lib -> (Int, PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a); let n = lib.removeMissing(from: c.id); return (n, lib[c.id]!, lib)
                }
                var o = json(c, lib).object ?? [:]
                o["removed"] = .number(Double(n))
                return ToolOutput(.object(o))
            default:
                throw AgentError.badArgument("The action is list, create, add, remove, rename, duplicate, move, delete, set-target, show, locate or remove-missing, not “\(action)”.")
            }
        }
    }

    // MARK: smart-collection

    static func rules(_ a: Arguments, base: SmartRuleGroup? = nil) throws -> SmartRuleGroup? {
        let match = try a.optString("match").map { m -> SmartMatch in
            guard let v = SmartMatch(rawValue: m.lowercased()) else { throw AgentError.badArgument("Match is all, any or none, not “\(m)”.") }
            return v
        }
        var g: SmartRuleGroup?
        if a.has("rules_json") {
            let raw = a.raw["rules_json"]!
            let text = raw.string ?? raw.serialized()
            do { g = try JSONDecoder().decode(SmartRuleGroup.self, from: Data(text.utf8)) } catch {
                throw AgentError.badArgument("The rules JSON doesn't read: \(error.localizedDescription)")
            }
        } else if let r = try a.optString("rules") {
            do { g = try SmartRuleSyntax.parse(r, match: match ?? base?.match ?? .all) } catch { throw AgentError.badArgument(error.localizedDescription) }
        }
        if g == nil, let match, var b = base { b.match = match; g = b }
        if let match { g?.match = match }
        return g
    }

    static func smart(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        let s = store
        return try wrap {
            switch action {
            case "list":
                let lib = s.load()
                return ToolOutput(["smartCollections": .array(lib.rows().filter { $0.collection.kind == .smart }.map { json($0.collection, lib) })])
            case "create":
                guard let name = try a.optString("name") else { throw AgentError.badArgument("Name the new smart collection.") }
                guard let g = try rules(a) else { throw AgentError.badArgument("Give the rules with --rules (or --rules-json).") }
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let id = try lib.create(name, kind: .smart, in: try parentSet(lib, a), rules: g); return (lib[id]!, lib)
                }
                return try show(c, lib, a)
            case "edit":
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let c = try find(lib, a)
                    guard c.kind == .smart else { throw AgentError.badArgument("“\(c.name)” isn't a smart collection.") }
                    if let g = try rules(a, base: c.rules) { try lib.setRules(g, of: c.id) }
                    if let to = try a.optString("to") { try lib.rename(c.id, to: to) }
                    return (lib[c.id]!, lib)
                }
                return try show(c, lib, a)
            case "show":
                let lib = s.load()
                let c = try find(lib, a)
                guard c.kind == .smart else { throw AgentError.badArgument("“\(c.name)” isn't a smart collection (collection show lists a collection's photos).") }
                return try show(c, lib, a)
            case "export":
                let lib = s.load()
                let c = try find(lib, a)
                guard c.kind == .smart, let g = c.rules else { throw AgentError.badArgument("“\(c.name)” isn't a smart collection.") }
                guard let f = try a.optString("file") else { throw AgentError.badArgument("Give the file to write with --file.") }
                let url = URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
                try SafeFiles.checkOutput(url)
                if FileManager.default.fileExists(atPath: url.path), !(try a.bool("replace")) { throw AgentError.badArgument("\(url.path) already exists; choose another name, or pass replace.") }
                let text: String
                if url.pathExtension.lowercased() == "json" {
                    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    text = String(decoding: try enc.encode(["name": AnyEncodable(c.name), "rules": AnyEncodable(g)]), as: UTF8.self)
                } else {
                    text = LightroomSmartCollection.write(name: c.name, rules: g, id: c.id)
                }
                do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { throw AgentError.badArgument("Can't write \(url.path): \(error.localizedDescription)") }
                return ToolOutput(["file": .string(url.path), "name": .string(c.name), "format": .string(url.pathExtension.lowercased() == "json" ? "photon-json" : "lrsmcol")])
            case "import":
                guard let f = try a.optString("file") else { throw AgentError.badArgument("Give the file to read with --file.") }
                let url = URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw AgentError.notFound("Can't read \(url.path).") }
                let imported = try importSettings(text, fileName: url.deletingPathExtension().lastPathComponent)
                let name = try a.optString("name") ?? imported.name
                let (c, lib) = try s.update { lib -> (PhotoCollection, CollectionLibrary) in
                    let parent = try parentSet(lib, a)
                    var n = name, i = 2
                    while lib.collections.contains(where: { $0.parent == parent && $0.name.caseInsensitiveCompare(n) == .orderedSame }) { n = "\(name) \(i)"; i += 1 }
                    let id = try lib.create(n, kind: .smart, in: parent, rules: imported.rules)
                    return (lib[id]!, lib)
                }
                var o = json(c, lib).object ?? [:]
                o["skipped"] = .array(imported.skipped.map { .string($0) })
                return ToolOutput(.object(o))
            default:
                throw AgentError.badArgument("The action is list, create, edit, show, export or import, not “\(action)”.")
            }
        }
    }

    /// A .lrsmcol, or Photon's JSON ({name, rules} or the rules alone).
    static func importSettings(_ text: String, fileName: String) throws -> LightroomSmartCollection.Imported {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{"), let json = try? JSON.parse(t), json["s"] == nil {
            let rulesJSON = json["rules"]?.object != nil || json["rules"]?.array == nil ? (json["rules"] ?? json) : json
            if let g = try? JSONDecoder().decode(SmartRuleGroup.self, from: Data(rulesJSON.serialized().utf8)) {
                return .init(name: json["name"]?.string ?? fileName, rules: g, skipped: [])
            }
        }
        do { return try LightroomSmartCollection.read(text) } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    /// The smart collection with the photos that match it now.
    static func show(_ c: PhotoCollection, _ lib: CollectionLibrary, _ a: Arguments) throws -> ToolOutput {
        let g = c.rules ?? SmartRuleGroup()
        var folders = lib.catalogFolders
        if let f = try a.optString("folder") {
            let url = URL(fileURLWithPath: (f as NSString).expandingTildeInPath, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No folder \(url.path).") }
            folders = [url.path]
            // a folder looked in from the command line is one the library knows from now on
            try? store.update { $0.noteFolders([url]) }
        }
        let items = SmartCatalog.items(inFolders: folders)
        let facts = SmartCatalog.facts(items, needs: g.needs, membership: lib.membership)
        let matching = g.filter(facts, SmartContext(keywords: KeywordChains(KeywordStore().load())))
        var o = json(c, lib).object ?? [:]
        o["looked"] = .number(Double(items.count))
        o["count"] = .number(Double(matching.count))
        o["photos"] = .array(matching.map { .string($0.id.path) })
        o["folders"] = .array(folders.map { .string($0) })
        return ToolOutput(.object(o))
    }
}

/// Encodes a mix of values in one dictionary.
private struct AnyEncodable: Encodable {
    let encode: (Encoder) throws -> Void
    init<T: Encodable>(_ v: T) { encode = v.encode }
    func encode(to encoder: Encoder) throws { try encode(encoder) }
}
