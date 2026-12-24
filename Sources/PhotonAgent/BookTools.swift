import Foundation
import PhotonCore

/// `book`: Lightroom's Book module: a photo book as a PDF or JPEGs, and the books saved in the app.
///
///     photon-cli book pdf ~/shoot --size largeLandscape --auto mixed --title "12 Maple St" --out ~/Desktop/maple.pdf
enum BookTools {
    /// Swapped by the tests.
    nonisolated(unsafe) static var store = ModuleTemplateStore<Book>()

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    private static func words(_ all: [String]) -> [String: JSON] { ["enum": .array(all.map { .string($0) })] }

    static let actions = ["pdf", "jpeg", "books", "show", "save", "delete"]

    static let all: [Tool] = [
        Tool(name: "photon_book", command: "book",
             summary: "Lightroom's Book module. pdf: a photo book from photos (with their Photon edits), laid out by `auto`, or a saved one by `name`; the PDF has the bleed and marks where to cut. jpeg: its pages as numbered JPEGs in a new folder. books: the saved ones. show: one, with every page. save: a book under `name`, from `photos` with `auto`, or another saved one named in `from`, with `set`. delete: one of them (to the Trash). It isn't sent to a printer.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", words(actions)),
                "photos": prop(["array", "string"], "Photos or folders, in the order of the pages.", ["items": ["type": "string"]]),
                "name": prop("string", "A saved book."),
                "from": prop("string", "save: the saved book to start from."),
                "size": prop("string", "Page size (default standardLandscape, 10×8 in).", words(Book.Size.allCases.map(\.rawValue))),
                "auto": prop("string", "How the photos are laid out (default onePerPage).", words(Book.Auto.allCases.map(\.rawValue))),
                "title": prop("string", "Words on the front cover."),
                "set": prop("object", "Settings to change, by the names `show` lists: {\"cover\": false, \"bleed\": 0, \"photoText\": \"filename\", \"pageNumbers\": \"corner\", \"resolution\": 240}. `pages` replaces every page: [{\"layout\": \"twoAcross\", \"cells\": [\"/a.jpg\", {\"photo\": \"/b.jpg\", \"zoom\": 1.5, \"x\": -1}]}, {\"layout\": \"text\", \"text\": \"…\"}]. Layouts: \(Book.Layout.allCases.map(\.rawValue).joined(separator: ", "))."),
                "out": prop("string", "The PDF, or the folder for the JPEGs (default: “Book” beside the photos' folder)."),
                "existing": prop("string", "pdf: rename (default) numbers the new file when `out` is there; replace.", ["enum": ["rename", "replace"]]),
             ], required: ["action"], positionals: ["action", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    private static func book(_ n: String) throws -> Book {
        guard let t = store.named(n) else { throw AgentError.notFound("There's no book “\(n)”. \(store.list().isEmpty ? "None are saved." : "There are: \(store.list().map { "“\($0.name)”" }.joined(separator: ", ")).")") }
        return t.settings
    }
    private static func pick<T: RawRepresentable & CaseIterable>(_ a: Arguments, _ k: String, _ t: T.Type) throws -> T? where T.RawValue == String {
        guard let s = try a.optString(k) else { return nil }
        guard let v = T.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else { throw AgentError.badArgument("\(k) is \(T.allCases.map(\.rawValue).joined(separator: ", ")), not “\(s)”.") }
        return v
    }

    /// The book asked for, and the folder its photos are in.
    private static func made(_ a: Arguments, from: String?) throws -> (Book, URL?) {
        var b = try from.map(book) ?? Book(), beside: URL?, set = [String: Any]()
        if let v = a.raw["set"], !v.isNull {
            let j = try v.string.map { t in try (try? JSON.parse(t)) ?? { throw AgentError.badArgument("“set” is a JSON object.") }() } ?? v
            guard let o = (try? JSONSerialization.jsonObject(with: Data(j.serialized().utf8))) as? [String: Any] else { throw AgentError.badArgument("“set” is a JSON object.") }
            set = o
        }
        // the size and covers first: the layout goes by them
        let pages = set.removeValue(forKey: "pages")
        b = try ModuleTools.wrap { try b.merging(set) }
        if let s = try pick(a, "size", Book.Size.self) { b.size = s }
        let auto = try pick(a, "auto", Book.Auto.self), title = try a.optString("title")
        let paths = a.has("photos") ? try a.strings("photos") : []
        if !paths.isEmpty {
            let (photos, folder) = try ModuleTools.photos(paths)
            beside = folder
            let tall = auto == .twoPerPage ? Set(photos.filter { ($0.aspect ?? 1) < 1 }.map(\.item.id.path)) : []
            b.autoLayout(photos.map(\.item.id.path), auto ?? .onePerPage, title: title ?? "") { tall.contains($0) }
        } else {
            if auto != nil { throw AgentError.badArgument("auto lays out photos: name some.") }
            if let title { guard b.isCover(0) else { throw AgentError.badArgument("title is the front cover's, and the book has none.") }; b.pages[0].text = title; if !b.pages[0].layout.hasText { b.pages[0].setLayout(.title) } }
        }
        if let pages {
            b = try ModuleTools.wrap { try b.merging(["pages": pages]) }
            for i in b.pages.indices { for k in b.pages[i].cells.indices { if let p = b.pages[i].cells[k].photo { b.pages[i].cells[k].photo = try PhotoRef.resolve(p).item.id.path } } }
        }
        return (b, beside)
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        switch action {
        case "books":
            return ToolOutput(["books": .array(store.list().map { ["name": .string($0.name), "pages": .number(Double($0.settings.pages.count)), "size": .string($0.settings.size.rawValue)] })])
        case "show":
            let n = try a.string("name")
            return ToolOutput(["name": .string(n), "settings": try JSON(encoding: try book(n))])
        case "save":
            let (b, _) = try made(a, from: try a.optString("from")), t = try ModuleTools.wrap { try store.save(try a.string("name"), b) }
            return ToolOutput(["name": .string(t.name), "pages": .number(Double(b.pages.count))])
        case "delete":
            let n = try a.string("name")
            try ModuleTools.wrap { try store.delete(n) }
            return ToolOutput(["deleted": .string(n)])
        case "pdf", "jpeg": break
        default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }
        let name = try a.optString("name"), (b, beside) = try made(a, from: name)
        guard !b.pages.isEmpty else { throw AgentError.badArgument("Name the photos or a folder of them, or a saved book with `name`.") }
        let near = beside ?? b.photos.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath), pdf = action == "pdf"
        var out = try a.optString("out").map(Operations.path) ?? near.deletingLastPathComponent().appendingPathComponent((name ?? near.lastPathComponent) + (name == nil ? " Book" : "") + (pdf ? ".pdf" : ""))
        if pdf {
            if out.pathExtension.lowercased() != "pdf" { out.appendPathExtension("pdf") }
            let e = try ExportArguments.existing(a)
            guard e != .skip else { throw AgentError.badArgument("“existing” is rename or replace.") }
            out = ExportArguments.place(out, e) ?? out
        }
        var known: [String: SlidePhoto] = [:]
        for p in b.photos { if let r = try? PhotoRef.resolve(p) { known[p] = SlidePhoto(r.item, try r.settings()) } }
        let have = known
        let r = try ModuleTools.wrap { try BookRenderer(b) { have[$0] } }
        let m = try ModuleTools.wrap { pdf ? try r.pdf(to: out, cancelled: { Task.isCancelled }) : try r.jpegs(to: out, cancelled: { Task.isCancelled }) }
        var o: [String: JSON] = [pdf ? "pdf" : "folder": .string(m.url.path), "pages": .number(Double(m.pages)), "size": .string(b.size.label)]
        if !m.failed.isEmpty { o["leftOut"] = .array(m.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }
}
