import Foundation
import PhotonCore

/// `photon-cli doc action list | show <name> | run <name> <doc|photo|folder…> | save <name> <steps> | delete <name>`
/// and the `photon_doc_action` MCP tool: Photoshop's Actions, shared with the app's Actions panel
/// (Application Support/Photon/Actions.json, or `actions` <file>).
enum DocActionTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// The store used when `actions` isn't given (tests point it elsewhere).
    nonisolated(unsafe) static var storeURL: URL = {
        if let p = ProcessInfo.processInfo.environment["PHOTON_ACTIONS_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return DocActionStore.defaultURL
    }()

    static let all: [Tool] = [
        Tool(name: "photon_doc_action", command: "doc action",
             summary: """
             Photoshop's Actions (the app's Actions panel, ⌥F9): recorded lists of document commands — new adjustment/fill/pixel layers with their settings, layer properties (blend, opacity, styles, smart filters, masks…), select/duplicate/delete/move layers, Image Size (width only keeps the aspect), Canvas Size, rotate/flip, Flatten, Merge/Stamp Visible, Export. verb: list (every action with its steps), show <name>, run <name> <inputs…> (like File ▸ Automate ▸ Batch: .photon documents are played and saved in place; photos become documents — saved beside them, or with out only exported — and the action plays; out = a folder for the exports: the action's Export steps, or one flattened file per input when it has none), save <name> with steps (words such as "adjust levels; set opacity=60", or a JSON array of steps as show prints them, or a file holding it) to add or replace an action, delete <name>. Steps that are unticked in the app are skipped.
             """,
             properties: [
                "verb": prop("string", "list, show, run, save, delete, or droplet: File ▸ Automate ▸ Create Droplet, an app that plays the action on what is dropped on it.", ["enum": ["list", "show", "run", "save", "delete", "droplet"]]),
                "name": prop("string", "The action's name (or id). run also takes a droplet: its action and settings, and what is given here on top of them."),
                "inputs": prop(["array", "string"], "run: .photon documents, photos, or folders of them. droplet: where to save the app.", ["items": ["type": "string"]]),
                "out": prop("string", "run, droplet (as are all of these to log): a folder for the exports."),
                "format": prop("string", "run: the per-file export without an Export step: jpeg (default), png, tiff or heic."),
                "quality": prop("integer", "run: 1–100 (default 90)."),
                "size": prop("integer", "run: the exports' long edge in px."),
                "save": prop("boolean", "run: also keep photos as .photon documents when exporting to out."),
                "subfolders": prop("boolean", "Include All Subfolders of the folders given."),
                "naming": prop(["array", "string"], "File Naming: up to six parts, each any text or one of: \(BatchNaming.parts.joined(separator: "; ")). “3 digit serial” and “yyyymmdd” do. Default: Document Name.", ["items": ["type": "string"]]),
                "serial": prop("integer", "The first file's serial number (default 1)."),
                "stop": prop("boolean", "Stop at the first file that fails, instead of going on."),
                "log": prop("string", "Log Errors to File: a text file they are added to."),
                "steps": prop(["array", "string"], "save: the steps, each as words — \(wordsHelp) — or JSON as show prints them (an array, or a file holding it).", ["items": ["type": ["string", "object"]]]),
                "actions": prop("string", "The actions file (default: the app's, Application Support/Photon/Actions.json)."),
             ], required: ["verb"], positionals: ["verb", "name", "inputs"], aliases: ["doc": "inputs", "docs": "inputs"], run: run),
    ]

    static func describe(_ s: DocActionStep, index: Int) throws -> JSON {
        var o: [String: JSON] = ["index": .number(Double(index)), "title": .string(s.title), "summary": .string(s.command.summary),
                                 "enabled": .bool(s.enabled)]
        o["command"] = try JSON(encoding: s.command)
        return .object(o)
    }

    static func describe(_ a: DocAction, steps: Bool) throws -> JSON {
        var o: [String: JSON] = ["name": .string(a.name), "id": .string(a.id.uuidString), "stepCount": .number(Double(a.steps.count))]
        if steps { o["steps"] = .array(try a.steps.enumerated().map { try describe($1, index: $0) }) }
        else { o["summary"] = .array(a.steps.map { .string(($0.enabled ? "" : "(off) ") + $0.title) }) }
        return .object(o)
    }

    static func find(_ name: String, in actions: [DocAction]) throws -> DocAction {
        guard let a = DocActionStore.find(name, in: actions) else {
            throw AgentError.notFound("No action “\(name)”. There are: \(actions.map(\.name).joined(separator: ", ")).")
        }
        return a
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let url = try a.optString("actions").map(Operations.path) ?? storeURL
        var actions = DocActionStore.load(from: url)
        let verb = try a.string("verb").lowercased()
        switch verb {
        case "list":
            return ToolOutput(["actions": .array(try actions.map { try describe($0, steps: false) }), "file": .string(url.path)])

        case "show":
            let act = try find(try a.string("name"), in: actions)
            return ToolOutput(try describe(act, steps: true))

        case "delete":
            let act = try find(try a.string("name"), in: actions)
            actions = try DocActionStore.update(url) { list in
                if let i = list.firstIndex(where: { $0.id == act.id }) ?? list.firstIndex(where: { $0.name == act.name }) { list.remove(at: i) }
            }.actions
            return ToolOutput(["deleted": .string(act.name), "actions": .array(actions.map { .string($0.name) })])

        case "save":
            let name = try a.string("name")
            let steps = try parseSteps(a)
            let act = try DocActionStore.update(url) { list -> DocAction in
                var act = DocActionStore.find(name, in: list) ?? DocAction(name: name)
                act.steps = steps
                if let i = list.firstIndex(where: { $0.id == act.id }) { list[i] = act } else { list.append(act) }
                return act
            }.result
            return ToolOutput(try describe(act, steps: true))

        case "run":
            let name = try a.string("name")
            let made = Droplet.settings(at: Operations.path(name)) == nil ? nil : try Droplet(at: Operations.path(name))
            let act = try made?.action ?? find(name, in: actions)
            let paths = try a.strings("inputs").map(Operations.path)
            guard !paths.isEmpty else { throw AgentError.badArgument("run needs inputs: .photon documents, photos or folders.") }
            for p in paths where !FileManager.default.fileExists(atPath: p.path) { throw AgentError.notFound("No file at \(p.path).") }
            let o = try options(a, made?.options)
            let inputs = DocActionBatch.inputs(paths, subfolders: o.subfolders)
            guard !inputs.isEmpty else { throw AgentError.badArgument("No photos or .photon documents in \(paths.map(\.lastPathComponent).joined(separator: ", ")).") }
            let results = DocActionBatch.run(act, inputs: inputs, options: o)
            let rows: [JSON] = results.map { r in
                var x: [String: JSON] = ["input": .string(r.input.path), "outputs": .array(r.outputs.map { .string($0.path) })]
                if let d = r.document {
                    x["document"] = .string(d.path)
                    if let doc = try? DocumentPackage(directory: d).read() {
                        x["canvas"] = DocOperations.canvasJSON(doc.canvas)
                        x["stack"] = DocOperations.stack(doc)
                    }
                }
                if !r.notes.isEmpty { x["notes"] = .array(r.notes.map { .string($0) }) }
                if let e = r.error { x["error"] = .string(e) }
                return .object(x)
            }
            let failed = results.filter { $0.error != nil }.count
            return ToolOutput(["action": .string(act.name), "done": .number(Double(results.count - failed)),
                               "failed": .number(Double(failed)), "left": .number(Double(inputs.count - results.count)), "results": .array(rows)])

        case "droplet":
            let act = try find(try a.string("name"), in: actions)
            let to = try a.strings("inputs")
            guard to.count == 1 else { throw AgentError.badArgument("droplet needs one place to save the app, e.g. ~/Desktop/Web.app.") }
            let app = try Droplet(action: act, options: options(a, nil)).write(to: Operations.path(to[0]))
            return ToolOutput(["droplet": .string(app.path), "action": .string(act.name)])

        default:
            throw AgentError.badArgument("verb is list, show, run, save, delete or droplet.")
        }
    }

    /// Batch's settings: what is given, on top of a droplet's own.
    private static func options(_ a: Arguments, _ base: DocActionBatch.Options?) throws -> DocActionBatch.Options {
        var o = base ?? DocActionBatch.Options()
        if let out = try a.optString("out").map(Operations.path) { o.folder = out }
        if a.has("format") || base == nil { o.format = try DocOperations.format(a, out: nil, default: .jpeg) }
        if let q = try a.optInt("quality") { o.quality = q }
        guard (1...100).contains(o.quality) else { throw AgentError.badArgument("“quality” is 1…100.") }
        if let s = try a.optInt("size") { o.longEdge = s }
        if a.has("save") { o.saveDocuments = try a.bool("save") }
        if base == nil, o.folder == nil { o.saveDocuments = true }
        if a.has("subfolders") { o.subfolders = try a.bool("subfolders") }
        if a.has("naming") {
            o.naming = try a.strings("naming").map(BatchNaming.part)
            guard (1...6).contains(o.naming.count) else { throw AgentError.badArgument("“naming” takes one to six parts.") }
        }
        if let n = try a.optInt("serial") { o.serial = n }
        guard o.serial >= 0 else { throw AgentError.badArgument("“serial” is 0 or more.") }
        if a.has("stop") { o.stopsForErrors = try a.bool("stop") }
        if let l = try a.optString("log").map(Operations.path) { o.errorLog = l }
        return o
    }

    static let wordsHelp = "adjust <kind> [key=value…] (a new adjustment layer, e.g. adjust hueSaturation saturation=-40), fill <#hex>, new-layer, select <layer name>|top|bottom, duplicate, delete, set key=value… (opacity, fill, blend, visible, name, clipped on the current layer), image-size <width> [height] [ppi=…], canvas-size <w> <h> [anchor], rotate 90|180|270, flip horizontal|vertical, flatten, merge-visible, stamp-visible, export <jpeg|png|tiff|heic> [quality] [long edge], stop <message>"

    /// One step from words (`adjust levels`, `set opacity=60 blend=multiply`, `image-size 2048`…).
    static func parseWords(_ text: String) throws -> DocActionCommand {
        let w = text.split(separator: " ").map(String.init)
        guard let verb = w.first?.lowercased() else { throw AgentError.badArgument("An empty step.") }
        let rest = Array(w.dropFirst())
        func kv(_ xs: [String]) -> [String: String] {
            Dictionary(xs.compactMap { x -> (String, String)? in
                let p = x.split(separator: "=", maxSplits: 1).map(String.init)
                return p.count == 2 ? (p[0], p[1]) : nil
            }, uniquingKeysWith: { $1 })
        }
        func int(_ i: Int) -> Int? { i < rest.count ? Int(rest[i]) : nil }
        switch verb {
        case "adjust", "adjustment":
            guard let k = rest.first.flatMap({ n in Adjustment.Kind.allCases.first { $0.rawValue.lowercased() == n.lowercased() } }) else {
                throw AgentError.badArgument("adjust takes a kind: \(Adjustment.Kind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            var adj = k.defaultAdjustment
            let params = kv(Array(rest.dropFirst()))
            if !params.isEmpty {
                // merged into the adjustment's settings ({"hueSaturation": {"_0": {…}}})
                var patch: [String: JSON] = [:]
                for (key, v) in params { patch[key] = Double(v).map(JSON.number) ?? (v == "true" || v == "false" ? .bool(v == "true") : .string(v)) }
                let base = try JSON(encoding: adj)
                guard case .object(let o) = base, let (name, inner) = o.first else { throw AgentError.badArgument("\(k.rawValue) has no settings.") }
                let merged: JSON = .object([name: inner.merging(.object(["_0": .object(patch)]))])
                do { adj = try merged.decode(Adjustment.self) } catch { throw AgentError.badArgument("Bad \(k.rawValue) settings: \(params).") }
            }
            var l = DocLayer(.adjustment(adj), name: "\(k.label) 1")
            l.mask = LayerMask(Mask())
            return .addLayer(l, place: .aboveActive)
        case "fill":
            let c = try DocOperations.color(rest.first ?? "#808080")
            var l = DocLayer(.fill(FillContent(.solid(c))), name: "Color Fill 1")
            l.mask = LayerMask(Mask())
            return .addLayer(l, place: .aboveActive)
        case "new-layer":
            return .addLayer(DocLayer(.paint(PaintContent(width: 1, height: 1, transform: LayerTransform(x: 0, y: 0))), name: "Layer 1"), place: .aboveActive)
        case "select":
            let n = rest.joined(separator: " ")
            return .selectLayer(n == "top" ? .top : n == "bottom" ? .bottom : .named(n))
        case "duplicate": return .duplicateLayer(rest.isEmpty ? .active : .named(rest.joined(separator: " ")))
        case "delete": return .deleteLayer(rest.isEmpty ? .active : .named(rest.joined(separator: " ")))
        case "set": return .setProperties(.active, kv(rest))
        case "image-size":
            guard let wd = int(0) else { throw AgentError.badArgument("image-size <width> [height] [ppi=…]") }
            return .imageSize(width: wd, height: int(1), ppi: kv(rest)["ppi"].flatMap(Double.init))
        case "canvas-size":
            guard let wd = int(0), let h = int(1) else { throw AgentError.badArgument("canvas-size <w> <h> [anchor] [color=#rrggbb]") }
            let anchor = rest.count > 2 ? CanvasAnchor(rawValue: rest[2]) ?? .center : .center
            return .canvasSize(width: wd, height: h, anchor: anchor, color: try kv(rest)["color"].map { try DocOperations.color($0) })
        case "rotate":
            let d = int(0) ?? 90
            return .rotateCanvas(quarterTurns: ((d / 90) % 4 + 4) % 4, flipHorizontal: false, flipVertical: false)
        case "flip": return .rotateCanvas(quarterTurns: 0, flipHorizontal: rest.first?.hasPrefix("h") ?? true, flipVertical: rest.first?.hasPrefix("v") ?? false)
        case "flatten": return .flatten
        case "merge-visible": return .mergeVisible
        case "stamp-visible": return .stampVisible
        case "export": return .export(format: rest.first?.lowercased() ?? "jpeg", quality: int(1) ?? 90, longEdge: int(2))
        case "stop": return .stop(rest.joined(separator: " "))
        default: throw AgentError.badArgument("“\(text)”: a step is \(wordsHelp).")
        }
    }

    /// Steps as words, or JSON (an array of steps, or `{"steps": […]}` as show prints), inline or in a file.
    static func parseSteps(_ a: Arguments) throws -> [DocActionStep] {
        guard let v = a.raw["steps"], !v.isNull else { throw AgentError.badArgument("save needs steps (words or JSON).") }
        // words: every item a string that isn't JSON or a file
        if let items = v.array ?? v.string.map({ [JSON.string($0)] }), items.allSatisfy({ $0.string != nil }),
           let first = items.first?.string?.trimmingCharacters(in: .whitespaces), !first.hasPrefix("["), !first.hasPrefix("{"),
           !FileManager.default.fileExists(atPath: Operations.path(first).path) {
            return try items.compactMap(\.string).flatMap { $0.split(separator: ";").map(String.init) }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .map { DocActionStep(try parseWords($0)) }
        }
        var json: JSON = v
        if let s = v.string ?? (v.array?.count == 1 ? v.array?.first?.string : nil) {
            let text: String
            let file = Operations.path(s)
            if FileManager.default.fileExists(atPath: file.path) { text = try String(contentsOf: file, encoding: .utf8) } else { text = s }
            json = try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
        }
        if case .object(let o) = json, let s = o["steps"] { json = s }
        guard case .array(let items) = json else { throw AgentError.badArgument("steps must be a JSON array.") }
        return try items.map { item in
            // a step as show prints it ({title, enabled, command}) or a bare command
            var obj: JSON = item
            if case .object(let o) = item, o["command"] == nil { obj = .object(["command": item]) }
            do { return try JSONDecoder().decode(DocActionStep.self, from: try JSONEncoder().encode(obj)) } catch {
                throw AgentError.badArgument("A step isn't a known command: \(error.localizedDescription)")
            }
        }
    }
}
