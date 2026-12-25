import Foundation
import PhotonCore

/// Lightroom's Import from the command line and MCP: lists a card's or folder's photos (RAW+JPEG
/// pairs as one) and copies the chosen ones to a destination, the RAW only unless the JPEG is
/// asked for. Sources are only ever read.
///
///     photon-cli import /Volumes/SD/DCIM                                  (what's there)
///     photon-cli import /Volumes/SD/DCIM --subfolders --to ~/Pictures/Shoots --by-date
///     photon-cli import /Volumes/SD/DCIM/100MSDCF --only DSC09305,DSC09306 --to ~/Pictures/Picks --with-jpeg
///     photon-cli import card --to ~/Pictures --dry-run                    (the plan, nothing copied)
enum ImportTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_import", command: "import",
             summary: "Lightroom's Import. Without `to`, lists the photos in the source (folders and/or photo files) as Photon would import them: RAW+JPEG pairs as one photo, the RAW being the one edited. With `to`, copies them there (never moving or changing the source, never replacing a file at the destination: a taken name gets -2, -3…). Only the RAW of a pair is copied unless with_jpeg. Each photo's sidecars (.xmp, .THM, .WAV) are copied with it under its new name; develop settings, ratings, labels and keywords in an .xmp are read when the photo is opened. A JPEG with a RAW's name is that RAW's sidecar unless separate_jpegs (or the app's Settings ▸ General preference) makes it a photo of its own. A file with the same name and size already at the destination is a suspected duplicate and is skipped unless allow_duplicates. Returns the copied photos' paths, ready for the other tools.",
             properties: [
                "source": prop(["array", "string"], "Folders and/or photo files to import from (an SD card's DCIM folder, say). Choosing a pair's JPEG imports the pair.", ["items": ["type": "string"]]),
                "to": prop("string", "Destination folder to copy into (made if missing). Without it nothing is copied: the photos are listed."),
                "only": prop(["array", "string"], "Only these photos: file names or names without extension (DSC09305 or DSC09305.ARW), comma-separated or a list.", ["items": ["type": "string"]]),
                "subfolders": prop("boolean", "Include the source folders' subfolders."),
                "by_date": prop("boolean", "Copy into yyyy/yyyy-mm-dd folders by capture date (the file's date when there's no EXIF date)."),
                "with_jpeg": prop("boolean", "Also copy each RAW's JPEG partner next to it (default: the RAW only)."),
                "allow_duplicates": prop("boolean", "Copy suspected duplicates too, under a free name."),
                "separate_jpegs": prop("boolean", "Treat JPEG files next to raw files as separate photos (default: the app's Settings ▸ General preference, off unless changed)."),
                "dry_run": prop("boolean", "Show where each photo would go without copying anything."),
                "sort": prop("string", "Order: captureTime (default) or name.", ["enum": ["captureTime", "name"]]),
                "preset": prop("string", "Apply During Import: a develop preset's name or id. A photo that comes with edits of its own keeps them."),
                "metadata_preset": prop("string", "Apply During Import: a metadata preset's name (see photon_metadata_presets)."),
                "keywords": prop(["array", "string"], "Apply During Import: keywords to add, comma-separated or a list.", ["items": ["type": "string"]]),
                "subject_engine": SubjectTools.engineProp,
             ],
             required: ["source"], positionals: ["source"], aliases: ["with-jpg": "with_jpeg", "dest": "to"], run: run),
    ]

    /// Apply During Import; the keywords join the Keyword List.
    private static func recipe(_ a: Arguments) throws -> ArrivalRecipe {
        let m = try a.optString("metadata_preset").map(LibraryExtrasTools.metadataPreset)
        let typed = try a.strings("keywords").joined(separator: ", ")
        let words = LibraryMetadata.parseKeywords(typed).isEmpty ? [] : try KeywordStore().update { $0.take(typed) }
        return ArrivalRecipe(texts: m?.texts ?? PhotoTexts(), keywords: (m?.keywords ?? []) + words, develop: try a.optString("preset").map(Operations.findPreset))
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let sources = try a.strings("source").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        guard !sources.isEmpty else { throw AgentError.badArgument("Name a folder or photos to import from.") }
        let sortName = try a.optString("sort") ?? "captureTime"
        guard let sort = ImportSort(rawValue: sortName) else { throw AgentError.badArgument("The sort is captureTime or name, not “\(sortName)”.") }
        var list: [ImportCandidate]
        let separate = a.has("separate_jpegs") ? try a.bool("separate_jpegs") : LibraryPreferences.separateJPEGs
        do { list = try PhotoImporter.candidates(in: sources, includeSubfolders: try a.bool("subfolders"), separateJPEGs: separate) }
        catch { throw AgentError.notFound(error.localizedDescription) }
        let only = try a.strings("only").flatMap { $0.split(separator: ",").map(String.init) }
        if !only.isEmpty {
            do { list = try PhotoImporter.only(only, in: list) } catch { throw AgentError.notFound(error.localizedDescription) }
        }
        list = PhotoImporter.sorted(list, by: sort)

        guard let toPath = try a.optString("to") else {
            if let k = ["preset", "metadata_preset", "keywords"].first(where: a.has) { throw AgentError.badArgument("`\(k)` is put on photos as they're copied: give `to` as well. For photos already in place use apply_preset, photon_texts and photon_keywords.") }
            return ToolOutput(["source": .array(sources.map { .string($0.path) }), "count": .number(Double(list.count)),
                               "photos": .array(list.map(describe)),
                               "note": "Nothing copied: give `to` (photon-cli import … --to <folder>) to copy these photos there."])
        }
        let dest = URL(fileURLWithPath: (toPath as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        for s in sources where dest.path == s.path || dest.path.hasPrefix(s.path + "/") {
            if try a.bool("subfolders") { throw AgentError.badArgument("The destination is inside the source; with subfolders the copies would be imported again. Pick a folder outside it.") }
        }
        let options = ImportOptions(destination: dest, byDate: try a.bool("by_date"), withPartner: try a.bool("with_jpeg"),
                                    skipDuplicates: !(try a.bool("allow_duplicates")))
        let plan = PhotoImporter.plan(list, options: options)
        let dupes: [JSON] = plan.duplicates.map { s in
            .object(["photo": .string(s.candidate.master.path), "existing": .string(s.existing?.path ?? "")])
        }
        if try a.bool("dry_run") {
            return ToolOutput(["destination": .string(dest.path), "dryRun": true, "count": .number(Double(plan.copies.count)),
                               "copies": .array(plan.copies.map { s in
                                   var o: [String: JSON] = ["photo": .string(s.candidate.master.path), "to": .string(s.target.path)]
                                   if let p = s.partnerTarget, let c = s.candidate.companion { o["partner"] = .string(c.path); o["partnerTo"] = .string(p.path) }
                                   if !s.sidecarTargets.isEmpty { o["sidecarsTo"] = .array(s.sidecarTargets.map { .string($0.path) }) }
                                   return .object(o)
                               }),
                               "duplicates": .array(dupes)])
        }
        let recipe = try recipe(a), engine = try SubjectTools.choice(a, "subject_engine")
        let r = PhotoImporter.perform(plan)
        var unsaved: [JSON] = recipe.apply(to: r.imported).map { .object(["photo": .string($0.photo.path), "error": .string($0.reason)]) }
        // a preset with layers masked to the subject gets its masks here, as preset apply does
        if recipe.develop?.apply(to: EditSettings()).layers.contains(where: { $0.mask != nil }) == true {
            for u in r.imported {
                do {
                    let ref = try PhotoRef.resolve(u.path)
                    _ = try await SubjectTools.prepareLayers(ref, before: EditSettings(), after: try ref.settings(), engine: engine)
                } catch { unsaved.append(.object(["photo": .string(u.path), "error": .string(error.localizedDescription)])) }
            }
        }
        return ToolOutput(["notApplied": .array(unsaved), "destination": .string(dest.path), "count": .number(Double(r.imported.count)),
                           "imported": .array(r.imported.map { .string($0.path) }),
                           "partners": .array(r.partners.map { .string($0.path) }),
                           "sidecars": .array(r.sidecars.map { .string($0.path) }),
                           "duplicates": .array(dupes),
                           "failed": .array(r.failures.map { .object(["photo": .string($0.source.path), "error": .string($0.reason)]) })])
    }

    static func describe(_ c: ImportCandidate) -> JSON {
        var o: [String: JSON] = ["name": .string(c.name), "path": .string(c.master.path), "raw": .bool(c.isRAW),
                                 "bytes": .number(Double(c.size)), "date": .string(ISO8601DateFormatter().string(from: c.date)),
                                 "dateFrom": .string(c.captureDate != nil ? "exif" : "file")]
        if let p = c.companion { o["partner"] = .string(p.path) }
        if PhotoScanner.isVideo(c.master) { o["video"] = true }
        if !c.sidecars.isEmpty { o["sidecars"] = .array(c.sidecars.map { .string($0.path) }) }
        return .object(o)
    }
}
