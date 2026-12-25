import Foundation
import PhotonCore

/// Photo ▸ Edit In and Settings ▸ External Editing (Lightroom Classic) for agents.
///
///     photon-cli edit-in a.ARW                                     makes a-Edit.tif beside it, stacked; opens nothing
///     photon-cli edit-in a.jpg --what copy
///     photon-cli edit-in a.ARW --preset "Affinity 8-bit" --open    and opens it in the preset's program
///     photon-cli external-editors save --name "Affinity 8-bit" --app "/Applications/Affinity Photo.app" --bits 8 --format psd
enum ExternalEditTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// The tests' own file; the app's otherwise.
    static func store() -> ExternalEditingStore { ExternalEditingStore() }

    private static let fileOptions: [String: JSON] = [
        "format": prop("string", "The copy's File Format (default tiff).", ["enum": .array(ExternalFileOptions.Format.allCases.map { .string($0.rawValue) })]),
        "color_space": prop("string", "proPhotoRGB (default), adobeRGB, displayP3 or sRGB.", ["enum": ["proPhotoRGB", "adobeRGB", "displayP3", "sRGB"]]),
        "bits": prop("integer", "Bit Depth: 16 (default) or 8 bits/component. A JPEG has 8.", ["enum": [8, 16]]),
        "resolution": prop("number", "Pixels per inch written in the file (default 240)."),
        "compression": prop("string", "TIFF only (default none).", ["enum": ["none", "lzw", "zip"]]),
        "quality": prop("integer", "JPEG only, 0–100 (default 100)."),
        "naming": prop("string", "File Naming template (default “{name}-Edit”); the tokens are export's."),
    ]

    static let all: [Tool] = [
        Tool(name: "photon_edit_in", command: "edit-in",
             summary: """
             Photo ▸ Edit In (Lightroom Classic): makes the file another program edits, beside the original, with its rating, flag, label and keywords, and stacks it on top of the original. \
             what: copy-with-adjustments (default; a flat TIFF, PSD or JPEG with Photon's edits), copy (the original file again, its edits beside it) or original (makes nothing). \
             A camera RAW only ever goes as copy-with-adjustments. Without `open` nothing is started: the path is returned. With `open`, the program of `app` or `preset` (default: the Additional External Editor) opens it.
             """,
             properties: [
                "photo": prop("string", "Path to a photo, or a virtual copy's id."),
                "what": prop("string", "What to edit.", ["enum": .array(ExternalEditWhat.allCases.map { .string($0.rawValue) })]),
                "preset": prop("string", "A saved preset's name: its file options (the options given here win), and its program for `open`."),
                "app": prop("string", "The program's path (/Applications/….app), for `open`."),
                "stack": prop("boolean", "Stack With Original (default: the setting, on until changed)."),
                "open": prop("boolean", "Start the program with the file. Only then is anything started."),
             ].merging(fileOptions) { a, _ in a },
             required: ["photo"], positionals: ["photo"], aliases: [:], run: editIn),
        Tool(name: "photon_external_editors", command: "external-editors",
             summary: """
             Settings ▸ External Editing: list (default) the editor on ⌘E (Compose unless changed), the additional one on ⌥⌘E and the saved presets; \
             primary and additional set those (`app` with file options, or `preset`; `clear` puts back Compose, or none); save makes or changes a preset; delete removes one. `stack` alone sets Stack With Original. Starts nothing.
             """,
             properties: [
                "action": prop("string", "What to do.", ["enum": ["list", "primary", "additional", "save", "delete"]]),
                "name": prop("string", "save, delete: the preset's name."),
                "app": prop("string", "The program's path (/Applications/….app)."),
                "preset": prop("string", "primary, additional: use this preset."),
                "clear": prop("boolean", "primary: Compose again. additional: none."),
                "stack": prop("boolean", "Stack With Original."),
             ].merging(fileOptions) { a, _ in a },
             required: [], positionals: ["action"], aliases: [:], run: editors),
    ]

    private static func options(_ a: Arguments, over base: ExternalFileOptions = ExternalFileOptions()) throws -> ExternalFileOptions {
        var o = base
        if let s = try a.optString("format") {
            guard let f = ExternalFileOptions.Format(rawValue: s.lowercased()) else { throw AgentError.badArgument("The format is tiff, psd or jpeg, not “\(s)”.") }
            o.format = f
        }
        if let s = try a.optString("color_space") {
            guard let p = ExportOptions.ColorProfile.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else { throw AgentError.badArgument("color_space is proPhotoRGB, adobeRGB, displayP3 or sRGB, not “\(s)”.") }
            o.colorSpace = p
        }
        if let b = try a.optInt("bits") {
            guard b == 8 || b == 16 else { throw AgentError.badArgument("bits is 8 or 16.") }
            o.bitDepth = b
        }
        if let r = try a.optDouble("resolution") {
            guard (1...30_000).contains(r) else { throw AgentError.badArgument("resolution is 1–30000 pixels per inch.") }
            o.resolution = r
        }
        if let s = try a.optString("compression") {
            guard let c = ExternalFileOptions.Compression(rawValue: s.lowercased()) else { throw AgentError.badArgument("compression is none, lzw or zip.") }
            o.compression = c
        }
        if let q = try a.optInt("quality") {
            guard (0...100).contains(q) else { throw AgentError.badArgument("quality is 0–100.") }
            o.quality = q
        }
        if let n = try a.optString("naming") {
            let t = FileNameTemplate(n)
            if let p = t.problem { throw AgentError.badArgument(p) }
            o.naming = t
        }
        return o
    }

    private static func json(_ o: ExternalFileOptions) -> JSON {
        .object(["format": .string(o.format.rawValue), "colorSpace": .string(o.colorSpace.rawValue), "bits": .number(Double(o.bits)), "resolution": .number(o.resolution),
                 "compression": .string(o.compression.rawValue), "quality": .number(Double(o.quality)), "naming": .string(o.naming.pattern)])
    }
    private static func json(_ e: ExternalEditor?) -> JSON {
        guard let e else { return .null }
        return .object(["name": .string(e.name), "app": .string(e.app.path), "options": json(e.options), "summary": .string(e.options.summary)])
    }

    private static func preset(_ n: String, _ s: ExternalEditingSettings) throws -> ExternalEditor {
        guard let p = s.preset(named: n) else {
            throw AgentError.notFound("There's no preset “\(n)” (\(s.presets.isEmpty ? "none are saved" : s.presets.map(\.name).joined(separator: ", "))).")
        }
        return p
    }

    static func editIn(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let s = store().load()
        let what: ExternalEditWhat
        if let w = try a.optString("what") {
            guard let x = ExternalEditWhat(rawValue: w.lowercased()) else { throw AgentError.badArgument("what is copy-with-adjustments, copy or original, not “\(w)”.") }
            what = x
        } else { what = .copyWithAdjustments }
        var editor = try a.optString("preset").map { try preset($0, s) } ?? s.additional
        if let p = try a.optString("app") { editor = ExternalEditor(app: try ExternalApp(bundle: Operations.path(p)), options: editor?.options ?? ExternalFileOptions()) }
        let open = try a.bool("open")
        // before anything is written
        if open, editor == nil { throw AgentError.badArgument("open needs a program: `app`, a `preset`, or the Additional External Editor (external-editors additional --app …).") }
        let o = try options(a, over: editor?.options ?? ExternalFileOptions())
        let e = try ref.settings(), stack = a.has("stack") ? try a.bool("stack") : s.stackWithOriginal, item = ref.item
        let made = try await Task.detached(priority: .userInitiated) {
            try ExternalEdit.prepareAndSave(item, settings: e, what: what, options: o, stack: stack)
        }.value
        var fields: [String: JSON] = ["file": .string(made.file.path), "what": .string(what.rawValue), "stacked": .bool(made.original?.stack != nil), "opened": .bool(false)]
        if what == .copyWithAdjustments { fields["options"] = json(o) }
        if open, let app = editor?.app {
            try await ExternalEditing.launcher.open([made.file], with: app)
            fields["opened"] = .bool(true); fields["app"] = .string(app.path)
        }
        return ToolOutput(Operations.result(ref, fields))
    }

    static func editors(_ a: Arguments) throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list"
        let stack = a.has("stack") ? try a.bool("stack") : nil
        func editor(_ s: ExternalEditingSettings, now: ExternalEditor?) throws -> ExternalEditor? {
            if try a.bool("clear") { return nil }
            if let n = try a.optString("preset") { return try preset(n, s) }
            if let p = try a.optString("app") { return ExternalEditor(app: try ExternalApp(bundle: Operations.path(p)), options: try options(a, over: now?.options ?? ExternalFileOptions())) }
            guard var e = now else { throw AgentError.badArgument("Name the program (`app`), a `preset`, or `clear`.") }
            e.options = try options(a, over: e.options)
            return e
        }
        var s = store().load()
        if action != "list" || stack != nil {
            s = try store().change { s in
                if let stack { s.stackWithOriginal = stack }
                switch action {
                case "list": break
                case "primary": s.primary = try editor(s, now: s.primary)
                case "additional": s.additional = try editor(s, now: s.additional)
                case "save":
                    let n = try a.string("name"), had = s.preset(named: n)
                    guard var p = try editor(s, now: had) else { throw AgentError.badArgument("save needs a program (`app`).") }
                    if try a.optString("preset") != nil { p.id = UUID(); p.options = try options(a, over: p.options) }
                    p.name = n
                    try s.save(p)
                case "delete":
                    let id = try preset(try a.string("name"), s).id
                    s.presets.removeAll { $0.id == id }
                default: throw AgentError.badArgument("The action is list, primary, additional, save or delete, not “\(action)”.")
                }
            }
        }
        return ToolOutput(.object(["primary": s.primary == nil ? "Compose" : json(s.primary), "additional": json(s.additional),
                                   "presets": .array(s.presets.map { json($0) }), "stackWithOriginal": .bool(s.stackWithOriginal)]))
    }
}
