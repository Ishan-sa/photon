import Foundation
import PhotonCore

/// File ▸ Import from Lightroom Catalog… from the command line and MCP.
///
///     photon-cli lightroom-catalog list
///     photon-cli lightroom-catalog inspect ~/Pictures/Lightroom/Catalog.lrcat
///     photon-cli lightroom-catalog import Catalog.lrcat                         (collections and keywords only)
///     photon-cli lightroom-catalog import Catalog.lrcat --write-sidecars --moved "/Volumes/Old/Shoots=/Volumes/New/Shoots"
enum LightroomCatalogTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// What can be brought over, and what turns it off or on.
    private static let parts: [(name: String, path: WritableKeyPath<LightroomImportOptions, Bool>, about: String)] = [
        ("folders", \.folders, "the catalog's folders, so that smart collections look in them"),
        ("collections", \.collections, "collections and collection sets"),
        ("smart_collections", \.smartCollections, "smart collections"),
        ("publish_services", \.publishServices, "publish services: a Hard Drive one as Photon's own with its folder, settings and what's published; others as collections"),
        ("keywords", \.keywords, "the Keyword List with its nesting and synonyms"),
        ("marks", \.marks, "stars, flags, colour labels, keywords, titles, captions, copyright, locations (needs write_sidecars)"),
        ("develop", \.develop, "develop settings (needs write_sidecars)"),
        ("virtual_copies", \.virtualCopies, "virtual copies (needs write_sidecars)"),
        ("snapshots", \.snapshots, "snapshots (needs write_sidecars)"),
        ("stacks", \.stacks, "stacks (needs write_sidecars)"),
    ]

    static let all: [Tool] = [
        Tool(name: "photon_lightroom_catalog", command: "lightroom-catalog",
             summary: "Brings a Lightroom Classic catalog (.lrcat) into Photon. Actions: list (the catalogs on this Mac), inspect (a dry run: what would come over, which folders or drives are missing, and what won't come over, by name with counts; writes nothing), import. The catalog is read from a private copy and never changed; nor are the photos. Photon keeps edits, stars, titles, virtual copies, snapshots and stacks in a small .photon.json file beside each photo, so those come over only with write_sidecars: without it an import brings folders, collections, smart collections and the Keyword List into Photon's library and writes nothing into the photo folders. Importing again adds what's new and keeps whatever was changed or deleted in Photon. Photos on a drive that isn't connected are listed and come over the next time, or from where they are now with moved.",
             properties: [
                "action": prop("string", "list, inspect or import.", ["enum": ["list", "inspect", "import"]]),
                "catalog": prop("string", "The .lrcat file (default: the one Lightroom opened last)."),
                "write_sidecars": prop("boolean", "Yes to a .photon.json file beside each photo that has edits or marks (default: no). With inspect: count what that would write."),
                "moved": prop(["array", "string"], "Folders that are somewhere else now, each as \"catalog's path=path now\".", ["items": ["type": "string"]]),
                "only": prop(["array", "string"], "Only these parts: \(parts.map { "\($0.name) (\($0.about))" }.joined(separator: ", ")).", ["items": ["type": "string"]]),
                "without": prop(["array", "string"], "Everything but these parts.", ["items": ["type": "string"]]),
                "starting_settings": prop("boolean", "Also give photos nobody edited Lightroom's starting sharpening and noise reduction (default: they start as Photon's do)."),
                "dry_run": prop("boolean", "import: only say what would happen, as inspect does; nothing is written."),
             ],
             required: ["action"], positionals: ["action", "catalog"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        switch try a.string("action") {
        case "list": return list()
        case "inspect": return try bring(a, dryRun: true)
        case "import": return try bring(a, dryRun: a.bool("dry_run"))
        case let other: throw AgentError.badArgument("The action is list, inspect or import, not “\(other)”.")
        }
    }

    private static func list() -> ToolOutput {
        let found = LightroomCatalogFinder.find()
        return ToolOutput(["count": .number(Double(found.count)), "catalogs": .array(found.map { f in
            var o: [String: JSON] = ["path": .string(f.url.path), "lastOpened": .bool(f.isLast)]
            if let s = f.size { o["bytes"] = .number(Double(s)) }
            if let m = f.modified { o["modified"] = .string(ISO8601DateFormatter().string(from: m)) }
            return .object(o)
        })])
    }

    private static func options(_ a: Arguments) throws -> LightroomImportOptions {
        var o = LightroomImportOptions()
        o.writeSidecars = try a.bool("write_sidecars")
        o.startingSettings = try a.bool("starting_settings")
        func named(_ key: String) throws -> [WritableKeyPath<LightroomImportOptions, Bool>] {
            try a.strings(key).flatMap { $0.split(separator: ",") }.map { n in
                let n = n.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
                guard let p = parts.first(where: { $0.name == n }) else { throw AgentError.badArgument("There's no part “\(n)”. The parts are \(parts.map(\.name).joined(separator: ", ")).") }
                return p.path
            }
        }
        let only = try named("only"), without = try named("without")
        if !only.isEmpty { for p in parts { o[keyPath: p.path] = only.contains(p.path) } }
        for p in without { o[keyPath: p] = false }
        for m in try a.strings("moved") {
            guard let i = m.firstIndex(of: "="), i != m.startIndex, m.index(after: i) != m.endIndex else { throw AgentError.badArgument("Give moved as \"catalog's path=path now\", not “\(m)”.") }
            let to = URL(fileURLWithPath: (String(m[m.index(after: i)...]) as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: to.path, isDirectory: &dir), dir.boolValue else { throw AgentError.notFound("There's no folder at \(to.path).") }
            o.moved[String(m[..<i])] = to
        }
        return o
    }

    private static func bring(_ a: Arguments, dryRun: Bool) throws -> ToolOutput {
        var o = try options(a)
        let url: URL
        if let p = try a.optString("catalog") { url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL } else {
            let found = LightroomCatalogFinder.find()
            guard let f = found.first(where: { $0.isLast && $0.isChecked }) ?? found.first(where: \.isChecked) else { throw AgentError.notFound("There's no Lightroom Classic catalog in the usual places. Name the .lrcat file.") }
            url = f.url
        }
        let catalog: LightroomCatalog
        do { catalog = try LightroomCatalog(url) } catch { throw AgentError.notFound(error.localizedDescription) }
        // a moved path may be a folder of the catalog, or one that several of them are in
        let given = o.moved
        o.moved = [:]
        for (path, to) in given.sorted(by: { $0.key.count > $1.key.count }) {
            let p = path.hasSuffix("/") ? String(path.dropLast()) : path
            let hit = catalog.roots.filter { r in let q = r.path.hasSuffix("/") ? String(r.path.dropLast()) : r.path; return q == p || q.hasPrefix(p + "/") }
            guard !hit.isEmpty else { throw AgentError.badArgument("The catalog has no folder “\(path)”. Its folders: \(catalog.roots.prefix(12).map(\.path).joined(separator: ", ")).") }
            for r in hit where o.moved[r.path] == nil {
                let q = r.path.hasSuffix("/") ? String(r.path.dropLast()) : r.path
                o.moved[r.path] = q == p ? to : to.appendingPathComponent(String(q.dropFirst(p.count + 1)), isDirectory: true)
            }
        }
        let r = try LightroomImporter(catalog, options: o).run(dryRun: dryRun)
        return ToolOutput(.object(describe(r, catalog: catalog, options: o)))
    }

    static func describe(_ r: LightroomImportReport, catalog: LightroomCatalog, options: LightroomImportOptions) -> [String: JSON] {
        func n(_ i: Int) -> JSON { .number(Double(i)) }
        func counts(_ l: [LightroomImportReport.Count]) -> JSON { .array(l.map { .object(["name": .string($0.name), "count": n($0.count)]) }) }
        var o: [String: JSON] = [
            "catalog": .string(catalog.url.path), "dryRun": .bool(r.tried),
            "inCatalog": .object(["photos": n(r.photos), "virtualCopies": n(r.virtualCopies), "folders": n(r.folders.count),
                                  "collections": n(catalog.collections.count), "keywords": n(catalog.keywords.count)]),
            "library": .object(["collections": n(r.collections), "collectionSets": n(r.sets), "smartCollections": n(r.smartCollections),
                                "photosInCollections": n(r.collectionPhotos), "publishServices": n(r.publishServices),
                                "publishedFolders": n(r.publishFolders), "alreadyPublished": n(r.publishedPhotos), "keywords": n(r.keywords)]),
            "missingPhotos": n(r.missingPhotos),
            "missingFolders": .array(r.missingFolders.map { f in
                var x: [String: JSON] = ["path": .string(f.path), "photos": n(f.photos)]
                if let d = f.offline { x["driveNotConnected"] = .string(d) }
                return .object(x)
            }),
            "notBroughtOver": counts(r.dropped), "approximate": counts(r.approximate),
        ]
        if options.writeSidecars {
            o["besidePhotos"] = .object(["files": n(r.sidecars), "folders": n(r.folderCount), "edited": n(r.edited), "marked": n(r.marked), "virtualCopies": n(r.copies),
                                         "snapshots": n(r.snapshots), "stacks": n(r.stacks), "unchanged": n(r.unchanged), "keptPhotonsEdit": n(r.kept)])
        } else {
            o["note"] = "Nothing goes beside the photos without write_sidecars: edits, stars, titles, virtual copies, snapshots and stacks stay in the catalog."
        }
        if r.failureCount > 0 { o["failed"] = .object(["count": n(r.failureCount), "first": .array(r.failures.map { .string($0) })]) }
        return o
    }
}
