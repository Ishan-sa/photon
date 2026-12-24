import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc generative-fill`, `generate-image` and `variations` (and their MCP tools), and the
/// engine that `doc crop --fill generative-expand` uses. A service gets a picture only when the
/// command names it: without an engine everything is made on this Mac.
enum DocGenerativeTools {
    /// Tests put their own here.
    @TaskLocal static var engines: [InpaintEngine]?

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let engineProp = prop("string", "Who makes it, an id from list_engines. Default content-aware, on this Mac, which takes no prompt. A cloud engine (cloud-openai, cloud-gemini, cloud-fal, cloud-custom) is sent the area, the picture around it and the prompt, and charges for each variation: name one only when the person asked for it.")
    static let countProp = prop("integer", "How many variations, 1–4 (default 3; an engine that always gives the same answer makes one).")

    static let all: [Tool] = [
        Tool(name: "photon_doc_generative_fill", command: "doc generative-fill",
             summary: "Edit ▸ Generative Fill: the selection is filled on a new Generative Layer masked by it, with several variations kept in the document (doc variations switches them). With a prompt, an engine that takes one makes what it says; without, what's selected is removed or filled to match. The layers under it never change. For Generative Expand use doc crop with fill generative-expand.",
             properties: [
                "doc": DocTools.doc, "selection": SelectionSpec.prop("The area to fill."),
                "prompt": prop("string", "What to make there. Needs an engine that takes a prompt."),
                "engine": engineProp, "count": countProp,
                "layer": prop("string", "The new layer goes above this one, and the engine sees it and the layers below (default the top layer)."),
             ], required: ["doc", "selection"], positionals: ["doc", "selection"], aliases: ["variations": "count"], run: fill),
        Tool(name: "photon_doc_generate_image", command: "doc generate-image",
             summary: "Edit ▸ Generate Image: a picture from words, on a new Generative Layer as big as fits the canvas; a document that doesn't exist yet is made at `size`. Needs a cloud engine or your own server, named: only the words are sent, and each variation is charged.",
             properties: [
                "doc": prop("string", "The document (.photon), or where to make a new one."),
                "prompt": prop("string", "What the picture shows."), "engine": prop("string", "An id from list_engines that makes pictures from words: cloud-openai, cloud-gemini, cloud-fal or cloud-custom. Required."),
                "shape": prop("string", "square, landscape (4:3), portrait (3:4), widescreen (16:9) or vertical (9:16). Default the document's own shape; square for a new one.", ["enum": .array(GenerativeShape.allCases.map { .string($0.rawValue) })]),
                "size": prop("string", "Instead of shape: WxH in px, such as 1536x1024. A new document gets this size."),
                "count": countProp, "layer": prop("string", "The new layer goes above this one (default the top layer)."),
             ], required: ["doc", "prompt", "engine"], positionals: ["doc", "prompt"], aliases: ["variations": "count"], run: image),
        Tool(name: "photon_doc_variations", command: "doc variations",
             summary: "A Generative Layer's variations, as in its Properties: list (default), select <n>, delete <n>, generate (more of them, for where the layer is now, with the prompt given or the one it has) or similar (Generate Similar: like the one that shows; needs an engine that takes a prompt).",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "list, select, delete, generate or similar.", ["enum": ["list", "select", "delete", "generate", "similar"]]),
                "number": prop("integer", "select, delete: which variation, from 1."),
                "prompt": prop("string", "generate, similar: the prompt (default the shown variation's, when the engine takes one; \"\" for none)."),
                "engine": engineProp, "count": countProp,
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action", "number"], aliases: [:], run: variations),
    ]

    // MARK: Engines

    static func engine(_ a: Arguments) throws -> InpaintEngine {
        guard let id = try a.optString("engine") else { return ContentAwareEngine() }
        if let e = engines?.first(where: { $0.id == id }) { return e }
        return try Operations.engine(id)
    }

    /// The engine, prompt and count given.
    static func request(_ a: Arguments, prompt: String? = nil) throws -> GenerativeRequest {
        let e = try engine(a), n = try a.optInt("count") ?? GenerativeEngines.usual
        guard (1...4).contains(n) else { throw AgentError.badArgument("“count” is 1…4.") }
        let q = GenerativeRequest(engine: e, prompt: try a.optString("prompt") ?? prompt, count: n)
        if q.prompt != nil, !e.acceptsPrompt {
            throw AgentError.badArgument("\(e.name) doesn't take a prompt. Name an engine that does (list_engines; cloud engines are set up in Photon ▸ Settings ▸ AI & Remove), or leave the prompt out.")
        }
        return q
    }

    private static func said<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    /// The fields every answer has.
    static func json(_ l: DocLayer) -> JSON? {
        guard let g = l.generative, let shown = l.variationIndex else { return nil }
        return ["kind": .string(g.kind.rawValue), "shown": .number(Double(shown + 1)), "variations": .array(g.variations.enumerated().map { i, v in
            ["number": .number(Double(i + 1)), "prompt": v.prompt.map { .string($0) } ?? .null, "engine": .string(v.engine)]
        })]
    }

    private static func finish(_ d: DocOperations.Doc, _ id: UUID, _ q: Any?, made: Int = 0) throws -> ToolOutput {
        var o: [String: JSON] = [:]
        if let q { o["made"] = .number(Double(made)); o["sentTo"] = GenerativeEngines.destination(q).map { .string($0) } ?? .null }
        return try DocOperations.result(d, o, layer: id)
    }

    // MARK: Commands

    static func fill(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let active = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
        let q = try request(a)
        if let no = GenerativeDocument.refusal(d.doc.canvas) { throw AgentError.badArgument(no.localizedDescription) }
        let sel = try await SelectionSpec.make(try a.strings("selection"), in: d).mask
        let made = try await said { [d] in try await GenerativeDocument.fill(sel, request: q, active: active, in: d.doc, renderer: DocumentRenderer(package: d.package)) }
        d.doc = made.doc
        try DocOperations.save(d)
        return try finish(d, made.layer, q.engine, made: made.count)
    }

    static func image(_ a: Arguments) async throws -> ToolOutput {
        let e = try engine(a)
        guard let draws = e as? any TextToImageEngine else {
            throw AgentError.badArgument("\(e.name) doesn't make pictures from words. That takes OpenAI, Google Gemini, fal.ai or your own server, set up in Photon ▸ Settings ▸ AI & Remove.")
        }
        guard !(a.has("shape") && a.has("size")) else { throw AgentError.badArgument("Give shape or size, not both.") }
        let q = try request(a)
        guard let words = q.prompt else { throw AgentError.badArgument(GenerativeError.needsPrompt("Generate Image").localizedDescription) }
        var size: (width: Int, height: Int)?
        if let t = try a.optString("shape") {
            guard let s = GenerativeShape(rawValue: t.lowercased()) else { throw AgentError.badArgument("“shape” is \(GenerativeShape.allCases.map(\.rawValue).joined(separator: ", ")).") }
            size = s.size(long: 1536)
        } else if let t = try a.optString("size") {
            let n = t.lowercased().replacingOccurrences(of: "×", with: "x").split(separator: "x").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 2, let w = n[0], let h = n[1], (16...30000).contains(w), (16...30000).contains(h) else { throw AgentError.badArgument("“size” is WxH in px, such as 1536x1024.") }
            size = (w, h)
        }
        var url = Operations.path(try a.string("doc")), d: DocOperations.Doc
        if url.pathExtension.lowercased() != DocumentPackage.pathExtension { url = url.appendingPathExtension(DocumentPackage.pathExtension) }
        let isNew = !FileManager.default.fileExists(atPath: url.path)
        if isNew {
            let s = size ?? GenerativeShape.square.size(long: 1536)
            d = DocOperations.Doc(package: DocumentPackage(directory: url), doc: DocumentFactory.blank(width: s.width, height: s.height))
        } else { d = try DocOperations.open(a) }
        let active = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
        do {
            let made = try await said { [d] in
                try await GenerativeDocument.image(words, size: size.map { CGSize(width: $0.width, height: $0.height) } ?? d.doc.size, count: q.count, engine: draws,
                                                   active: active, in: d.doc, renderer: DocumentRenderer(package: d.package))
            }
            d.doc = made.doc
            try DocOperations.save(d)
            return try finish(d, made.layer, draws, made: made.count)
        } catch {
            if isNew { try? FileManager.default.removeItem(at: url) }          // no half-made document
            throw error
        }
    }

    static func variations(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer")), action = try a.optString("action") ?? "list"
        guard l.isGenerative else { throw AgentError.badArgument(GenerativeError.notGenerative(l.name).localizedDescription) }
        switch action {
        case "list": return try finish(d, l.id, nil)
        case "select", "delete":
            guard let n = try a.optInt("number") else { throw AgentError.badArgument("Say which variation to \(action): 1…\(l.generative?.variations.count ?? 1).") }
            do {
                if action == "select" { try GenerativeDocument.select(n - 1, of: l.id, in: &d.doc) } else { try GenerativeDocument.delete(n - 1, of: l.id, in: &d.doc) }
            } catch { throw AgentError.badArgument(error.localizedDescription) }
            try DocOperations.save(d)
            return try finish(d, l.id, nil)
        case "generate", "similar":
            let similar = action == "similar", e = try engine(a), q = try request(a, prompt: e.acceptsPrompt ? l.variation?.prompt : nil)
            let made = try await said { [d] in
                try await GenerativeDocument.more(l.id, request: q, similar: similar, in: d.doc, renderer: DocumentRenderer(package: d.package))
            }
            d.doc = made.doc
            try DocOperations.save(d)
            return try finish(d, l.id, q.engine, made: made.count)
        default: throw AgentError.badArgument("“action” is list, select, delete, generate or similar.")
        }
    }
}
