import CoreGraphics
import Foundation
import PhotonCore

/// `doc copy` and `doc save-as` (and their MCP tools): Edit ▸ Copy / Copy Merged with Paste, Paste
/// in Place or Paste Into, without the clipboard; and File ▸ Save As.
enum DocCopyTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_copy", command: "doc copy",
             summary: "Copies pixels to a new layer, in this document or another, as Copy (one layer) or Copy Merged (everything visible, without `layer`) and Paste do. The new layer is a picture of what's there, at full size. It lands in the middle of the other document; in the same one, or with in_place, where it came from; with into, showing only inside that area (Paste Into). The clipboard isn't touched.",
             properties: [
                "doc": prop("string", "The document to copy from."), "layer": prop("string", "Copy this layer alone. Default: Copy Merged."),
                "selection": SelectionSpec.prop("Copy only this area."), "to": prop("string", "The document to paste into (default: the same one)."),
                "above": prop("string", "Paste above this layer of `to` (default: on top)."), "name": prop("string", "The new layer's name."),
                "in_place": prop("boolean", "Another document: paste at the same place on the canvas (Paste in Place)."),
                "into": SelectionSpec.prop("Paste Into: show the paste only inside this area of `to`, centred on it."),
                "outside": prop("boolean", "With into: show the paste only outside that area (Paste Outside)."),
             ], required: ["doc"], positionals: ["doc", "to"], aliases: [:], run: copy),
        Tool(name: "photon_doc_save_as", command: "doc save-as",
             summary: "File ▸ Save As, and Image ▸ Duplicate: writes a copy of a document, with everything in it, to a new .photon. The original stays as it is, so this is also how to keep a version before a change that can't be taken back.",
             properties: ["doc": DocTools.doc, "out": prop("string", "The new document (.photon is added if missing)."),
                          "replace": prop("boolean", "If a document is there already, put it in the Trash and take its place."),
                          "merged": prop("boolean", "Duplicate Merged Layers Only: the copy has everything visible as one layer.")],
             required: ["doc", "out"], positionals: ["doc", "out"], aliases: [:], run: saveAs),
    ]

    static func copy(_ a: Arguments) async throws -> ToolOutput {
        let from = try DocOperations.open(a)
        let same = try a.optString("to").map { SafeFiles.same(Operations.path($0), from.url) } ?? true
        guard same else {
            // the other document takes its turn too
            return try await FileLock.hold(Operations.path(try a.string("to")), kind: "tool", wait: 120) { try await paste(a, from: from, into: try DocOperations.open(a, "to")) }
        }
        return try await paste(a, from: from, into: from)
    }

    private static func paste(_ a: Arguments, from: DocOperations.Doc, into: DocOperations.Doc) async throws -> ToolOutput {
        var d = into
        let same = SafeFiles.same(from.url, into.url)
        let layer = try a.optString("layer").map { try DocOperations.resolve(from.doc, $0) }
        if let layer, case .adjustment = layer.content { throw AgentError.badArgument("“\(layer.name)” is an adjustment layer: it has no pixels to copy. doc arrange duplicate copies the layer itself.") }
        let sel = try await SelectionSpec.from(a, in: from)
        let above = try a.optString("above").map { try DocOperations.resolve(d.doc, $0).id }
        if a.has("in_place"), a.has("into") { throw AgentError.badArgument("Give in_place or into, not both.") }
        guard let (cg, rect) = DocumentClipboard.pixels(from.doc, layer: layer?.id, selection: sel?.mask, renderer: DocumentRenderer(package: from.package)) else {
            throw AgentError.badArgument("There's nothing there to copy.")
        }
        let inPlace = try a.bool("in_place"), outside = try a.bool("outside")
        if outside, !a.has("into") { throw AgentError.badArgument("outside needs the area: into.") }
        let window = try await SelectionSpec.from(a, "into", in: d)
        var center: CGPoint? = same || inPlace ? CGPoint(x: rect.midX, y: rect.midY) : nil
        if let window, let b = DocumentSelection.bounds(window.mask, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package)) { center = CGPoint(x: b.midX, y: b.midY) }
        var made: UUID?
        try await DocContentAwareMoveTools.working {
            let l = try DocumentFactory.imageLayer(for: cg, name: try a.optString("name") ?? d.doc.nextLayerName(), canvas: d.doc.canvas, into: d.package, center: center)
            d.doc.insert(l, above: above ?? d.doc.layers.last?.id)
            made = l.id
            if let window { _ = try DocumentSelection.maskFromSelection(window.mask, hide: outside, layer: l.id, in: &d.doc, package: d.package) }
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["copied": .string(layer?.name ?? "everything visible"), "from": .string(from.url.path), "copiedArea": DocOperations.rect(rect)], layer: made)
    }

    static func saveAs(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        var out = Operations.path(try a.string("out"))
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
        guard !SafeFiles.same(out, d.url) else { throw AgentError.badArgument("That's the document itself: it's saved already. Choose another name.") }
        let fm = FileManager.default
        if fm.fileExists(atPath: out.path) {
            guard try a.bool("replace") else { throw AgentError.badArgument("\(out.path) already exists; choose another name, or pass replace (the old one goes to the Trash).") }
            guard DocumentPackage.isDocument(out) else { throw AgentError.badArgument("\(out.path) isn't a Photon document, so it won't be replaced.") }
            try fm.trashItem(at: out, resultingItemURL: nil)
        }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preview = DocOperations.preview(d.package, d.doc, maxEdge: DocOperations.previewEdge, flatten: true)
        var made = (document: d.doc, package: d.package)
        do {
            if try a.bool("merged") {
                made = try DuplicateDocument.make(d.doc, in: d.package, to: out, merged: true)
                try made.package.write(made.document, preview: preview)
            } else { made.package = try d.package.saveAs(to: out, d.doc, preview: preview) }
        } catch { throw AgentError.badArgument(error.localizedDescription) }
        return try DocOperations.result(DocOperations.Doc(package: made.package, doc: made.document), ["savedAs": .string(out.path), "from": .string(d.url.path)])
    }
}
