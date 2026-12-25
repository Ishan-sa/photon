import Foundation
import PhotonCore

/// Filter ▸ Neural Filters… for agents.
///
///     photon-cli doc neural list                                                   the filters, and which can run on this Mac
///     photon-cli doc neural apply portrait.photon Photo skin-smoothing blur=60     a new layer with what changed
///     photon-cli doc neural apply sunset.photon Photo color-transfer --reference ~/warm.jpg --output smart-filter
///     photon-cli doc neural apply scan.photon Photo super-zoom zoom=2 --output new-document --out ~/big.photon
///     photon-cli doc neural update sunset.photon Photo                             runs its Smart Filter again
enum NeuralTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocColorTools.prop(type, description, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_neural", command: "doc neural",
             summary: """
             Filter ▸ Neural Filters…, run on this Mac: nothing is sent anywhere. list: every filter with its settings and whether it can run here; the ones that can't say which model they need, with its source, license and size. \
             apply: runs `filter` with `set` on a layer (or several, `filters`, in the workspace's order). \(NeuralKind.allCases.filter { !$0.isWaiting }.map { k in "\(k.rawValue): \(k.params.map(\.key).joined(separator: ", "))" }.joined(separator: "; ")). harmonization and color-transfer take their colors from `reference` (a picture) or `reference_layer`. super-zoom fills the layer with an enlarged part of it (centerx and centery, in %); with output new-document it enlarges all of it. \
             output: new-layer (default; only what changed), new-layer-masked, current-layer (changes its pixels), smart-filter (keeps the settings and the result in the document) or new-document (at `out`). \
             update: runs a layer's neural Smart Filter again, with any `set` or `reference` changed: its result doesn't show once the layer's own pixels have changed. A big picture can take minutes.
             """,
             properties: [
                "action": prop("string", "What to do.", DocColorTools.names(["list", "apply", "update"])),
                "doc": DocTools.doc, "layer": DocTools.layer,
                "filter": prop("string", "apply: the filter. update: which one to change, when the Smart Filter has several."),
                "set": prop(["array", "object", "string"], "key=value settings, or an object {key: value}.", ["items": ["type": "string"]]),
                "filters": prop("array", "apply: several filters instead of `filter`, each {filter, set, reference, reference_layer}.", ["items": ["type": "object"]]),
                "reference": prop("string", "A picture to take the colors from."),
                "reference_layer": prop("string", "A layer of this document to take the colors from."),
                "output": prop("string", "Where the result goes.", DocColorTools.names(NeuralOutput.allCases.map(\.rawValue))),
                "out": prop("string", "new-document: the new .photon document."),
                "selection": SelectionSpec.prop("Only there."),
             ], required: ["action"], positionals: ["action", "doc", "layer", "filter", "set"], aliases: [:], run: run),
    ]

    private static func rethrow<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as AgentError { throw e } catch let e as SmartFilterParams.BadValue { throw AgentError.badArgument(e.description) } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    static func describe(_ k: NeuralKind) -> JSON {
        let f = NeuralFilter(k), models = NeuralModels.current
        var o: [String: JSON] = ["filter": .string(k.rawValue), "label": .string(k.label), "group": .string(k.group), "about": .string(k.about)]
        // what it needs at any setting: Photo Restoration only for its Noise Reduction
        let needs = k == .photoRestoration ? [NeuralModel.scunet] : k == .superZoom ? [.swinIR, .scunet] : f.models
        let gone = models.missing(for: f)
        o["available"] = .bool(gone == nil)
        o["settings"] = .array(k.params.map { p in
            var s: [String: JSON] = ["key": .string(p.key), "label": .string(p.label), "default": .string(p.format(p.defaultValue))]
            if !p.choices.isEmpty { s["choices"] = .array(p.choices.map { .string($0) }) } else if !p.isToggle { s["min"] = .number(p.min); s["max"] = .number(p.max) }
            return .object(s)
        })
        if !needs.isEmpty {
            o["models"] = .array(needs.map { m in
                var x: [String: JSON] = ["name": .string(m.name), "source": .string(m.source), "license": .string(m.license), "size": .string(m.size), "installed": .bool(models.installed(m))]
                if !models.installed(m) { x["install"] = .string(m.install ?? "Photon can't use it yet.") }
                return .object(x)
            })
        }
        return .object(o)
    }

    /// One filter as the arguments give it.
    private static func filter(_ a: Arguments, _ d: DocOperations.Doc, from start: NeuralFilter? = nil) throws -> NeuralFilter {
        var f: NeuralFilter
        if let start { f = start } else {
            let name = try a.string("filter")
            guard let k = NeuralKind.named(name) else { throw AgentError.badArgument("“\(name)” isn't one of the filters: \(NeuralKind.allCases.map(\.rawValue).joined(separator: ", ")).") }
            f = NeuralFilter(k)
        }
        let pairs = try DocFilterTools.pairs(a)
        try rethrow { try f.apply(pairs) }
        guard !(a.has("reference") && a.has("reference_layer")) else { throw AgentError.badArgument("Give one of reference / reference_layer.") }
        if a.has("reference") || a.has("reference_layer") {
            guard f.kind.takesReference else { throw AgentError.badArgument("\(f.kind.label) takes no reference.") }
            if let r = try a.optString("reference") {
                let u = Operations.path(r)
                guard FileManager.default.fileExists(atPath: u.path) else { throw AgentError.notFound("No picture at \(u.path).") }
                f.reference = try rethrow { try NeuralFilters.reference(file: u) }
            } else if let r = try a.optString("reference_layer") {
                let l = try DocOperations.resolve(d.doc, r)
                f.reference = try rethrow { try NeuralFilters.reference(layer: l, in: d.doc, renderer: DocumentRenderer(package: d.package)) }
            }
        }
        return f
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        if action == "list" { return ToolOutput(.object(["filters": .array(NeuralKind.allCases.map(describe))])) }
        guard ["apply", "update"].contains(action) else { throw AgentError.badArgument("“\(action)”: list, apply or update.") }
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let sel = try await SelectionSpec.from(a, in: d)?.mask
        let r = DocumentRenderer(package: d.package)
        if action == "update" {
            guard !a.has("output"), !a.has("out"), !a.has("filters"), sel == nil else { throw AgentError.badArgument("update runs the layer's Smart Filter again in its place: give it only filter, set and reference.") }
            guard let s = l.filters.last(where: { $0.kind == .neural }), let use = s.neural, !use.filters.isEmpty else { throw AgentError.badArgument("“\(l.name)” has no Neural Filters as a Smart Filter.") }
            var fs = use.filters
            if a.has("set") || a.has("reference") || a.has("reference_layer") {
                let name = try a.optString("filter"), i = name == nil && fs.count == 1 ? 0 : name.flatMap { NeuralKind.named($0) }.flatMap { k in fs.firstIndex { $0.kind == k } }
                guard let i else { throw AgentError.badArgument("Say which filter to change: \(fs.map(\.kind.rawValue).joined(separator: ", ")).") }
                fs[i] = try filter(a, d, from: fs[i])
            }
            var doc = d.doc
            try rethrow { try NeuralFilters.apply(fs, to: l.id, output: .smartFilter, replacing: s.id, in: &doc, renderer: r) }
            d.doc = doc
            try DocOperations.save(d)
            return try DocOperations.result(d, ["done": .string(fs.count == 1 ? fs[0].kind.label : "Neural Filters"), "filters": .array(fs.map { .string("\($0.kind.label): \($0.summary)") })], layer: l.id)
        }
        var fs: [NeuralFilter]
        if a.has("filters") {
            guard !a.has("filter"), !a.has("set") else { throw AgentError.badArgument("Give one of filter / filters.") }
            guard let list = a.raw["filters"]?.array, !list.isEmpty else { throw AgentError.badArgument("filters is a list of {filter, set}.") }
            fs = try list.map { j in
                guard case .object(let o) = j, let one = try? Arguments(j) else { throw AgentError.badArgument("filters is a list of {filter, set}.") }
                if let k = o.keys.first(where: { !["filter", "set", "reference", "reference_layer"].contains($0) }) { throw AgentError.badArgument("filters has no “\(k)”: each is {filter, set, reference, reference_layer}.") }
                return try filter(one, d)
            }
            guard Set(fs.map(\.kind)).count == fs.count else { throw AgentError.badArgument("Each filter can be there once.") }
        } else { fs = [try filter(a, d)] }
        fs = NeuralFilter.ordered(fs)
        let name = try a.optString("output") ?? NeuralOutput.newLayer.rawValue
        guard let output = NeuralOutput(rawValue: name) else { throw AgentError.badArgument("output is one of \(NeuralOutput.allCases.map(\.rawValue).joined(separator: ", ")).") }
        var o: [String: JSON] = ["done": .string(fs.count == 1 ? fs[0].kind.label : "Neural Filters"), "output": .string(output.rawValue), "filters": .array(fs.map { .string("\($0.kind.label): \($0.summary)") })]
        guard output == .newDocument || !a.has("out") else { throw AgentError.badArgument("out goes with output new-document.") }
        if output == .newDocument {
            var u = Operations.path(try a.string("out"))
            if u.pathExtension.lowercased() != DocumentPackage.pathExtension { u = u.appendingPathExtension(DocumentPackage.pathExtension) }
            guard !FileManager.default.fileExists(atPath: u.path) else { throw AgentError.badArgument("\(u.path) already exists.") }
            let made = try rethrow { try NeuralFilters.newDocument(fs, from: l.id, selection: sel, at: u, in: d.doc, renderer: r) }
            let new = DocOperations.Doc(package: made.package, doc: made.document)
            try DocOperations.save(new)
            o["from"] = .string(d.url.path)
            return try DocOperations.result(new, o)
        }
        var doc = d.doc
        let id = try rethrow { try NeuralFilters.apply(fs, to: l.id, output: output, selection: sel, in: &doc, renderer: r) }
        d.doc = doc
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: id)
    }
}
