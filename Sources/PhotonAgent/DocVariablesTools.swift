import Foundation
import PhotonCore

/// `doc variables`: Photoshop's Image ▸ Variables, Apply Data Set, File ▸ Import ▸ Variable Data Sets and
/// File ▸ Export ▸ Data Sets as Files.
enum DocVariablesTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocScriptTools.prop(type, description, extra) }

    static let actions = ["list", "define", "add", "set", "delete", "import", "apply", "export"]
    static let methods: [(String, LayerVariables.Method)] = [("fit", .fit), ("fill", .fill), ("as-is", .asIs), ("conform", .conform)]
    static func cli(_ a: CanvasAnchor) -> String { a.rawValue.replacingOccurrences(of: "L", with: "-l").replacingOccurrences(of: "R", with: "-r") }

    static let all: [Tool] = [
        Tool(name: "photon_doc_variables", command: "doc variables",
             summary: "Photoshop's variables and data sets: one document made into many, each with its own text, pictures and hidden layers (a listing's cards from a spreadsheet). action define gives a layer variables by name: visibility, pixels (another picture in its place, in the box the layer has: method fit, fill, as-is or conform, align, clip) and text; none takes one away. import reads data sets from a comma- or tab-delimited text file: the variables' names in its first line, a data set in each line after it, true or false for visibility, a file for a picture (relative to the text file; empty leaves the picture). add, set and delete change data sets by hand; apply gives the layers one's values; export writes a PSD for every data set (or the ones named) and leaves the document as it is. list shows the variables and data sets, as every action does.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "file": prop("string", "import: the text file."),
                "layer": prop("string", "define: the layer, by id, exact name or #n. Not the Background."),
                "visibility": prop("string", "define: the Visibility variable's name (none takes it away)."),
                "pixels": prop("string", "define: the Pixel Replacement variable's name (none takes it away). Pixel layers and smart objects."),
                "text": prop("string", "define: the Text Replacement variable's name (none takes it away). Type layers."),
                "method": prop("string", "define: fit (whole, inside the layer's box; default), fill (covers it), as-is (its own size) or conform (stretched to it).", ["enum": .array(methods.map { .string($0.0) })]),
                "align": prop("string", "define: where in the box (default center).", ["enum": .array(CanvasAnchor.allCases.map { .string(cli($0)) })]),
                "clip": prop("boolean", "define: Clip to Bounding Box, with fill and as-is."),
                "data_set": prop(["array", "string"], "set, delete, apply, export: a data set by name or #n (export takes several; default all).", ["items": ["type": "string"]]),
                "name": prop("string", "add, set: the data set's name."),
                "values": prop(["array", "object", "string"], "add, set: variable=value words, or an object {variable: value}. What isn't named is as the layers have it (add) or stays (set).", ["items": ["type": "string"]]),
                "encoding": prop("string", "import: the text's encoding (default automatic).", ["enum": .array(DataSetText.Encoding.allCases.map { .string($0.rawValue) })]),
                "first_column": prop("boolean", "import: Use First Column For Data Set Names. That column needn't be a variable."),
                "replace": prop("boolean", "import: Replace Existing Data Sets."),
                "out": prop("string", "export: the folder the files go in."),
                "naming": prop(["array", "string"], "export: up to six parts, each its own item (default “Document Name”, “_”, “Data Set Name”). These stand for something, anything else is itself: \(DataSetExport.parts.joined(separator: ", ")).", ["items": ["type": "string"]]),
                "serial": prop("integer", "export: the first serial number (default 1)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "file"], aliases: ["set": "data_set", "alignment": "align"], run: run),
    ]

    static func json(_ d: PhotonDocument) -> [String: JSON] {
        ["variables": .array(d.variables.map { v in
            var o: [String: JSON] = ["name": .string(v.name), "type": .string(v.kind.rawValue), "layers": .array(v.layers.compactMap { d.layer($0).map { .string($0.name) } })]
            if v.kind == .pixels, let p = v.layers.first.flatMap(d.layer)?.variables {
                o["method"] = .string(methods.first { $0.1 == p.method }!.0); o["align"] = .string(cli(p.alignment)); o["clip"] = .bool(p.clip)
            }
            return .object(o)
        }), "dataSets": .array(d.dataSets.enumerated().map { n, s in
            ["n": .number(Double(n + 1)), "name": .string(s.name), "applied": .bool(s.id == d.appliedDataSet), "values": .object(s.values.filter { k, _ in d.variables.contains { $0.name == k } }.mapValues { .string($0) })]
        })]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard actions.contains(action) else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        if a.has("file"), action != "import" { throw AgentError.badArgument("Only import takes a text file.") }
        var d = try DocOperations.open(a)
        if d.doc.canvas.isFlat, action != "list" { throw AgentError.badArgument(VariableError.mode(d.doc.canvas.modeLabel).localizedDescription) }
        func plain<T>(_ body: () throws -> T) throws -> T {
            do { return try body() } catch let e as VariableError { throw AgentError.badArgument(e.localizedDescription) } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
        }
        func named() throws -> [Int] {
            try a.strings("data_set").map { r in
                if r.hasPrefix("#"), let n = Int(r.dropFirst()), d.doc.dataSets.indices.contains(n - 1) { return n - 1 }
                let i = d.doc.dataSets.indices.filter { d.doc.dataSets[$0].name == r }
                if i.count > 1 { throw AgentError.badArgument("\(i.count) data sets are called “\(r)”; use #n.") }
                guard let f = i.first else { throw AgentError.notFound("No data set “\(r)”. " + (d.doc.dataSets.isEmpty ? "The document has none (doc variables import or add)." : "It has: \(d.doc.dataSets.map(\.name).joined(separator: ", ")).")) }
                return f
            }
        }
        func one() throws -> Int {
            let n = try named()
            guard n.count == 1 else { throw AgentError.badArgument("\(action) takes one data_set, by name or #n.") }
            return n[0]
        }
        func edit(_ s: inout DataSet) throws {
            if let n = try a.optString("name") {
                guard !n.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("The name is empty.") }
                s.name = n
            }
            for (k, v) in try values(a) {
                guard let x = d.doc.variables.first(where: { $0.name == k }) else { throw AgentError.badArgument("“\(k)” isn't a variable of the document" + (d.doc.variables.isEmpty ? ", which has none (doc variables define)." : ": \(d.doc.variables.map(\.name).joined(separator: ", ")).")) }
                switch x.kind {
                case .text: s.values[k] = v
                case .visibility:
                    guard let on = DataSet.visible(v) else { throw AgentError.badArgument(VariableError.value(k, v).localizedDescription) }
                    s.values[k] = on ? "true" : "false"
                case .pixels:
                    if v.isEmpty { s.values[k] = ""; continue }
                    let u = Operations.path(v)
                    guard FileManager.default.fileExists(atPath: u.path) else { throw AgentError.notFound("No file at \(u.path).") }
                    s.values[k] = u.path
                }
            }
        }
        var more: [String: JSON] = [:]
        switch action {
        case "list": return try DocOperations.result(d, json(d.doc))
        case "define":
            let l = try DocOperations.resolve(d.doc, try a.string("layer"))
            var v = l.variables ?? LayerVariables()
            guard ["visibility", "pixels", "text", "method", "align", "clip"].contains(where: a.has) else { throw AgentError.badArgument("define needs visibility, pixels or text, with the variable's name.") }
            for (key, k) in [("visibility", LayerVariables.Kind.visibility), ("pixels", .pixels), ("text", .text)] {
                if let n = try a.optString(key) { v[k] = n.lowercased() == "none" ? nil : n }
            }
            if let m = try a.optString("method") {
                guard let x = methods.first(where: { $0.0 == m.lowercased() || $0.1.rawValue == m })?.1 else { throw AgentError.badArgument("method is \(methods.map(\.0).joined(separator: ", ")).") }
                v.method = x
            }
            if let g = try a.optString("align") {
                guard let x = CanvasAnchor.allCases.first(where: { cli($0) == g.lowercased() || $0.rawValue == g }) else { throw AgentError.badArgument("align is \(CanvasAnchor.allCases.map(cli).joined(separator: ", ")).") }
                v.alignment = x
            }
            if a.has("clip") { v.clip = try a.bool("clip") }
            if v.pixels == nil, ["method", "align", "clip"].contains(where: a.has) { throw AgentError.badArgument("method, align and clip go with a pixels variable.") }
            try plain { try d.doc.setVariables(v, on: l.id) }
        case "add":
            guard !d.doc.variables.isEmpty else { throw AgentError.badArgument("The document has no variables. Define them first.") }
            var s = DataSet(name: d.doc.nextDataSetName(), values: d.doc.currentValues)
            try edit(&s)
            d.doc.dataSets.append(s)
        case "set":
            let i = try one()
            guard a.has("name") || a.has("values") else { throw AgentError.badArgument("set needs name or values.") }
            var s = d.doc.dataSets[i]
            try edit(&s)
            d.doc.dataSets[i] = s
        case "delete":
            let gone = Set(try named())
            guard !gone.isEmpty else { throw AgentError.badArgument("delete needs data_set, by name or #n.") }
            d.doc.dataSets = d.doc.dataSets.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        case "import":
            let f = Operations.path(try a.string("file"))
            guard FileManager.default.fileExists(atPath: f.path) else { throw AgentError.notFound("No file at \(f.path).") }
            var e = DataSetText.Encoding.automatic
            if let n = try a.optString("encoding") {
                guard let x = DataSetText.Encoding.allCases.first(where: { $0.rawValue.lowercased() == n.lowercased().replacingOccurrences(of: "-", with: "") }) else { throw AgentError.badArgument("encoding is \(DataSetText.Encoding.allCases.map(\.rawValue).joined(separator: ", ")).") }
                e = x
            }
            let first = try a.bool("first_column"), replace = try a.bool("replace")
            more["imported"] = .number(Double(try plain { try d.doc.importDataSets(f, encoding: e, firstColumn: first, replacing: replace) }.count))
        case "apply":
            let s = d.doc.dataSets[try one()]
            try plain { d.doc = try s.apply(to: d.doc, package: d.package) }
            d.doc.appliedDataSet = s.id
        default:                                                    // export
            let e = DataSetExport(naming: a.has("naming") ? try a.strings("naming") : nil, startingSerial: try a.optInt("serial") ?? 1)
            if let p = e.problem(d.doc.dataSets) { throw AgentError.badArgument(p) }
            let out = try DocScriptTools.folder(Operations.path(try a.string("out"))), ids = try named().map { d.doc.dataSets[$0].id }
            let m = try plain { try e.run(.init(d.doc, in: d.package, name: d.url.lastPathComponent), sets: ids, to: out) { _ in !Task.isCancelled } }
            if m.files.isEmpty, let f = m.failed.first { throw AgentError.badArgument("None of the \(m.failed.count) could be saved. \(f.name): \(f.why)") }
            more["files"] = .array(m.files.map { .string($0.path) })
            if !m.notes.isEmpty { more["notes"] = .array(m.notes.map { .string($0) }) }
            if !m.failed.isEmpty { more["failed"] = .array(m.failed.map { ["dataSet": .string($0.name), "why": .string($0.why)] }) }
            return try DocOperations.result(d, json(d.doc).merging(more) { $1 })
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, json(d.doc).merging(more) { $1 })
    }

    /// variable=value words, or an object.
    private static func values(_ a: Arguments) throws -> [(String, String)] {
        guard let v = a.raw["values"], !v.isNull else { return [] }
        if let o = v.object {
            return try o.sorted { $0.key < $1.key }.map { k, j in
                if let s = j.string { return (k, s) }
                if let b = j.bool { return (k, b ? "true" : "false") }
                guard let n = j.number else { throw AgentError.badArgument("“\(k)” needs a text, true or false, or a file.") }
                return (k, n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n))
            }
        }
        return try a.strings("values").map { w in
            guard let e = w.firstIndex(of: "=") else { throw AgentError.badArgument("“\(w)”: expected variable=value.") }
            return (String(w[..<e]), String(w[w.index(after: e)...]))
        }
    }
}
