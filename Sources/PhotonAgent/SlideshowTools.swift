import CoreGraphics
import Foundation
import PhotonCore

/// `slideshow`: Lightroom's Slideshow module, exported, and its templates.
///
///     photon-cli slideshow pdf ~/shoot --template "Crop To Fill" --out ~/Desktop/listing.pdf
///     photon-cli slideshow jpeg ~/shoot --set '{"caption":"filename","intro":{"on":true,"text":"12 Maple St"}}'
enum SlideshowTools {
    /// Swapped by the tests.
    nonisolated(unsafe) static var store = SlideshowTemplateStore()

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["pdf", "jpeg", "video", "templates", "show", "save", "delete"]

    static let all: [Tool] = [
        Tool(name: "photon_slideshow", command: "slideshow",
             summary: "Lightroom's Slideshow module. pdf: photos (with their Photon edits) as a PDF, a page a slide. jpeg: the same as numbered JPEGs in a new folder. video: the show as an H.264 movie (.mp4) with its fades, Pan and Zoom, title screens and music. templates: Photon's own (Caption and Rating, Crop To Fill, Default, Exif Metadata, Widescreen) and the user's. show: every setting of a template. save: a template under `name`, from `template` with `set`. delete: one of the user's (to the Trash). Playing one is the app's: ⌘Return.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "photos": prop(["array", "string"], "pdf, jpeg, video: photos or folders, in the order to show them.", ["items": ["type": "string"]]),
                "template": prop("string", "The template to use (default: Default)."),
                "set": prop("object", "Settings to change, by the names `show` lists: {\"zoomToFill\": true, \"caption\": \"filename\", \"background\": {\"r\":0,\"g\":0,\"b\":0}, \"intro\": {\"on\": true, \"text\": \"12 Maple St\"}}. Margins and sizes are px on a slide 1080 high."),
                "name": prop("string", "save, delete, show: the template's name."),
                "out": prop("string", "The PDF or .mp4, or the folder for the JPEGs (default: “Slideshow” beside the photos' folder)."),
                "size": prop("string", "Slide size in px, WxH (default 1920x1080; a video 4096x2304 at most)."),
                "quality": prop("integer", "pdf, jpeg: JPEG quality, 1–100 (default 90)."),
                "fps": prop("number", "video: frames a second, 1–60 (default 30)."),
                "existing": prop("string", "pdf, video: rename (default) numbers the new file when `out` is there; replace.", ["enum": ["rename", "replace"]]),
             ], required: ["action"], positionals: ["action", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    private static func template(_ n: String) throws -> SlideshowTemplate { try ModuleTools.template(n, store) }
    private static func settings(_ a: Arguments) throws -> Slideshow { try ModuleTools.settings(a, store, base: "Default") }

    private static func json(_ s: Slideshow) throws -> JSON { try JSON(encoding: s) }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        switch action {
        case "templates":
            return ToolOutput(["templates": .array((Slideshow.builtIns + store.list()).map { ["name": .string($0.name), "builtIn": .bool($0.isBuiltIn)] })])
        case "show":
            let t = try template(try a.optString("name") ?? a.optString("template") ?? "Default")
            return ToolOutput(["name": .string(t.name), "builtIn": .bool(t.isBuiltIn), "settings": try json(t.settings)])
        case "save":
            let t = try wrap { try store.save(try a.string("name"), try settings(a)) }
            return ToolOutput(["name": .string(t.name), "settings": try json(t.settings)])
        case "delete":
            let n = try a.string("name")
            try wrap { try store.delete(n) }
            return ToolOutput(["deleted": .string(n)])
        case "pdf", "jpeg", "video": break
        default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }

        let s = try settings(a), paths = a.has("photos") ? try a.strings("photos") : []
        guard !paths.isEmpty else { throw AgentError.badArgument("Name the photos or a folder of them.") }
        let (photos, beside) = try ModuleTools.photos(paths)
        var size = CGSize(width: 1920, height: 1080)
        if let z = try a.optString("size") {
            let n = z.lowercased().split(whereSeparator: { "x×".contains($0) }).compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 2, n.allSatisfy(SlideshowExport.sides.contains) else { throw AgentError.badArgument("size is WxH, 100…8192 px each: 1920x1080.") }
            size = CGSize(width: n[0].rounded(), height: n[1].rounded())
        }
        let q = try a.optInt("quality") ?? 90
        guard (1...100).contains(q) else { throw AgentError.badArgument("quality is 1…100.") }
        let pdf = action == "pdf", ext = pdf ? "pdf" : action == "video" ? "mp4" : nil
        let fps = try a.optDouble("fps") ?? 30
        guard (1...60).contains(fps) else { throw AgentError.badArgument("fps is 1…60.") }
        var out = try a.optString("out").map(Operations.path) ?? beside.deletingLastPathComponent().appendingPathComponent(beside.lastPathComponent + " Slideshow" + (ext.map { "." + $0 } ?? ""))
        if let ext {
            if out.pathExtension.lowercased() != ext { out.appendPathExtension(ext) }
            let e = try ExportArguments.existing(a)
            guard e != .skip else { throw AgentError.badArgument("“existing” is rename or replace.") }
            out = ExportArguments.place(out, e) ?? out
        }
        let made = try wrap {
            switch action {
            case "pdf": try SlideshowExport.pdf(s, photos, size: size, quality: q, to: out, cancelled: { Task.isCancelled })
            case "video": try SlideshowExport.video(s, photos, size: size, frameRate: fps, to: out, cancelled: { Task.isCancelled })
            default: try SlideshowExport.jpegs(s, photos, size: size, quality: q, to: out, cancelled: { Task.isCancelled })
            }
        }
        var o: [String: JSON] = [ext == nil ? "folder" : pdf ? "pdf" : "video": .string(made.url.path), "slides": .number(Double(made.slides)), "size": .string("\(Int(size.width))x\(Int(size.height))")]
        if ext == "mp4" { o["seconds"] = .number((SlideshowExport.videoLength(s, photos: photos.count - made.failed.count) * 100).rounded() / 100) }
        if !made.failed.isEmpty { o["leftOut"] = .array(made.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }

    private static func wrap<T>(_ body: () throws -> T) throws -> T { try ModuleTools.wrap(body) }
}
