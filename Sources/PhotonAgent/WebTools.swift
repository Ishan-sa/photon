import Foundation
import PhotonCore

/// `web`: Lightroom's Web module, a gallery as a folder for a website, and its templates.
///
///     photon-cli web export ~/shoot --template "Track Gallery" --set '{"siteTitle":"12 Maple St"}' --out ~/Desktop/maple
enum WebTools {
    /// Swapped by the tests.
    nonisolated(unsafe) static var store = WebTemplateStore()

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["export", "templates", "show", "save", "delete"]

    static let all: [Tool] = [
        Tool(name: "photon_web", command: "web",
             summary: "Lightroom's Web module. export: photos (with their Photon edits) as a gallery in a new folder, to put on a website or send: index.html, which needs nothing from the internet, and a large JPEG and a thumbnail of each. Where photos were taken is never included. It isn't uploaded. templates: Photon's own (Classic, Grid, Square and Track Gallery) and the user's. show: every setting of a template. save: a template under `name`, from `template` with `set`. delete: one of the user's (to the Trash).",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "photos": prop(["array", "string"], "export: photos or folders, in the order to show them.", ["items": ["type": "string"]]),
                "template": prop("string", "The template to use (default: Grid Gallery)."),
                "set": prop("object", "Settings to change, by the names `show` lists: {\"siteTitle\": \"12 Maple St\", \"collectionDescription\": \"…\", \"contactInfo\": \"Jo Lee\", \"link\": \"jo@studio.com\", \"title\": \"filename\", \"largeSize\": 1600, \"metadata\": \"copyrightOnly\"}."),
                "name": prop("string", "save, delete, show: the template's name."),
                "out": prop("string", "The new folder (default: “Web” beside the photos' folder). One that's there already stays: the new one is numbered."),
             ], required: ["action"], positionals: ["action", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: run),
    ]

    private static func json(_ s: WebGallery) throws -> JSON { try JSON(encoding: s) }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        switch action {
        case "templates":
            return ToolOutput(["templates": .array((WebGallery.builtIns + store.list()).map { ["name": .string($0.name), "builtIn": .bool($0.isBuiltIn)] })])
        case "show":
            let t = try ModuleTools.template(try a.optString("name") ?? a.optString("template") ?? "Grid Gallery", store)
            return ToolOutput(["name": .string(t.name), "builtIn": .bool(t.isBuiltIn), "settings": try json(t.settings)])
        case "save":
            let t = try ModuleTools.wrap { try store.save(try a.string("name"), try ModuleTools.settings(a, store, base: "Grid Gallery")) }
            return ToolOutput(["name": .string(t.name), "settings": try json(t.settings)])
        case "delete":
            let n = try a.string("name")
            try ModuleTools.wrap { try store.delete(n) }
            return ToolOutput(["deleted": .string(n)])
        case "export": break
        default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }
        let g = try ModuleTools.settings(a, store, base: "Grid Gallery"), paths = a.has("photos") ? try a.strings("photos") : []
        guard !paths.isEmpty else { throw AgentError.badArgument("Name the photos or a folder of them.") }
        let (photos, beside) = try ModuleTools.photos(paths)
        let out = try a.optString("out").map(Operations.path) ?? beside.deletingLastPathComponent().appendingPathComponent(beside.lastPathComponent + " Web")
        let made = try ModuleTools.wrap { try WebGalleryMaker(g).export(photos, to: out, cancelled: { Task.isCancelled }) }
        var o: [String: JSON] = ["folder": .string(made.url.path), "page": .string(made.url.appendingPathComponent("index.html").path), "photos": .number(Double(made.photos))]
        if !made.failed.isEmpty { o["leftOut"] = .array(made.failed.map { ["photo": .string($0.photo.path), "why": .string($0.why)] }) }
        return ToolOutput(.object(o))
    }
}
