import Foundation
import PhotonCore

/// `doc contact-sheet` / photon_doc_contact_sheet: File ▸ Automate ▸ Contact Sheet II.
enum DocContactSheetTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_contact_sheet", command: "doc contact-sheet",
             summary: "Makes a contact sheet (Photoshop's File ▸ Automate ▸ Contact Sheet II): photos in a grid with their file names under them, with their Photon edits, never touching the photos. One page = the document you name; more = <name>-001.photon, <name>-002.photon… Default page 8 × 10 in at 300 ppi, 5 columns × 6 rows, flattened. doc export turns a page into a JPEG, PNG or TIFF.",
             properties: [
                "doc": prop("string", "Where to save the sheet (.photon is added if missing)."),
                "photos": prop(["array", "string"], "Photos, .photon documents, or folders of them (a folder's in name order; a RAW + JPEG pair is one photo).", ["items": ["type": "string"]]),
                "subfolders": prop("boolean", "Folders: their subfolders too."),
                "width": prop("number", "Page width, in units (default 8 in)."), "height": prop("number", "Page height, in units (default 10 in)."),
                "units": prop("string", "Of width, height and the spacing: in (default), cm, mm or px.", ["enum": ["in", "cm", "mm", "px"]]),
                "ppi": prop("number", "Resolution (default 300)."),
                "color_space": prop("string", "sRGB (default), displayP3, adobeRGB or proPhotoRGB; grayGamma22 or grayGamma18 for a Grayscale sheet.", ["enum": ["sRGB", "displayP3", "adobeRGB", "proPhotoRGB", "grayGamma22", "grayGamma18"]]),
                "bits": prop("integer", "Bits per channel, 8 (default) or 16.", ["enum": [8, 16]]),
                "layers": prop("boolean", "Keep each photo and caption as a layer (Flatten All Layers off)."),
                "place": prop("string", "across (across first, default) or down (down first).", ["enum": ["across", "down"]]),
                "columns": prop("integer", "1–100 (default 5)."), "rows": prop("integer", "1–100 (default 6)."),
                "rotate": prop("boolean", "Rotate For Best Fit."),
                "horizontal": prop("number", "Space between thumbnails across, in units (default: Use Auto-Spacing)."),
                "vertical": prop("number", "Space between thumbnails down, in units (default: Use Auto-Spacing)."),
                "no_caption": prop("boolean", "Without the file names (Use Filename as Caption off)."),
                "font": prop("string", "The captions' font: PostScript or full name (default HelveticaNeue)."),
                "size": prop("number", "The captions' size, points (default 12)."),
                "replace": prop("boolean", "Start over if a page's document exists (the old one goes to the Trash)."),
             ], required: ["doc", "photos"], positionals: ["doc", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    static func sheet(_ a: Arguments) throws -> ContactSheet {
        var s = ContactSheet()
        if let p = try a.optDouble("ppi") { s.ppi = p }
        guard s.ppi >= 1, s.ppi <= 10_000 else { throw AgentError.badArgument("ppi is 1…10000.") }
        let units = try a.optString("units") ?? "in"
        guard let per = ["in": s.ppi, "cm": s.ppi / 2.54, "mm": s.ppi / 25.4, "px": 1][units] else { throw AgentError.badArgument("“units” is in, cm, mm or px.") }
        func side(_ k: String, _ inches: Double) throws -> Int {
            let v = (try a.optDouble(k).map { $0 * per } ?? inches * s.ppi).rounded()
            guard v >= 1, v <= 30_000 else { throw AgentError.badArgument("“\(k)” comes to \(Int(max(-1e9, min(1e9, v)))) px; a page is 1…30000 px each way. Units are \(units).") }
            return Int(v)
        }
        s.width = try side("width", 8); s.height = try side("height", 10)
        if let c = try a.optString("color_space") {
            guard let v = DocColorSpace.parse(c) else { throw AgentError.badArgument("“color_space” is sRGB, displayP3, adobeRGB, proPhotoRGB, grayGamma22, grayGamma18, lab, cmyk or an installed CMYK profile's name.") }
            s.colorSpace = v
        }
        if let b = try a.optInt("bits") {
            guard b == 8 || b == 16 else { throw AgentError.badArgument("bits is 8 or 16.") }
            s.bitDepth = b
        }
        s.flatten = try !a.bool("layers")
        if let p = try a.optString("place") {
            guard let o = ContactSheet.Order(rawValue: p) else { throw AgentError.badArgument("“place” is across or down.") }
            s.order = o
        }
        if let c = try a.optInt("columns") { s.columns = c }
        if let r = try a.optInt("rows") { s.rows = r }
        s.rotate = try a.bool("rotate")
        let h = try a.optDouble("horizontal"), v = try a.optDouble("vertical")
        if h != nil || v != nil {
            // one alone goes both ways
            s.autoSpacing = false
            s.horizontal = (h ?? v ?? 0) * per; s.vertical = (v ?? h ?? 0) * per
        }
        s.caption = try !a.bool("no_caption")
        if let f = try a.optString("font") { s.font = try DocOperations.fontName(f) }
        if let z = try a.optDouble("size") { s.fontSize = z }
        if let p = s.problem { throw AgentError.badArgument(p) }
        return s
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let s = try sheet(a)
        let named = try a.strings("photos").map(Operations.path)
        for u in named where !FileManager.default.fileExists(atPath: u.path) && VirtualCopy.parse(u) == nil { throw AgentError.notFound("No file at \(u.path).") }
        let photos = ContactSheet.sources(named, subfolders: try a.bool("subfolders"))
        guard !photos.isEmpty else { throw AgentError.badArgument("There are no photos or documents there.") }

        var out = Operations.path(try a.string("doc"))
        if out.pathExtension.lowercased() == DocumentPackage.pathExtension { out.deletePathExtension() }
        let several = s.pages(for: photos.count) > 1
        func page(_ n: Int) -> URL {
            out.deletingLastPathComponent().appendingPathComponent(out.lastPathComponent + (several ? String(format: "-%03d", n) : "")).appendingPathExtension(DocumentPackage.pathExtension)
        }
        let fm = FileManager.default
        let taken = (1...s.pages(for: photos.count)).map(page).filter { fm.fileExists(atPath: $0.path) }
        if let t = taken.first {
            guard try a.bool("replace") else { throw AgentError.badArgument("\(t.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
            guard !photos.contains(where: { p in taken.contains { SafeFiles.same($0, p) } }) else { throw AgentError.badArgument("\(t.lastPathComponent) is one of the pictures for the sheet; give the sheet another name.") }
        }
        // made beside its place and moved there when every page is ready, so a failure leaves what was there
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let work = out.deletingLastPathComponent().appendingPathComponent(".contact-sheet-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let made = try s.make(photos, package: { DocumentPackage(directory: work.appendingPathComponent(page($0).lastPathComponent)) },
                              progress: { _ in !Task.isCancelled })
        guard !made.pages.isEmpty else { throw AgentError.badArgument("None of the \(photos.count) could be read. \(made.failed[0].photo.lastPathComponent): \(made.failed[0].why)") }
        for p in made.pages { try DocOperations.save(.init(package: p.package, doc: p.document)) }
        for t in taken { try fm.trashItem(at: t, resultingItemURL: nil) }
        var pages: [JSON] = []
        for (i, p) in made.pages.enumerated() {
            try fm.moveItem(at: p.package.directory, to: page(i + 1))
            pages.append(["doc": .string(page(i + 1).path), "photos": .array(p.photos.map { .string($0.lastPathComponent) })])
        }
        var o: [String: JSON] = ["pages": .array(pages), "photos": .number(Double(photos.count - made.failed.count)),
                                 "canvas": DocOperations.canvasJSON(made.pages[0].document.canvas), "columns": .number(Double(s.columns)), "rows": .number(Double(s.rows)),
                                 "flattened": .bool(s.flatten)]
        if !made.failed.isEmpty { o["leftOut"] = .array(made.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }
}
