import CoreGraphics
import Foundation
import PhotonCore

/// `print`: Lightroom's Print module, as files ready to print, and its templates.
///
///     photon-cli print pdf ~/shoot --template "4x5 Contact Sheet" --paper a4 --out ~/Desktop/proofs.pdf
///     photon-cli print jpeg portrait.arw --package "5x7,2.5x3.5*4" --set '{"cutGuides":"crops"}'
///     photon-cli print pdf ~/shoot --template "2x2 Cells" --offset "0,-1"
enum PrintTools {
    /// Swapped by the tests.
    nonisolated(unsafe) static var store = ModuleTemplateStore<PrintLayout>()

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["pdf", "jpeg", "templates", "show", "save", "delete"]
    /// Inches, upright.
    static let papers: [(String, Double, Double)] = [("letter", 8.5, 11), ("legal", 8.5, 14), ("tabloid", 11, 17), ("a3", 11.693, 16.535), ("a4", 8.268, 11.693), ("a5", 5.827, 8.268)]

    static let all: [Tool] = [
        Tool(name: "photon_print", command: "print",
             summary: "Lightroom's Print module, as files. pdf: photos (with their Photon edits) laid out on pages, at print resolution and sharpened for paper. jpeg: the same as a JPEG (numbered ones in a new folder when there's more than one page). templates: Photon's own (Maximize Size, Fine Art Mat, 2x2 Cells, 4x5 Contact Sheet, Triptych, (2) 7x5, Custom Square…) and the user's. show: every setting of a template. save: a template under `name`, from `template` with `paper`, `package` and `set`. delete: one of the user's (to the Trash). Nothing is sent to a printer: that's the app's File ▸ Print… (⌘P).",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "photos": prop(["array", "string"], "pdf, jpeg: photos or folders, in the order to place them.", ["items": ["type": "string"]]),
                "template": prop("string", "The template to use (default: Maximize Size)."),
                "paper": prop("string", "Page size: \(papers.map(\.0).joined(separator: ", ")), or WxH in inches (10x8). Add “landscape” to turn a named one."),
                "package": prop("string", "Picture Package: every photo in these sizes (inches) on pages of its own, laid out by itself: 5x7,2.5x3.5*4."),
                "set": prop("object", "Settings to change, by the names `show` lists: {\"rows\": 2, \"columns\": 3, \"zoomToFill\": true, \"caption\": \"filename\", \"profile\": \"/path/paper.icc\"}. Lengths are inches; strokes and text are points. style is grid, picture or custom; the last two place `cells`: [{\"x\":1,\"y\":1,\"width\":4,\"height\":6,\"page\":1,\"photo\":\"/path (custom)\"}]. With zoomToFill, `offsets` says which part of the photos their cells show: [{\"y\":-1}] the top of every photo, [{\"photo\":\"/path\",\"x\":1}] the right end of that one; x and y go from -1 (left, top) through 0 (the middle) to 1 (right, bottom) of the upright photo. A cell takes `offsets` of its own too, and they come first."),
                "offset": prop("string", "Zoom to Fill, with the part of the photos that shows: “x,y” for all of them (0,-1 is the top), or photo=x,y for some: a.jpg=0,-1;b.jpg=0.5,0. From -1 (left, top) to 1 (right, bottom). It turns zoomToFill on."),
                "name": prop("string", "save, delete, show: the template's name."),
                "out": prop("string", "The PDF, the JPEG, or the folder for the JPEGs (default: “Print” beside the photos' folder)."),
                "quality": prop("integer", "JPEG quality, 1–100 (default 90); the photos in a PDF too."),
                "existing": prop("string", "rename (default) numbers the new file when `out` is there; replace. A folder is always a new one.", ["enum": ["rename", "replace"]]),
             ], required: ["action"], positionals: ["action", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    /// "8x10" or "8 × 10 in", inches.
    private static func size(_ s: String) -> (Double, Double)? {
        let n = s.lowercased().replacingOccurrences(of: "in", with: "").split(whereSeparator: { "x×".contains($0) }).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 2, let w = n[0], let h = n[1], w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        return (w, h)
    }

    private static func adjust(_ a: Arguments) throws -> (inout PrintLayout) throws -> Void {
        let paper = try a.optString("paper"), package = try a.optString("package")
        return { s in
            if let paper {
                var words = paper.lowercased().split(separator: " ").map(String.init)
                let turned = words.contains("landscape")
                words.removeAll { ["landscape", "portrait"].contains($0) }
                let name = words.joined(separator: " ")
                guard let z = papers.first(where: { $0.0 == name }).map({ turned ? ($0.2, $0.1) : ($0.1, $0.2) }) ?? size(name) else {
                    throw AgentError.badArgument("paper is \(papers.map(\.0).joined(separator: ", ")), or WxH in inches, not “\(paper)”.")
                }
                guard PrintLayout.papers.contains(z.0), PrintLayout.papers.contains(z.1) else { throw AgentError.badArgument("paper is 1…60 in each way.") }
                s.setPaper(z.0, z.1)
            }
            if let package {
                s.style = .picture; s.zoomToFill = true; s.rotateToFit = true; s.cells = []
                for part in package.split(separator: ",") {
                    let p = part.split(separator: "*").map { $0.trimmingCharacters(in: .whitespaces) }
                    guard let z = size(p[0]), let n = p.count == 1 ? 1 : p.count == 2 ? Int(p[1]) : nil, (1...200).contains(n) else {
                        throw AgentError.badArgument("package is sizes in inches with how many of each: 5x7,2.5x3.5*4, not “\(package)”.")
                    }
                    for _ in 0..<n { guard s.add(z.0, z.1) else { throw AgentError.badArgument("\(p[0]) in doesn't fit on a page of \(s.paperWidth.formatted()) × \(s.paperHeight.formatted()) in.") } }
                }
                s.autoLayout()
            }
        }
    }

    /// `offset`, and the photos that offsets are for as their full paths.
    private static func offsets(_ s: inout PrintLayout, _ a: Arguments) throws {
        func path(_ p: String) throws -> String { try PhotoRef.resolve(p).item.id.path }
        if let t = try a.optString("offset") {
            s.zoomToFill = true
            let named = a.has("photos") ? (try? ModuleTools.photos(a.strings("photos")).photos) ?? [] : []
            for part in t.split(separator: ";") {
                let eq = part.lastIndex(of: "="), n = (eq.map { part[part.index(after: $0)...] } ?? part).split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == 2, let x = n[0], let y = n[1], (-1...1).contains(x), (-1...1).contains(y) else {
                    throw AgentError.badArgument("offset is x,y from -1 to 1, or photo=x,y;photo=x,y, not “\(t)”.")
                }
                var o = PrintLayout.Offset(x, y)
                if let eq {
                    // a name is one of the photos being printed; else it's a path
                    let who = part[..<eq].trimmingCharacters(in: .whitespaces)
                    o.photo = try named.first { $0.item.id.lastPathComponent == who }?.item.id.path ?? path(who)
                }
                s.offsets.removeAll { $0.photo == o.photo }
                s.offsets.append(o)
                // it's for every cell, whatever the template's have
                for i in s.cells.indices {
                    s.cells[i].offsets.removeAll { o.photo == nil || $0.photo == o.photo }
                    if !s.cells[i].offsets.isEmpty { s.cells[i].offsets.append(o) }
                }
            }
        }
        guard a.has("set") else { return }
        func whole(_ all: inout [PrintLayout.Offset]) throws { for i in all.indices { if let p = all[i].photo { all[i].photo = (try? path(p)) ?? p } } }
        try whole(&s.offsets)
        for i in s.cells.indices { try whole(&s.cells[i].offsets) }
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        func settings() throws -> PrintLayout {
            var s = try ModuleTools.settings(a, store, base: "Maximize Size", adjust: adjust(a))
            try offsets(&s, a)
            if let p = s.problem { throw AgentError.badArgument(p) }
            return s
        }
        switch action {
        case "templates":
            return ToolOutput(["templates": .array((PrintLayout.builtIns + store.list()).map { ["name": .string($0.name), "builtIn": .bool($0.isBuiltIn)] })])
        case "show":
            let t = try ModuleTools.template(try a.optString("name") ?? a.optString("template") ?? "Maximize Size", store)
            return ToolOutput(["name": .string(t.name), "builtIn": .bool(t.isBuiltIn), "settings": try JSON(encoding: t.settings)])
        case "save":
            let t = try ModuleTools.wrap { try store.save(try a.string("name"), try settings()) }
            return ToolOutput(["name": .string(t.name), "settings": try JSON(encoding: t.settings)])
        case "delete":
            let n = try a.string("name")
            try ModuleTools.wrap { try store.delete(n) }
            return ToolOutput(["deleted": .string(n)])
        case "pdf", "jpeg": break
        default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }

        let s = try settings(), paths = a.has("photos") ? try a.strings("photos") : []
        guard !paths.isEmpty else { throw AgentError.badArgument("Name the photos or a folder of them.") }
        let (photos, beside) = try ModuleTools.photos(paths)
        let q = try a.optInt("quality") ?? 90
        guard (1...100).contains(q) else { throw AgentError.badArgument("quality is 1…100.") }
        let ext = action == "pdf" ? "pdf" : "jpg"
        var out = try a.optString("out").map(Operations.path) ?? beside.deletingLastPathComponent().appendingPathComponent(beside.lastPathComponent + " Print.\(ext)")
        if !(action == "pdf" ? ["pdf"] : ["jpg", "jpeg"]).contains(out.pathExtension.lowercased()) { out.appendPathExtension(ext) }
        let r = try ModuleTools.wrap { try PrintRenderer(s, photos) { p in (try? PhotoRef.resolve(p)).flatMap { r in (try? r.settings()).map { SlidePhoto(r.item, $0) } } } }
        r.jpegQuality = q
        if action == "pdf" || r.pages == 1 {
            let e = try ExportArguments.existing(a)
            guard e != .skip else { throw AgentError.badArgument("“existing” is rename or replace.") }
            out = ExportArguments.place(out, e) ?? out
        }
        let made = try ModuleTools.wrap {
            action == "pdf" ? try PrintExport.pdf(r, to: out, cancelled: { Task.isCancelled }) : try PrintExport.jpeg(r, quality: q, to: out, cancelled: { Task.isCancelled })
        }
        var o: [String: JSON] = [made.url.pathExtension.isEmpty ? "folder" : action: .string(made.url.path), "pages": .number(Double(made.pages)),
                                 "paper": .string("\(s.paperWidth.formatted()) x \(s.paperHeight.formatted()) in")]
        var warnings = s.style == .picture && s.overlaps ? ["Some cells lie over one another."] : []
        let printed = Set(photos.map(\.item.id.path) + s.cells.compactMap(\.photo)), strange = Set((s.offsets + s.cells.flatMap(\.offsets)).compactMap(\.photo)).subtracting(printed)
        if !strange.isEmpty { warnings.append("These have an offset and aren't printed: \(strange.sorted().joined(separator: ", ")).") }
        if !s.zoomToFill, !s.offsets.isEmpty || s.cells.contains(where: { !$0.offsets.isEmpty }) { warnings.append("Offsets do nothing without zoomToFill.") }
        if !warnings.isEmpty { o["warning"] = .string(warnings.joined(separator: " ")) }
        if !made.failed.isEmpty { o["leftOut"] = .array(made.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }
}
