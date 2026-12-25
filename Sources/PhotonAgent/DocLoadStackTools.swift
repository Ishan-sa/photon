import Foundation
import PhotonCore

/// `doc load-stack` / photon_doc_load_stack: File ▸ Scripts ▸ Load Files into Stack.
enum DocLoadStackTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocAutoAlignTools.prop(type, description, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_load_stack", command: "doc load-stack",
             summary: "Photoshop's File ▸ Scripts ▸ Load Files into Stack: a new document with each photo as a pixel layer named after its file, the first on top, with their Photon edits, never touching the photos. The canvas is as big as the biggest. “align” lines the layers up (Attempt to Automatically Align Source Images). For focus stacking: doc load-stack with align, then doc auto-blend.",
             properties: [
                "doc": prop("string", "Where to save the new document (.photon is added if missing)."),
                "photos": prop(["array", "string"], "Photos, .photon, PSD or PSB files, or folders of them (a folder's in name order).", ["items": ["type": "string"]]),
                "align": prop("boolean", "Attempt to Automatically Align Source Images."),
                "smart_object": prop("boolean", "Create Smart Object after Loading Layers."),
                "replace": prop("boolean", "Start over if the document exists (the old one goes to the Trash)."),
             ], required: ["doc", "photos"], positionals: ["doc", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let align = try a.bool("align"), smart = try a.bool("smart_object")
        return try make(a) { photos, package in
            try LoadStack.make(photos, align: align, smartObject: smart, package: package, progress: { _ in !Task.isCancelled })
        }
    }

    /// Finds the files, makes the document in a hidden folder beside its place and moves it there when it is done.
    static func make(_ a: Arguments, _ work: ([LoadStack.Source], () throws -> DocumentPackage) throws -> LoadStack.Made) throws -> ToolOutput {
        let fm = FileManager.default
        let named = try a.strings("photos").map(Operations.path)
        for u in named where !fm.fileExists(atPath: u.path) && VirtualCopy.parse(u) == nil { throw AgentError.notFound("No file at \(u.path).") }
        let photos = LoadStack.sources(named)
        guard !photos.isEmpty else { throw AgentError.badArgument("There are no photos or documents there.") }
        var out = Operations.path(try a.string("doc"))
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out.appendPathExtension(DocumentPackage.pathExtension) }
        let taken = fm.fileExists(atPath: out.path)
        if taken {
            guard try a.bool("replace") else { throw AgentError.badArgument("\(out.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
            guard !photos.contains(where: { SafeFiles.same($0, out) }) else { throw AgentError.badArgument("\(out.lastPathComponent) is one of the files to load; give the new document another name.") }
        }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = out.deletingLastPathComponent().appendingPathComponent(".load-stack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: hidden) }
        let m: LoadStack.Made
        do { m = try work(photos.map { LoadStack.Source($0) }) { DocumentPackage(directory: hidden.appendingPathComponent(out.lastPathComponent)) } }
        catch let e as AutoAlign.Failure { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(.init(package: m.package, doc: m.document))
        if taken { try fm.trashItem(at: out, resultingItemURL: nil) }
        try fm.moveItem(at: m.package.directory, to: out)
        var o: [String: JSON] = ["doc": .string(out.path), "canvas": DocOperations.canvasJSON(m.document.canvas),
                                 "layers": .array(DocumentLayerOps.displayOrder(m.document).compactMap { m.document.layer($0) }.map { .string($0.name) })]
        if let p = m.projection { o["projection"] = .string(p.rawValue) }
        if !m.unaligned.isEmpty { o["notAligned"] = .array(m.unaligned.map { .string($0) }) }
        if let w = m.notAligned { o["warning"] = .string(w) }
        if !m.failed.isEmpty { o["leftOut"] = .array(m.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }
}
