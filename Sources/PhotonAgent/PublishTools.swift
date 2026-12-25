import Foundation
import PhotonCore

/// Lightroom's Publish Services from the command line and MCP: the same ones as the app's panel.
///
///     photon-cli publish add-service Website --out ~/Sites/listings --preset "Website (1920 px)"
///     photon-cli publish create "12 Maple St" ~/shoot --service Website     (a published folder, with its photos)
///     photon-cli publish status                                             (what's new, changed or to be removed)
///     photon-cli publish run [ "12 Maple St" ]                              (all of them, or one)
enum PublishTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "status", "run", "add-service", "edit-service", "remove-service", "create", "edit", "add", "remove", "rename", "move", "delete", "mark", "locate", "remove-missing"]

    /// Export's settings, without the ones about where and what (existing files are never replaced here).
    private static let settings: [String: JSON] = {
        var o = ExportArguments.photos.merging(ExportArguments.common) { x, _ in x }.merging(ExportArguments.watermark) { x, _ in x }
        o["existing"] = nil
        return o
    }()

    static let all: [Tool] = [
        Tool(name: "photon_publish", command: "publish",
             summary: "Lightroom's Publish Services (Hard Drive): a folder on disk kept the same as published folders put together in Photon. run exports only the photos that are new or were changed since they were published, keeps their file names, and moves the files of photos taken out to the Trash. Actions: list, status (new, modified, published, to remove), run (every published folder, or `name`; `again` republishes everything), add-service (`name`, `out`, and export's settings or a `preset`), edit-service, remove-service (its files stay on disk), create (a published folder, with photos; `kind` smart with `rules`, or set), edit (a smart folder's rules), add, remove, rename, move, delete (its files go to the Trash), mark (photos as `current`, or to republish), locate (photos moved in the Finder: `to` is one's file, or a folder to look in), remove-missing. Files Photon didn't publish are never replaced or removed.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "name": prop("string", "The published folder: its name, Set/Name path, or id. For the service actions: the service."),
                "photos": prop(["array", "string"], "create, add, remove, mark: photos, or folders of them.", ["items": ["type": "string"]]),
                "service": prop("string", "The service (not needed when there's one)."),
                "kind": prop("string", "create: folder (default), smart or set.", ["enum": ["folder", "smart", "set"]]),
                "rules": prop("string", "Smart folders: the rules in one line, as smart-collection has them: rating >= 4; keywords contains beach."),
                "match": prop("string", "Smart folders: match all (default), any or none.", ["enum": ["all", "any", "none"]]),
                "set": prop("string", "create, move: the published folder set it goes in."),
                "to": prop("string", "rename, edit-service: the new name. locate: where the missing photos are now."),
                "again": prop("boolean", "run: Republish, every photo."),
                "current": prop("boolean", "mark: true (default) marks photos as up to date, false to be published again."),
                "out": prop("string", "add-service, edit-service: the folder the published folders go in."),
                "preset": prop("string", "add-service, edit-service: start from this export preset's settings."),
                "format": prop("string", "jpeg (default), heic, avif, png or tiff."), "quality": prop("integer", "1–100 (default 90)."),
                "long_edge": prop("integer", "Resize so the longest side is this many pixels."),
                "watermark": prop("string", "PNG to place in the corner."), "strip_location": prop("boolean", "Remove GPS data."),
                "suffix": prop("string", "Added to file names."),
             ].merging(settings) { x, _ in x }, required: ["action"], positionals: ["action", "name", "photos"], aliases: [:], run: run),
    ]

    static var store: PublishStore { PublishStore() }

    /// The photos (their keys) are at `place` now, or in it; returns how many published folders' photos were found.
    @discardableResult static func locate(_ keys: [String], at place: URL) throws -> Int {
        var dir: ObjCBool = false
        let folder = FileManager.default.fileExists(atPath: place.path, isDirectory: &dir) && dir.boolValue
        return try store.update { lib in
            var n = 0
            for k in keys where lib.services.contains(where: { $0.folders.collections.contains { $0.photos.contains(k) } }) {
                // a file stands for the photo of its name
                if folder || VirtualCopy.master(of: URL(fileURLWithPath: k)).lastPathComponent == place.lastPathComponent { n += lib.locate(k, at: place) }
            }
            return n
        }
    }

    // MARK: Finding

    private static func service(_ lib: PublishLibrary, _ name: String?) throws -> PublishService {
        if let n = name, !n.isEmpty {
            guard let s = lib.find(n) else { throw AgentError.notFound("No publish service “\(n)”.") }
            return s
        }
        guard let s = lib.services.first else { throw AgentError.notFound("There's no publish service yet: publish add-service <name> --out <folder>.") }
        guard lib.services.count == 1 else { throw AgentError.badArgument("Name the service with service: \(lib.services.map(\.name).joined(separator: ", ")).") }
        return s
    }

    private static func folder(_ lib: PublishLibrary, _ a: Arguments) throws -> (PublishService, PhotoCollection) {
        guard let n = try a.optString("name"), !n.isEmpty else { throw AgentError.badArgument("Name the published folder.") }
        let named = try a.optString("service")
        let found = (try named.map { [try service(lib, $0)] } ?? lib.services).compactMap { s in s.folders.find(n).map { (s, $0) } }
        guard let one = found.first else { throw AgentError.notFound("No published folder “\(n)”.") }
        guard found.count == 1 else { throw AgentError.badArgument("“\(n)” is in several services: name one with service.") }
        return one
    }

    private static func parent(_ s: PublishService, _ a: Arguments) throws -> UUID? {
        guard let n = try a.optString("set"), !n.isEmpty else { return nil }
        guard let c = s.folders.find(n), c.kind == .set else { throw AgentError.notFound("No published folder set “\(n)”.") }
        return c.id
    }

    private static func photos(_ a: Arguments) throws -> [URL] {
        guard a.has("photos") else { return [] }
        var out: [URL] = []
        for p in try a.strings("photos") {
            let u = Operations.path(p)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue { out += try PhotoScanner.scan(u, virtualCopies: true).map(\.id) } else { out.append(try PhotoRef.resolve(p).id) }
        }
        return out
    }

    private static func options(_ a: Arguments, _ base: ExportOptions) throws -> ExportOptions {
        var o = base
        if let p = try a.optString("preset") { o = try ExportPresetTools.named([p])[0].options }
        if let f = try a.optString("format") {
            guard let v = ExportOptions.Format(rawValue: f == "jpg" ? "jpeg" : f), v != .pdf else { throw AgentError.badArgument("“format” is jpeg, heic, avif, png or tiff.") }
            o.format = v
        }
        if o.format.isLossy == false { o.maxKB = nil }
        try ExportArguments.apply(a, longEdge: "long_edge", to: &o)
        try ExportArguments.applyPhotos(a, to: &o)
        if let w = try ExportArguments.watermark(a) { o.watermark = w }
        if let v = try a.optString("suffix") {
            guard !v.contains("/"), !v.contains(":") else { throw AgentError.badArgument("“suffix” is added to file names, so it can't have / or : in it.") }
            o.suffix = v
        }
        if a.has("strip_location") { o.stripLocation = try a.bool("strip_location") }
        _ = try Exporter(options: o)                                    // a watermark that can't be used is said now
        return o
    }

    // MARK: Telling

    private static func json(_ c: PhotoCollection, _ s: PublishService, status: Bool) -> JSON {
        var o: [String: JSON] = ["id": .string(c.id.uuidString), "name": .string(s.folders.path(of: c.id)), "kind": .string(c.kind == .collection ? "folder" : c.kind.rawValue)]
        if c.kind == .smart { o["rules"] = .string(c.rules.map(SmartRuleSyntax.format) ?? "") }
        guard c.kind != .set else { return .object(o) }
        o["folder"] = .string(s.root.appendingPathComponent(s.places[c.id.uuidString] ?? s.place(c.id)).path)
        guard status else { return .object(o) }
        let t = Publisher.status(c.id, in: s)
        func names(_ l: [PhotoItem]) -> JSON { .array(l.map { .string($0.id.path) }) }
        o["new"] = names(t.new); o["modified"] = names(t.modified); o["published"] = .number(Double(t.published.count))
        o["to_remove"] = .array(t.removed.map { .string($0.name) })
        if !t.missing.isEmpty { o["missing"] = .array(t.missing.map { .string($0) }) }
        if !t.unread.isEmpty { o["unread"] = names(t.unread.map(\.photo)) }
        return .object(o)
    }

    private static func json(_ s: PublishService, status: Bool = false) -> JSON {
        ["id": .string(s.id.uuidString), "service": .string(s.name), "folder": .string(s.root.path), "folders": .array(s.folders.rows().map { json($0.collection, s, status: status) })]
    }

    private static func wrap<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as CollectionError { throw AgentError.badArgument(e.localizedDescription) } catch let e as PublishError { throw AgentError.badArgument(e.localizedDescription) }
    }

    // MARK: Doing

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        if action == "run" { return try await publish(a) }
        return try wrap { try change(action, a) }
    }

    private static func publish(_ a: Arguments) async throws -> ToolOutput {
        let lib = store.load(), again = a.has("again") ? try a.bool("again") : false
        var todo: [(PublishService, PhotoCollection)]
        if a.has("name") {
            let (s, c) = try folder(lib, a)
            todo = ([c] + s.folders.descendants(of: c.id)).map { (s, $0) }
        } else {
            let list = try a.optString("service").map { [try service(lib, $0)] } ?? lib.services
            if list.isEmpty { _ = try service(lib, nil) }
            todo = list.flatMap { s in s.folders.rows().map { (s, $0.collection) } }
        }
        todo = todo.filter { $0.1.kind != .set }
        var out: [JSON] = [], failed = 0
        for (s, c) in todo {
            var o: [String: JSON] = ["service": .string(s.name), "name": .string(s.folders.path(of: c.id))]
            do {
                let r = try await Publisher.publish(c.id, store: store, again: again, cancelled: { Task.isCancelled }, progress: Operations.exportProgress ?? { _, _ in })
                o["folder"] = .string(r.folder.path)
                o["added"] = .number(Double(r.added)); o["updated"] = .number(Double(r.updated)); o["removed"] = .number(Double(r.removed))
                if !r.failed.isEmpty { o["failed"] = .array(r.failed.map { ["name": .string($0.name), "error": .string($0.error ?? "")] }) }
                failed += r.failed.count
            } catch let e as PublishError {
                if todo.count == 1 { throw AgentError.badArgument(e.localizedDescription) }
                o["error"] = .string(e.localizedDescription); failed += 1                // the others still go
            }
            out.append(.object(o))
        }
        return ToolOutput(["published": .array(out), "failed": .number(Double(failed))])
    }

    private static func change(_ action: String, _ a: Arguments) throws -> ToolOutput {
        let named = try a.optString("name")
        func told(_ id: UUID, _ more: [String: JSON] = [:]) throws -> ToolOutput {
            guard let s = store.load().service(of: id), let c = s.folders[id] else { throw AgentError.notFound("It isn't there any more.") }
            return ToolOutput(.object((json(c, s, status: c.kind != .set).object ?? [:]).merging(more) { $1 }))
        }
        switch action {
        case "list", "status":
            let lib = store.load()
            if named != nil { let (s, c) = try folder(lib, a); return ToolOutput(json(c, s, status: action == "status")) }
            let list = try a.optString("service").map { [try service(lib, $0)] } ?? lib.services
            return ToolOutput(["services": .array(list.map { json($0, status: action == "status") })])
        case "add-service":
            guard let named else { throw AgentError.badArgument("Name the new service.") }
            guard let out = try a.optString("out").map(Operations.path) else { throw AgentError.badArgument("Say where it publishes to with out: a folder.") }
            let o = try options(a, ExportOptions())
            let id = try store.update { try $0.create(named, path: out, options: o) }
            return ToolOutput(json(store.load()[id]!))
        case "edit-service", "remove-service":
            let s = try service(store.load(), try named ?? a.optString("service"))
            if action == "remove-service" {
                try store.update { $0[s.id] = nil }
                return ToolOutput(["removed": .string(s.name), "folder": .string(s.root.path)])
            }
            let o = try options(a, s.options), out = try a.optString("out").map(Operations.path), to = try a.optString("to")
            try store.update { try $0.edit(s.id, name: to, path: out, options: o) }
            return ToolOutput(json(store.load()[s.id]!, status: true))
        case "create":
            guard let named else { throw AgentError.badArgument("Name the new published folder.") }
            let kind = try a.optString("kind") ?? "folder", pics = try photos(a), rules = try CollectionTools.rules(a)
            guard let k: CollectionKind = ["folder": .collection, "smart": .smart, "set": .set][kind] else { throw AgentError.badArgument("kind is folder, smart or set.") }
            if k != .collection, !pics.isEmpty { throw AgentError.badArgument("Only a published folder takes photos.") }
            if k == .smart, rules == nil { throw AgentError.badArgument("Give the smart folder's rules.") }
            if k != .smart, rules != nil { throw AgentError.badArgument("Rules are for kind smart.") }
            let service = try a.optString("service")
            let id = try store.update { lib -> UUID in
                let s = try Self.service(lib, service)
                return try lib[s.id]!.folders.create(named, kind: k, in: try parent(s, a), photos: pics, rules: rules)
            }
            // smart folders look through every folder the library knows: now these too
            if !pics.isEmpty { try CollectionStore().update { $0.noteFolders(of: pics) } }
            return try told(id)
        case "edit":
            let (s, c) = try folder(store.load(), a)
            guard c.kind == .smart, let r = try CollectionTools.rules(a, base: c.rules) else { throw AgentError.badArgument("edit changes a published smart folder's rules.") }
            try store.update { try $0[s.id]?.folders.setRules(r, of: c.id) }
            return try told(c.id)
        case "add", "remove":
            let (s, c) = try folder(store.load(), a), pics = try photos(a)
            guard !pics.isEmpty else { throw AgentError.badArgument("Name the photos to \(action).") }
            let n = try store.update { lib in try action == "add" ? lib[s.id]?.folders.add(pics, to: c.id) : lib[s.id]?.folders.remove(pics, from: c.id) } ?? 0
            return try told(c.id, [action == "add" ? "added" : "taken_out": .number(Double(n))])
        case "rename", "move":
            let (s, c) = try folder(store.load(), a), to = try a.optString("to")
            if action == "rename", to == nil { throw AgentError.badArgument("Give the new name with to.") }
            let into = try parent(s, a)
            try store.update { if action == "rename" { try $0[s.id]?.folders.rename(c.id, to: to!) } else { try $0[s.id]?.folders.move(c.id, into: into) } }
            return try told(c.id)
        case "delete":
            let (s, c) = try folder(store.load(), a)
            return ToolOutput(["deleted": .string(s.folders.path(of: c.id)), "files_to_trash": .number(Double(try Publisher.delete(c.id, store: store)))])
        case "mark":
            let (_, c) = try folder(store.load(), a), pics = try photos(a)
            guard !pics.isEmpty else { throw AgentError.badArgument("Name the photos to mark.") }
            let n = try Publisher.mark(pics, current: a.has("current") ? try a.bool("current") : true, in: c.id, store: store)
            return try told(c.id, ["marked": .number(Double(n))])
        case "locate":
            let (_, c) = try folder(store.load(), a)
            guard let place = try a.optString("to").map(Operations.path) else { throw AgentError.badArgument("Say where the photos are now with to: a missing photo's file, or a folder to look in.") }
            guard FileManager.default.fileExists(atPath: place.path) else { throw AgentError.notFound("There's nothing at \(place.path).") }
            let n = try locate(c.photos.filter(CollectionLibrary.isMissing), at: place)
            return try told(c.id, ["found": .number(Double(n))])
        case "remove-missing":
            let (s, c) = try folder(store.load(), a)
            let n = try store.update { $0[s.id]?.folders.removeMissing(from: c.id) } ?? 0
            return try told(c.id, ["taken_out": .number(Double(n))])
        default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }
    }
}
