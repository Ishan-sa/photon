import Foundation
import PhotonCore

/// `doc merge-hdr` (File ▸ Automate ▸ Merge to HDR Pro) and `doc hdr-presets` (the presets it shares with HDR Toning).
enum DocHDRProTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        .object(["type": type, "description": .string(description)].merging(extra) { a, _ in a })
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_merge_hdr", command: "doc merge-hdr",
             summary: "Merges a bracket into a new document (Photoshop's File ▸ Automate ▸ Merge to HDR Pro): 32 Bits/Channel with all of the photos' light, or 8 or 16 bits toned with HDR Toning's settings. It is as bright as the middle exposure. The photos aren't touched. For a DNG to edit in Photos use photo-merge hdr instead.",
             properties: [
                "doc": prop("string", "Where to save the document (.photon is added if missing)."),
                "photos": prop(["array", "string"], "Two or more exposures of the same scene, all the same size.", ["items": ["type": "string"]]),
                "bits": prop("integer", "Mode: 32 (default), 16 or 8. The toning settings go with 16 and 8.", ["enum": [8, 16, 32]]),
                "align": prop("boolean", "Attempt to Automatically Align Source Images (default true)."),
                "remove_ghosts": prop("boolean", "Remove Ghosts: things that moved stay as one photo has them."),
                "base": prop("string", "remove_ghosts: that photo, by its file name or its number in the list from 1 (default: the middle exposure)."),
                "white_point": prop("number", "At 32 bits, Set White Point Preview: how many stops from the middle photo's white the screen's white is, -20 to 20. The light itself stays as it is."),
                "replace": prop("boolean", "Start over if the document exists (the old one goes to the Trash)."),
             ].merging(DocFloatTools.settings) { a, _ in a }, required: ["doc", "photos"], positionals: ["doc", "photos"], aliases: ["photo": "photos"], run: merge),
        Tool(name: "photon_doc_hdr_presets", command: "doc hdr-presets",
             summary: "HDR Toning's presets, which Merge to HDR Pro has too: list them, save one with the settings given, or delete a saved one.",
             properties: [
                "action": prop("string", "list (default), save or delete.", ["enum": ["list", "save", "delete"]]),
                "name": prop("string", "save, delete: the preset. Saving over a saved one replaces it."),
             ].merging(DocFloatTools.settings) { a, _ in a }, required: [], positionals: ["action", "name"], aliases: [:], run: presets),
    ]

    static func merge(_ a: Arguments) throws -> ToolOutput {
        let urls = try a.strings("photos").map { try PhotoRef.resolve($0).master }
        guard urls.count >= 2 else { throw AgentError.badArgument(PhotoMergeError.needTwo.localizedDescription) }
        var o = HDRPro()
        if let b = try a.optInt("bits") { o.bits = b }
        guard [8, 16, 32].contains(o.bits) else { throw AgentError.badArgument("bits is 8, 16 or 32.") }
        if a.has("align") { o.align = try a.bool("align") }
        o.removeGhosts = try a.bool("remove_ghosts")
        if let b = try a.optString("base") {
            guard o.removeGhosts else { throw AgentError.badArgument("“base” goes with remove_ghosts.") }
            guard let i = Int(b).map({ $0 - 1 }) ?? urls.firstIndex(where: { $0.lastPathComponent.lowercased() == b.lowercased() || SafeFiles.same($0, Operations.path(b)) }),
                  urls.indices.contains(i) else { throw AgentError.badArgument("“base” is one of the photos: a number from 1 to \(urls.count), or its file name.") }
            o.base = i
        }
        if o.bits == 32 {
            if let k = DocFloatTools.settings.keys.sorted().first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” tones the picture for 8 or 16 bits; give bits 8 or 16 with it.") }
            if let w = try a.optDouble("white_point") { try Operations.checkRange("white_point", w, -20...20); o.whitePoint = w == 0 ? 0 : -w }
        } else {
            guard !a.has("white_point") else { throw AgentError.badArgument("white_point goes with 32 bits; at 8 or 16, exposure does it.") }
            o.toning = try DocFloatTools.tone(a)
        }
        var out = Operations.path(try a.string("doc"))
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
        let fm = FileManager.default, there = fm.fileExists(atPath: out.path)
        if there, try !a.bool("replace") { throw AgentError.badArgument("\(out.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
        // made beside its place and moved there when it's ready, so a failure leaves what was there
        let work = out.deletingLastPathComponent().appendingPathComponent(".merge-hdr-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let package = DocumentPackage(directory: work.appendingPathComponent(out.lastPathComponent))
        let made: (document: PhotonDocument, light: HDRPro.Light)
        do { made = try o.document(urls, into: package, cancelled: { Task.isCancelled }) } catch { throw AgentError.badArgument(error.localizedDescription) }
        try DocOperations.save(.init(package: package, doc: made.document))
        if there { try fm.trashItem(at: out, resultingItemURL: nil) }
        try fm.moveItem(at: package.directory, to: out)
        var r: [String: JSON] = [
            "doc": .string(out.path), "canvas": DocOperations.canvasJSON(made.document.canvas), "mode": .string(made.document.canvas.modeLabel),
            "photos": .array(zip(urls, made.light.exposures).map { ["photo": .string($0.path), "ev": .number(($1 * 100).rounded() / 100)] }),
            "range": .number((made.light.range * 100).rounded() / 100),
        ]
        if o.removeGhosts { r["base"] = .string(urls[made.light.base].lastPathComponent) }
        if o.bits < 32 { r["method"] = .string(o.toning.method.label) }
        return ToolOutput(.object(r))
    }

    static func presets(_ a: Arguments) throws -> ToolOutput {
        let store = HDRToningPresetStore(), action = try a.optString("action") ?? "list"
        do {
            switch action {
            case "list": break
            case "save":
                guard let n = try a.optString("name") else { throw HDRToningPresetStore.Failure.noName }
                try store.save(HDRToningPreset(name: n, toning: try DocFloatTools.tone(a)))
            case "delete":
                guard let n = try a.optString("name") else { throw HDRToningPresetStore.Failure.noName }
                try store.delete(n)
            default: throw AgentError.badArgument("action is list, save or delete.")
            }
        } catch let e as HDRToningPresetStore.Failure { throw AgentError.badArgument(e.localizedDescription) }
        let own = Set(store.saved().map(\.id))
        return ToolOutput(.object(["presets": .array(store.all().map { p in
            let t = p.toning
            return ["name": .string(p.name), "saved": .bool(own.contains(p.id)), "method": .string(t.method.label), "exposure": .number(t.exposure), "gamma": .number(t.gamma),
                    "radius": .number(t.radius), "strength": .number(t.strength), "smooth_edges": .bool(t.smoothEdges), "detail": .number(t.detail), "shadow": .number(t.shadow),
                    "highlight": .number(t.highlight), "vibrance": .number(t.vibrance), "saturation": .number(t.saturation),
                    "curve": .array(t.curve.flatMap { [.number($0.x), .number($0.y)] })]
        })]))
    }
}
