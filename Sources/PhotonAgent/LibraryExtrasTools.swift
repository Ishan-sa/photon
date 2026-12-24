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
             summary: "Groups photos into a stack (Lightroom's ⌘G; collapsed, the top photo standing for it), unstacks them (⇧⌘G) or collapses/expands their stack (S).",
             properties: ["photos": photos, "mode": prop("string", "group (default), unstack, collapse or expand.", ["enum": ["group", "unstack", "collapse", "expand"]]),
                          "top": prop("string", "group: the photo on top (default: the first).")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: stack),
        Tool(name: "photon_texts", command: "texts",
             summary: "Title, caption, copyright and creator of photos, as in Lightroom's Metadata panel. With none given, says what each photo has (Photon's own, else its file's). An empty text takes it away; reset goes back to what the photo's file says. Saved in the photo's sidecar and written into its exports (IPTC and XMP).",
             properties: ["photos": photos, "title": prop("string", "Title."), "caption": prop("string", "Caption."), "copyright": prop("string", "Copyright notice."),
                          "creator": prop("string", "Creator (the photographer)."), "reset": prop("boolean", "Back to the texts in the photo's own file.")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: texts),
    ]

    static func texts(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        var new = PhotoTexts()
        for f in PhotoTexts.fields { new[keyPath: f.path] = try a.optString(f.name.lowercased()) }
        if try a.bool("reset") {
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

    static func stack(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        let mode = try a.optString("mode")?.lowercased() ?? "group"
        switch mode {
        case "group":
            guard refs.count > 1 else { throw AgentError.badArgument("A stack needs two or more photos.") }
            let id = UUID().uuidString
            let topRef = try a.optString("top").map(PhotoRef.resolve)
            let top = topRef?.id ?? refs[0].id
            guard refs.contains(where: { $0.id == top }) else { throw AgentError.badArgument("The top photo must be one of the photos.") }
            return try save(refs) { m, ref in m.stack = PhotoStack(id: id, top: ref.id == top, collapsed: true) }
        case "unstack", "collapse", "expand":
            // every member of the named photos' stacks, in their folders
            let ids = Set(refs.compactMap { RatingTools.current($0).0.stack?.id })
            guard !ids.isEmpty else { throw AgentError.badArgument("Those photos aren't in a stack.") }
            var members: [PhotoRef] = []
            let folders = Set(refs.map { $0.master.deletingLastPathComponent() })
            for f in folders {
                for item in (try? PhotoScanner.scan(f, virtualCopies: true)) ?? [] {
                    guard let r = try? PhotoRef.resolve(item.id.path), let s = RatingTools.current(r).0.stack, ids.contains(s.id) else { continue }
                    members.append(r)
                }
            }
            return try save(members) { m, _ in
                if mode == "unstack" { m.stack = nil } else { m.stack?.collapsed = mode == "collapse" }
            }
        default: throw AgentError.badArgument("The mode is group, unstack, collapse or expand, not “\(mode)”.")
        }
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
        if let s = m.stack { o["stack"] = .object(["id": .string(s.id), "top": .bool(s.top), "collapsed": .bool(s.collapsed)]) }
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
