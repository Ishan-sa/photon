import Foundation
import PhotonCore

/// Lightroom's library metadata from the command line and MCP: star ratings, pick flags and colour
/// labels (saved in each photo's sidecar, as the app does), and `list` with the Library Filter.
///
///     photon-cli rate a.jpg b.jpg 4
///     photon-cli flag a.jpg pick
///     photon-cli label a.jpg.copy-1 red
///     photon-cli list ~/Shoot --rating '>=3' --flag pick --label red
enum RatingTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let photos = prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1). On the command line the value comes last: rate a.jpg b.jpg 4.", ["items": ["type": "string"]])
    private static let note = " Saved in the photo's .photon.json sidecar beside its edits (never in presets or copied settings); a RAW whose .xmp sidecar already exists gets xmp:Rating and xmp:Label there too, for Lightroom and Bridge. Photos with no Photon metadata show the rating and label their XMP has."

    static let all: [Tool] = [
        Tool(name: "photon_rate", command: "rate",
             summary: "Sets the star rating (0 = none, 1–5) of photos, like Lightroom's 0–5 keys." + note,
             properties: ["photos": photos, "rating": prop(["integer", "string"], "0–5.")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: rate),
        Tool(name: "photon_flag", command: "flag",
             summary: "Sets the pick flag of photos: pick, reject or none (Lightroom's P, X, U)." + note,
             properties: ["photos": photos, "flag": prop("string", "pick, reject or none.", ["enum": ["pick", "reject", "none"]])],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: flag),
        Tool(name: "photon_label", command: "label",
             summary: "Sets the colour label of photos: red, yellow, green, blue, purple or none (Lightroom's 6–9)." + note,
             properties: ["photos": photos, "label": prop("string", "red, yellow, green, blue, purple or none.", ["enum": .array(ColorLabel.allCases.map { .string($0.rawValue) })])],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: label),
    ]

    /// The Library Filter options `list` (list_photos) takes.
    static let listFilters: [String: JSON] = [
        "rating": prop("string", "Rating filter: >=3, <=2, =5 (=0: unrated); a bare number means at least."),
        "flag": prop(["array", "string"], "Only these flags: pick, none (unflagged), reject; several are any of them (pick,none).", ["items": ["type": "string"]]),
        "label": prop(["array", "string"], "Only these colour labels: red, yellow, green, blue, purple, none (no label); several are any of them.", ["items": ["type": "string"]]),
        "kind": prop(["array", "string"], "Only these kinds: raw, jpeg (JPEG and other non-RAW files), virtualCopy.", ["items": ["type": "string"]]),
        "text": prop("string", "Only photos whose file name contains this."),
    ]

    // MARK: Setting

    static func rate(_ a: Arguments) throws -> ToolOutput {
        let (refs, value) = try targets(a, key: "rating") { Int($0).map { (0...5).contains($0) } ?? false }
        guard let n = Int(value), (0...5).contains(n) else { throw AgentError.badArgument("The rating is 0–5 (0 removes it), not “\(value)”.") }
        return try apply(.rating(n), to: refs)
    }

    static func flag(_ a: Arguments) throws -> ToolOutput {
        let (refs, value) = try targets(a, key: "flag") { PhotoFlag(rawValue: $0.lowercased()) != nil || $0.lowercased() == "unflag" }
        let v = value.lowercased()
        guard let f = v == "unflag" ? PhotoFlag.none : PhotoFlag(rawValue: v) else {
            throw AgentError.badArgument("The flag is pick, reject or none, not “\(value)”.")
        }
        return try apply(.flag(f), to: refs)
    }

    static func label(_ a: Arguments) throws -> ToolOutput {
        let (refs, value) = try targets(a, key: "label") { ColorLabel(rawValue: $0.lowercased()) != nil }
        guard let l = ColorLabel(rawValue: value.lowercased()) else {
            throw AgentError.badArgument("The label is red, yellow, green, blue, purple or none, not “\(value)”.")
        }
        return try apply(.label(l), to: refs)
    }

    /// The photos and the value: `key` when given, else the last of `photos` when it looks like one
    /// (and isn't a file), as the command line puts it.
    static func targets(_ a: Arguments, key: String, isValue: (String) -> Bool) throws -> ([PhotoRef], String) {
        var list = try a.strings("photos")
        var value = try a.optString(key)
        if value == nil, let last = list.last, isValue(last), !FileManager.default.fileExists(atPath: (last as NSString).expandingTildeInPath) {
            value = last
            list.removeLast()
        }
        guard let value else { throw AgentError.badArgument("Give the \(key) after the photos, or as “\(key)”.") }
        guard !list.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        return (try list.map(PhotoRef.resolve), value)
    }

    /// Photon's metadata for a photo, else what its XMP says.
    static func current(_ ref: PhotoRef) -> (LibraryMetadata, source: String?) {
        if let m = Sidecar.metadata(for: ref.id) { return (m, "photon") }
        if !ref.item.isVirtualCopy, let m = LibraryMetadataXMP.read(ref.master, companion: ref.item.companion) { return (m, "xmp") }
        return (LibraryMetadata(), nil)
    }

    static func apply(_ edit: LibraryEdit, to refs: [PhotoRef]) throws -> ToolOutput {
        var out: [JSON] = []
        for ref in refs { try FileLock.hold(Sidecar.url(for: ref.id)) {        // read, change and save in one go
            let (before, source) = current(ref)
            let m = edit.apply(to: before)
            var o = metadataJSON(m)
            o["photo"] = .string(ref.id.path)
            if let n = ref.note { o["note"] = .string(n) }
            var behind: LibraryMetadata?
            if !ref.item.isVirtualCopy {
                if (try? LibraryMetadataXMP.write(m, toSidecarOf: ref.master)) == true, let x = LibraryMetadataXMP.sidecar(for: ref.master) {
                    o["xmp"] = .string(x.path)
                }
                behind = source == nil ? nil : LibraryMetadataXMP.read(ref.master, companion: ref.item.companion)
            }
            // back to nothing with nothing in the XMP: the metadata object goes; else it's kept, so
            // a rating cleared here stays cleared over the XMP's
            let keep: LibraryMetadata? = m.isEmpty && (behind?.isEmpty ?? true) ? nil : m
            try Sidecar.saveMetadata(keep, for: ref.id)
            out.append(.object(o))
        } }
        return ToolOutput(["count": .number(Double(out.count)), "photos": .array(out)])
    }

    static func metadataJSON(_ m: LibraryMetadata) -> [String: JSON] {
        ["rating": .number(Double(m.rating)), "flag": .string(m.flag.rawValue), "label": .string(m.label.rawValue)]
    }

    // MARK: Listing

    /// list_photos with the Library Filter: each photo with its rating, flag and label.
    static func list(_ a: Arguments) throws -> ToolOutput {
        let base = try Operations.list(a)
        let filter = try libraryFilter(a)
        let chains = filter.text.isEmpty ? KeywordChains() : KeywordChains(KeywordStore().load())
        var shown: [JSON] = []
        let all = base.json["photos"]?.array ?? []
        for p in all {
            guard case .object(var o) = p, let path = o["path"]?.string else { continue }
            let master = VirtualCopy.master(of: URL(fileURLWithPath: path))
            let companion = o["companion"]?.string.map { URL(fileURLWithPath: $0) }
            let copy = o["copy"]?.number.map { Int($0) }
            let item = PhotoItem(master: master, companion: companion, copyIndex: copy)
            var m = LibraryMetadata(), source: String?
            if let own = Sidecar.metadata(for: item.id) { m = own; source = "photon" }
            else if copy == nil, let x = LibraryMetadataXMP.read(master, companion: companion) { m = x; source = "xmp" }
            guard filter.matches(item, m, keywords: chains) else { continue }
            o.merge(metadataJSON(m)) { _, new in new }
            if let source { o["metadataFrom"] = .string(source) }
            shown.append(.object(o))
        }
        var result: [String: JSON] = ["folder": base.json["folder"] ?? .null, "count": .number(Double(shown.count)), "photos": .array(shown)]
        if filter.hasCriteria {
            result["total"] = .number(Double(all.count))
            result["filter"] = .string(filter.summary)
        }
        return ToolOutput(.object(result))
    }

    static func libraryFilter(_ a: Arguments) throws -> LibraryFilter {
        var f = LibraryFilter()
        func split(_ k: String) throws -> [String] {
            try a.strings(k).flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        }
        if let r = try a.optString("rating") {
            guard let (op, n) = LibraryFilter.parseRating(r) else { throw AgentError.badArgument("“rating” is like >=3, <=2 or =5 (0–5), not “\(r)”.") }
            f.ratingOperator = op; f.rating = n
        }
        for s in try split("flag") {
            guard let v = s == "unflagged" ? PhotoFlag.none : PhotoFlag(rawValue: s) else { throw AgentError.badArgument("“flag” is pick, none or reject, not “\(s)”.") }
            f.flags.insert(v)
        }
        for s in try split("label") {
            guard let v = ColorLabel(rawValue: s) else { throw AgentError.badArgument("“label” is red, yellow, green, blue, purple or none, not “\(s)”.") }
            f.labels.insert(v)
        }
        for s in try split("kind") {
            guard let v = PhotoKind.allCases.first(where: { $0.rawValue.lowercased() == s.replacingOccurrences(of: "-", with: "") || ($0 == .virtualCopy && s == "copy") }) else {
                throw AgentError.badArgument("“kind” is raw, jpeg or virtualCopy, not “\(s)”.")
            }
            f.kinds.insert(v)
        }
        f.text = try a.optString("text") ?? ""
        return f
    }
}
