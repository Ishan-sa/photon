import Foundation
import PhotonCore

/// Lightroom's Metadata ▸ Save Metadata to File and Read Metadata from File.
///
///     photon-cli save-xmp a.dng b.dng
///     photon-cli read-xmp a.dng
enum MetadataFileTools {
    private static let photos: JSON = .object(["type": ["array", "string"], "description": "Photos or clips (paths).", "items": ["type": "string"]])

    static let all: [Tool] = [
        Tool(name: "save_xmp", command: "save-xmp",
             summary: "Metadata ▸ Save Metadata to File: writes photos' rating, colour label, keywords, title, caption, creator, copyright, location, faces and develop settings into the .xmp beside each, as Lightroom and Camera Raw keep them (IMG_1.xmp for a RAW, IMG_1.JPG.xmp for any other file, which Lightroom itself doesn't read). Makes the .xmp when there is none and leaves everything else in one alone; the photo is never written to. What Lightroom has no place for, or Photon doesn't write (masks, healing, Point Color…), is named in `warnings`.",
             properties: ["photos": photos], required: ["photos"], positionals: ["photos"], aliases: ["photo": "photos"], run: save),
        Tool(name: "read_xmp", command: "read-xmp",
             summary: "Metadata ▸ Read Metadata from File: takes photos' rating, colour label, keywords, texts, location, faces and develop settings from the .xmp beside each, else from the photo itself, over what Photon has. The flag stays, and so do masks, healing and Point Color unless the file has some; a photo with no metadata is left as it is and gets a `problem`.",
             properties: ["photos": photos], required: ["photos"], positionals: ["photos"], aliases: ["photo": "photos"], run: read),
    ]

    /// Each photo in turn; one that can't be done doesn't stop the others. All of them failing is an error.
    private static func each(_ a: Arguments, _ body: (PhotoRef) throws -> [String: JSON]) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        var out: [JSON] = [], first: Error?, done = 0
        for ref in refs {
            var o: [String: JSON] = ["photo": .string(ref.id.path)]
            do { o.merge(try body(ref)) { _, new in new }; done += 1 } catch { first = first ?? error; o["problem"] = .string(error.localizedDescription) }
            out.append(.object(o))
        }
        if done == 0, let first { throw first is AgentError ? first : AgentError.badArgument(first.localizedDescription) }
        return ToolOutput(["count": .number(Double(done)), "photos": .array(out)])
    }

    static func save(_ a: Arguments) throws -> ToolOutput {
        let list = KeywordStore().load()
        return try each(a) { ref in
            let r = try MetadataFiles.save(ref.item, marks: RatingTools.current(ref).0, settings: ref.item.isVideo ? nil : ref.settings(), keywords: list)
            var o: [String: JSON] = ["xmp": .string(r.file.path), "changed": .bool(r.changed)]
            if !r.left.isEmpty { o["warnings"] = .array(r.left.map { .string("\($0): not written, still in Photon") }) }
            return o
        }
    }

    static func read(_ a: Arguments) throws -> ToolOutput {
        try each(a) { ref in
            guard !ref.item.isVirtualCopy else { throw MetadataFiles.Problem.virtualCopy(ref.id.lastPathComponent) }
            let before = ref.item.isVideo ? EditSettings() : try ref.settings()
            var o: [String: JSON] = [:]
            var edits: EditSettings?
            try FileLock.hold(Sidecar.url(for: ref.id)) {
                guard let f = MetadataFiles.read(ref.item, over: RatingTools.current(ref).0, settings: before) else { throw MetadataFiles.Problem.nothing(ref.master.lastPathComponent) }
                try Sidecar.saveMetadata(f.marks.isEmpty ? nil : f.marks, for: ref.id)
                o = RatingTools.metadataJSON(f.marks)
                o["keywords"] = .array(f.marks.keywords.map { .string($0) })
                if !f.marks.people.isEmpty { o["people"] = .array(f.marks.people.map { .string($0) }) }
                edits = f.settings
            }
            if let edits, edits != before { try ref.save(edits) }
            o["develop"] = .string(edits == nil ? "none in the file" : edits == before ? "the same" : "read")
            return o
        }
    }
}
