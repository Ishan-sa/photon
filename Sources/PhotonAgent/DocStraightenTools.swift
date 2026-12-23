import CoreGraphics
import Foundation
import PhotonCore

/// `doc crop-straighten` / photon_doc_crop_straighten: File ▸ Automate ▸ Crop and Straighten Photos.
enum DocStraightenTools {
    private static func prop(_ type: JSON, _ description: String) -> JSON { ["type": type, "description": .string(description)] }

    static let all: [Tool] = [
        Tool(name: "photon_doc_crop_straighten", command: "doc crop-straighten",
             summary: "Photoshop's File ▸ Automate ▸ Crop and Straighten Photos: several prints scanned together become a document each, cut out and straightened. The scan stays as it is. The prints need a little of the scanner's plain background around and between them. Which way up a print is isn't known: turn one with doc canvas. Documents are named “<scan> copy”, “<scan> copy 2”…, never over one that is there.",
             properties: [
                "scan": prop("string", "The scan: a photo file (with its Photon edits) or a .photon document."),
                "out": prop("string", "The folder for the documents (default: beside the scan)."),
                "layer": prop("string", "A document: the layer the photos are on (default: all layers together)."),
                "selection": SelectionSpec.prop("Only the photos inside this area."),
                "find": prop("boolean", "Only list the photos found, each with its centre, size, angle and corners; nothing is made."),
             ], required: ["scan"], positionals: ["scan", "out"], aliases: ["doc": "scan", "photo": "scan", "folder": "out"], run: run),
    ]

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let named = try a.string("scan"), url = Operations.path(named)
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("photon-straighten-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let d: DocOperations.Doc, beside: URL
        if DocumentPackage.isDocument(url) { d = try DocOperations.open(a, "scan"); beside = url } else {
            let ref = try PhotoRef.resolve(named)
            let p = DocumentPackage(directory: work.appendingPathComponent("scan.photon"))
            do { d = .init(package: p, doc: try DocumentFactory.fromPhoto(ref.master, settings: try ref.settings(), into: p)) } catch {
                throw AgentError.badArgument("Couldn't read \(ref.master.lastPathComponent): \(error.localizedDescription)")
            }
            beside = ref.master
        }
        let layer = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id }
        let selection = a.has("selection") ? try await SelectionSpec.make(try a.strings("selection"), in: d).mask : nil
        let renderer = DocumentRenderer(package: d.package)
        func describe(_ p: CropAndStraighten.Photo) -> [String: JSON] {
            ["center": [DocOperations.r2(p.center.x), DocOperations.r2(p.center.y)], "size": [DocOperations.r2(p.size.width), DocOperations.r2(p.size.height)],
             "angle": DocOperations.r2(p.angle), "corners": .array(p.corners.map { [DocOperations.r2($0.x), DocOperations.r2($0.y)] })]
        }
        do {
            if try a.bool("find") {
                return ToolOutput(["photos": .array(try CropAndStraighten.find(in: d.doc, layer: layer, selection: selection, renderer: renderer).map { .object(describe($0)) })])
            }
            let folder = try a.optString("out").map(Operations.path) ?? beside.deletingLastPathComponent()
            var dir: ObjCBool = false
            if fm.fileExists(atPath: folder.path, isDirectory: &dir), !dir.boolValue || folder.pathExtension.lowercased() == DocumentPackage.pathExtension {
                throw AgentError.badArgument("“out” is a folder for the documents; \(folder.lastPathComponent) isn't one.")
            }
            let made = try CropAndStraighten.documents(from: d.doc, layer: layer, selection: selection, renderer: renderer,
                                                       package: { DocumentPackage(directory: work.appendingPathComponent("\($0).photon")) }, progress: { _, _ in !Task.isCancelled })
            for m in made { try DocOperations.save(.init(package: m.package, doc: m.document)) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let title = beside.deletingPathExtension().lastPathComponent
            var docs: [JSON] = []
            for m in made {
                let name = DuplicateDocument.name(of: title) { fm.fileExists(atPath: folder.appendingPathComponent("\($0).photon").path) }
                let to = folder.appendingPathComponent("\(name).photon")
                try fm.moveItem(at: m.package.directory, to: to)
                var o = describe(m.photo)
                o["doc"] = .string(to.path); o["canvas"] = DocOperations.canvasJSON(m.document.canvas)
                docs.append(.object(o))
            }
            return ToolOutput(["documents": .array(docs)])
        } catch let e as CropAndStraighten.Failure { throw AgentError.badArgument(e.localizedDescription) }
    }
}
