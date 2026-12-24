import Foundation
import PhotonCore

/// `photon-cli doc export-psd <doc> [--out file.psd]` and `doc import-psd <file.psd> [--out file.photon]`,
/// and the `photon_doc_export_psd` / `photon_doc_import_psd` MCP tools: Photoshop files in and out.
enum DocPSDTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_export_psd", command: "doc export-psd",
             summary: """
             Saves a copy of a document as a layered Photoshop file (RGB, or Grayscale for a Grayscale document, at its 8 or 16 bits): a .psd (at most 30000 px a side and 2 GB), or a .psb, the Large Document Format (at most 300000 px a side, any size): every layer with its name, visibility, opacity, fill, blend mode, clipping, layer mask, vector mask and groups; image, paint, shape and gradient layers as pixels; type layers as Photoshop type, with their pixels (type on a path or in a shape as pixels, still editable when Photon opens the file); adjustment layers Photoshop has (Brightness/Contrast, Levels, Curves, Exposure, Vibrance, Hue/Saturation, Color Balance, Black & White, Photo Filter, Channel Mixer, Selective Color, Invert, Posterize, Threshold, Gradient Map, Solid Color) as real adjustment layers; Light & Color, Retouch and Color Lookup layers baked into a "(rasterized)" pixel layer; layer styles as Photoshop layer effects where it has them, else baked into their layer's pixels; layer locks, colour labels, links, guides, slices, artboards, saved paths and the Work Path. The result lists what went as type (type), what became pixels (pixels), what was baked, and what a PSD can't hold (notes: saved selections). The merged image is included, so Preview and Quick Look show it. The document is not changed.
             """,
             properties: [
                "doc": DocTools.doc,
                "out": prop("string", "The .psd or .psb to write (default: beside the document, <name>.psd, or .psb if it is over 30000 px a side; -2, -3… if taken)."),
                "replace": prop("boolean", "Overwrite `out` if it exists."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: exportPSD),
        Tool(name: "photon_doc_import_psd", command: "doc import-psd",
             summary: """
             Makes a Photon document from a Photoshop file (.psd or .psb; it is only read): type layers (editable; they keep Photoshop's pixels until the type is changed), pixel layers (smart objects and shapes come in as pixels, keeping their names), groups, blend modes, opacity, fill, visibility, clipping, layer masks (frozen), vector masks, Solid Color fill layers and the adjustment layers Photon has (the same kinds export-psd writes). 16-bit files stay 16-bit and Grayscale ones Grayscale; layer effects become layer styles; locks, colour labels, links, guides, slices, artboards and paths come along; files Photon can't take apart (CMYK, Lab…) open flattened. What can't come across is listed in the warnings.
             """,
             properties: [
                "psd": prop("string", "The Photoshop file to read."),
                "out": prop("string", "Where to save the new document (default: beside the .psd, <name>.photon, or -2, -3… if taken)."),
                "replace": prop("boolean", "Start over if `out` exists (the old one goes to the Trash)."),
             ], required: ["psd"], positionals: ["psd"], aliases: ["doc": "out"], run: importPSD),
    ]

    static func exportPSD(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        let fm = FileManager.default
        let ext = PSDExport.needsLarge(d.doc.canvas) ? "psb" : "psd"
        var out: URL
        if let p = try a.optString("out") {
            out = Operations.path(p)
            if !["psd", "psb"].contains(out.pathExtension.lowercased()) { out = out.appendingPathExtension(ext) }
            if fm.fileExists(atPath: out.path), !(try a.bool("replace")) {
                throw AgentError.badArgument("\(out.path) already exists; pass replace to overwrite it.")
            }
        } else {
            let dir = d.url.deletingLastPathComponent(), base = d.url.deletingPathExtension().lastPathComponent
            out = dir.appendingPathComponent("\(base).\(ext)")
            var n = 2
            while fm.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(base)-\(n).\(ext)"); n += 1 }
        }
        let report: PSDExport.Report
        do {
            try SafeFiles.checkOutput(out, madeFrom: [])
            try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            report = try PSDExport.write(d.doc, renderer: DocumentRenderer(package: d.package), to: out)
        } catch let e as PSDError {
            throw AgentError.badArgument(e.localizedDescription)
        }
        var o: [String: JSON] = [
            "doc": .string(d.url.path), "path": .string(out.path),
            "width": .number(Double(report.width)), "height": .number(Double(report.height)),
            "layers": .number(Double(report.layers)), "bytes": .number(Double(report.bytes)),
        ]
        if !report.rasterized.isEmpty { o["rasterized"] = .array(report.rasterized.map { .string($0) }) }
        if !report.bakedStyles.isEmpty { o["bakedStyles"] = .array(report.bakedStyles.map { .string($0) }) }
        if !report.type.isEmpty { o["type"] = .array(report.type.map { .string($0) }) }
        if !report.pixels.isEmpty { o["pixels"] = .array(report.pixels.map { .string($0) }) }
        if !report.notes.isEmpty { o["notes"] = .array(report.notes.map { .string($0) }) }
        return ToolOutput(.object(o))
    }

    static func importPSD(_ a: Arguments) throws -> ToolOutput {
        let psd = Operations.path(try a.string("psd"))
        let fm = FileManager.default
        guard fm.fileExists(atPath: psd.path) else { throw AgentError.notFound("No file at \(psd.path).") }
        var out = try a.optString("out").map(Operations.path) ?? DocumentFactory.documentURL(besides: psd)
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
        if fm.fileExists(atPath: out.path) {
            guard try a.bool("replace") else { throw AgentError.badArgument("\(out.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
            try fm.trashItem(at: out, resultingItemURL: nil)
        }
        let package = DocumentPackage(directory: out)
        let result: PSDImport.Result
        do {
            result = try PSDImport.read(psd, into: package)
        } catch {
            try? fm.removeItem(at: out)
            throw AgentError.badArgument("Couldn't read \(psd.lastPathComponent): \(error.localizedDescription)")
        }
        let d = DocOperations.Doc(package: package, doc: result.document)
        try DocOperations.save(d)
        var fields: [String: JSON] = ["from": .string(psd.path), "layers": .number(Double(result.document.allLayers.count))]
        if !result.warnings.isEmpty { fields["warnings"] = .array(result.warnings.map { .string($0) }) }
        return try DocOperations.result(d, fields)
    }
}
