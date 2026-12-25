import Foundation
import PhotonCore

/// Keywords, the Quick Collection and stacks from the command line and MCP (the app's ⌘K / ⇧⌘K,
/// B / ⌘B and ⌘G / ⇧⌘G / S), saved in each photo's sidecar like ratings.
///
///     photon-cli keywords a.jpg b.jpg "sunset, beach"           (add)
///     photon-cli keywords a.jpg "" --mode set                   (remove them all)
///     photon-cli quick-collection a.jpg b.jpg add
///     photon-cli stack a.jpg b.jpg c.jpg --top b.jpg            (group, collapsed)
///     photon-cli stack a.jpg --mode unstack
///     photon-cli stack a.jpg c.jpg --collection Best            (only that collection shows it)
///     photon-cli texts a.jpg --title "Harbour" --caption "Boats at dusk"
enum LibraryExtrasTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let photos = prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1).", ["items": ["type": "string"]])

    static let all: [Tool] = [
        Tool(name: "photon_keywords", command: "keywords",
             summary: "Adds keywords to photos (Lightroom's ⌘K), sets them (⇧⌘K), or removes some. Comma-separated; each is kept once. \"Places > Dubai\" puts Dubai inside Places in the Keyword List and gives the photos Dubai. Saved in the photo's sidecar; Find (--text in list) also matches them.",
             properties: ["photos": photos, "keywords": prop("string", "Comma-separated keywords."),
                          "mode": prop("string", "add (default), set or remove.", ["enum": ["add", "set", "remove"]])],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: keywords),
        Tool(name: "photon_quick_collection", command: "quick-collection",
             summary: "Puts photos in the folder's Quick Collection or takes them out (Lightroom's B).",
             properties: ["photos": photos, "action": prop("string", "add, remove or toggle.", ["enum": ["add", "remove", "toggle"]])],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: quick),
        Tool(name: "photon_stack", command: "stack",
             summary: "Lightroom's Photo ▸ Stacking: groups photos into a stack (⌘G; collapsed, the top photo standing for it), unstacks them (⇧⌘G), removes photos from their stack, splits it (the photos named become one of their own; one photo takes those below it along), moves a photo to the top (⇧S), up (⇧[) or down (⇧]) in its stack, or collapses/expands it (S). A collection has stacks of its own, which only it shows: name it with `collection`.",
             properties: ["photos": photos, "mode": prop("string", "group (default), unstack, remove, split, top, up, down, collapse or expand.", ["enum": .array(stackModes.map { .string($0.name) })]),
                          "top": prop("string", "group: the photo on top (default: the first)."),
                          "collection": prop("string", "Stack in this collection (its name, Set/Name path, or id) instead of the photos' folder.")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: stack),
        Tool(name: "photon_texts", command: "texts",
             summary: "Title, caption, copyright and creator of photos, as in Lightroom's Metadata panel. With none given, says what each photo has (Photon's own, else its file's). An empty text takes it away; reset goes back to what the photo's file says. Saved in the photo's sidecar and written into its exports (IPTC and XMP).",
             properties: ["photos": photos, "title": prop("string", "Title."), "caption": prop("string", "Caption."), "copyright": prop("string", "Copyright notice."),
                          "creator": prop("string", "Creator (the photographer)."), "reset": prop("boolean", "Back to the texts in the photo's own file."),
                          "preset": prop("string", "The panel's Preset: puts this metadata preset's texts and keywords on the photos (see photon_metadata_presets).")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: texts),
    ]

    static func texts(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        var new = PhotoTexts()
        for f in PhotoTexts.fields { new[keyPath: f.path] = try a.optString(f.name.lowercased()) }
        if let n = try a.optString("preset") {
            guard new.isEmpty, !(try a.bool("reset")) else { throw AgentError.badArgument("Give a preset, texts or reset: one of them.") }
            let p = try metadataPreset(n)
            _ = try used(p.keywords, apply(.metadataPreset(p), to: refs))
        } else if try a.bool("reset") {
            guard new.isEmpty else { throw AgentError.badArgument("Give texts or reset, not both.") }
            _ = try save(refs) { $0.texts = PhotoTexts() }
        } else if !new.isEmpty {
            _ = try save(refs) { m, ref in m.texts = new.over(m.texts).different(from: PhotoTexts.inFiles(ref.master)) }
        }
        return ToolOutput(["count": .number(Double(refs.count)), "photos": .array(refs.map { ref in
            let own = RatingTools.current(ref).0.texts, t = own.over(PhotoTexts.inFiles(ref.master))
            var o: [String: JSON] = ["photo": .string(ref.id.path), "setInPhoton": .array(PhotoTexts.fields.filter { own[keyPath: $0.path] != nil }.map { .string($0.name.lowercased()) })]
            for f in PhotoTexts.fields { o[f.name.lowercased()] = .string(t[keyPath: f.path] ?? "") }
            return .object(o)
        })])
    }

    /// A metadata preset by name, its keywords as the Keyword List has them.
    static func metadataPreset(_ name: String) throws -> MetadataPreset {
        guard var p = MetadataPresetStore().named(name) else { throw AgentError.notFound("There's no metadata preset “\(name)” (photon_metadata_presets lists them).") }
        if !p.keywords.isEmpty { let k = p.keywords.joined(separator: ", "); p.keywords = try KeywordStore().update { $0.take(k) } }
        return p
    }

    static func keywords(_ a: Arguments) throws -> ToolOutput {
        let (refs, value) = try RatingTools.targets(a, key: "keywords") { _ in true }
        let mode = try a.optString("mode")?.lowercased() ?? "add"
        // typed as in the app: "Places > Dubai" puts one inside another in the Keyword List
        let k = mode == "remove" ? LibraryMetadata.parseKeywords(value) : try KeywordStore().update { $0.take(value) }
        switch mode {
        case "add":
            guard !k.isEmpty else { throw AgentError.badArgument("Give the keywords to add, comma-separated.") }
            return try used(k, apply(.addKeywords(k), to: refs))
        case "set": return try used(k, apply(.setKeywords(k), to: refs))
        case "remove":
            let gone = Set(k.map { $0.lowercased() })
            return try save(refs) { $0.keywords.removeAll { gone.contains($0.lowercased()) } }
        default: throw AgentError.badArgument("The mode is add, set or remove, not “\(mode)”.")
        }
    }

    /// The keywords go first in the Recent Keywords set, as in the app.
    private static func used(_ k: [String], _ out: ToolOutput) throws -> ToolOutput {
        try KeywordSetStore().update { $0.used(k) }
        return out
    }

    static func quick(_ a: Arguments) throws -> ToolOutput {
        let (refs, value) = try RatingTools.targets(a, key: "action") { ["add", "remove", "toggle"].contains($0.lowercased()) }
        switch value.lowercased() {
        case "add": return try save(refs) { $0.quick = true }
        case "remove": return try save(refs) { $0.quick = false }
        case "toggle": return try apply(.toggleQuickCollection, to: refs)
        default: throw AgentError.badArgument("The action is add, remove or toggle, not “\(value)”.")
        }
    }

    private static let stackModes: [(name: String, edit: StackEdit)] = [
        ("group", .group), ("unstack", .unstack), ("remove", .remove), ("split", .split), ("top", .moveToTop), ("up", .moveUp), ("down", .moveDown),
        ("collapse", .collapse), ("expand", .expand)]

    /// Photo ▸ Stacking, on the photos of a folder (kept with each) or of a collection (kept with it).
    static func stack(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        let mode = try a.optString("mode")?.lowercased() ?? "group"
        guard let edit = stackModes.first(where: { $0.name == mode })?.edit else {
            throw AgentError.badArgument("The mode is \(stackModes.dropLast().map(\.name).joined(separator: ", ")) or expand, not “\(mode)”.")
        }
        if edit == .group, Set(refs.map(\.id)).count < 2 { throw AgentError.badArgument("A stack needs two or more photos.") }
        if [.moveToTop, .moveUp, .moveDown].contains(edit), refs.count > 1 { throw AgentError.badArgument("Move one photo at a time in its stack.") }
        let top = try a.optString("top").map(PhotoRef.resolve)?.id ?? refs[0].id
        guard refs.contains(where: { $0.id == top }) else { throw AgentError.badArgument("The top photo must be one of the photos.") }
        /// What to change, or why there's nothing.
        func changes<ID: Hashable>(_ chosen: [ID], _ top: ID, _ items: [(id: ID, stack: PhotoStack?)]) throws -> [(id: ID, stack: PhotoStack?)] {
            let out = StackLayout.changes(edit, selected: Set(chosen), active: top, in: items)
            guard out.isEmpty else { return out }
            let at = StackLayout.positions(items)
            guard chosen.contains(where: { at[$0] != nil }) else { throw AgentError.badArgument("Those photos aren't in a stack.") }
            if edit.folds { return [] }
            throw AgentError.badArgument(edit == .split ? "A stack splits at the photos below its top one: name one or more of those, not all of it."
                                         : "The photo is already at the \(edit == .moveDown ? "bottom" : "top") of its stack.")
        }
        if let name = try a.optString("collection"), !name.isEmpty {
            let list = try CollectionTools.store.update { lib -> [(id: String, stack: PhotoStack?)] in
                guard let c = lib.find(name) else { throw AgentError.notFound("No collection “\(name)”.") }
                let keys = refs.map { CollectionLibrary.key($0.id) }
                if c.kind == .collection, let i = keys.firstIndex(where: { !c.photos.contains($0) }) {
                    throw AgentError.badArgument("\(refs[i].id.lastPathComponent) isn't in “\(c.name)”.")
                }
                let list = try changes(keys, CollectionLibrary.key(top), c.photos.map { ($0, c.stacks[$0]) })
                try lib.setStacks(list.map { (URL(fileURLWithPath: $0.id), $0.stack) }, in: c.id)          // (says so when it can't have any)
                return list
            }
            return ToolOutput(["count": .number(Double(list.count)), "collection": .string(name), "photos": .array(list.map { p in
                var o: [String: JSON] = ["photo": .string(p.id)]
                if let s = p.stack { o["stack"] = json(s) }
                return .object(o)
            })])
        }
        // the photos of their folders, whose stacks they may be in
        var items: [PhotoRef] = refs, have = Set(refs.map(\.id))
        for f in Set(refs.map { $0.master.deletingLastPathComponent() }).sorted(by: { $0.path < $1.path }) {
            for item in (try? PhotoScanner.scan(f, virtualCopies: true)) ?? [] where have.insert(item.id).inserted { items.append(PhotoRef(item: item, requested: item.id)) }
        }
        let order = PhotoScanner.inOrder(items.map(\.item)).map(\.id), by = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let list = try changes(refs.map(\.id), top, order.map { ($0, LibraryMetadataXMP.shown(for: $0).stack) })
        let new = Dictionary(list.map { ($0.id, $0.stack) }, uniquingKeysWith: { a, _ in a })
        return try save(list.compactMap { by[$0.id] }) { m, ref in m.stack = new[ref.id] ?? nil }
    }

    static func json(_ s: PhotoStack) -> JSON {
        var o: [String: JSON] = ["id": .string(s.id), "top": .bool(s.top), "collapsed": .bool(s.collapsed)]
        if let p = s.place { o["position"] = .number(Double(p + 1)) }
        return .object(o)
    }

    /// A library change on all the photos at once (toggles look at all of them, as in the app).
    static func apply(_ edit: LibraryEdit, to refs: [PhotoRef]) throws -> ToolOutput {
        let after = edit.apply(toAll: refs.map { RatingTools.current($0).0 })
        let byID = Dictionary(zip(refs.map(\.id), after), uniquingKeysWith: { $1 })
        return try save(refs) { m, ref in if let n = byID[ref.id] { m = n } }
    }

    /// Rating, flag and label as `rate` reports them, plus keywords, Quick Collection and stack.
    static func json(_ m: LibraryMetadata) -> [String: JSON] {
        var o = RatingTools.metadataJSON(m)
        o["keywords"] = .array(m.keywords.map { .string($0) })
        o["quickCollection"] = .bool(m.quick)
        for f in PhotoTexts.fields { if let t = m.texts[keyPath: f.path] { o[f.name.lowercased()] = .string(t) } }
        if let s = m.stack { o["stack"] = json(s) }
        return o
    }

    /// Changes each photo's metadata and saves it the way the app does.
    static func save(_ refs: [PhotoRef], _ body: (inout LibraryMetadata) -> Void) throws -> ToolOutput {
        try save(refs) { m, _ in body(&m) }
    }

    static func save(_ refs: [PhotoRef], _ body: (inout LibraryMetadata, PhotoRef) -> Void) throws -> ToolOutput {
        var out: [JSON] = []
        for ref in refs { try FileLock.hold(Sidecar.url(for: ref.id)) {
            var m = RatingTools.current(ref).0
            body(&m, ref)
            try Sidecar.saveMetadata(m.isEmpty ? nil : m, for: ref.id)
            var o = json(m)
            o["photo"] = .string(ref.id.path)
            out.append(.object(o))
        } }
        return ToolOutput(["count": .number(Double(out.count)), "photos": .array(out)])
    }
}
