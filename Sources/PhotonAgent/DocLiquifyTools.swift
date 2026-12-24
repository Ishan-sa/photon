import CoreGraphics
import CoreImage
import Foundation
import PhotonCore

/// `photon-cli doc liquify <doc> <layer> <tool> x1,y1[,x2,y2] [size=… density=… pressure=… rate=… ticks=… alt=on pin=on filter=n]`
/// and the `photon_doc_liquify` MCP tool: Photoshop's Filter ▸ Liquify as a smart filter. Each call
/// adds brush work to the layer's Liquify filter (a new one on top of the stack when it has none).
enum DocLiquifyTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["forward-warp", "push-left", "twirl", "pucker", "bloat", "reconstruct", "smooth", "freeze", "thaw",
                          "restore", "mask", "mask-from", "face", "save-mesh", "load-mesh", "new", "info"]

    /// What works on an alpha channel or a layer mask.
    static let greyActions = ["forward-warp", "push-left", "twirl", "pucker", "bloat", "smooth", "load-mesh"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_liquify", command: "doc liquify",
             summary: """
             Filter ▸ Liquify on a layer, as a smart filter (non-destructive, editable in the app by double-clicking its row), or on channel:<name> or mask:<layer>, whose greys each call changes for good (forward-warp, push-left, twirl, pucker, bloat, smooth, load-mesh). The layer keeps a displacement mesh over its bounds; brush tools change it. action: forward-warp x1,y1,x2,y2 (drags pixels from the first point to the second), push-left x1,y1,x2,y2 (pushes pixels left of the stroke; alt=on pushes right), twirl x,y (clockwise; alt=on counter-clockwise), pucker x,y, bloat x,y, smooth x,y, reconstruct x,y (brush back toward the original) or reconstruct amount=50 (the whole mesh, %), freeze / thaw x,y[,x2,y2] (the freeze mask protects areas), restore (Restore All), mask all|none|invert, mask-from selection|transparency|layer-mask (Mask Options: mode=replace|add|subtract|intersect|invert, default replace; the selection is rect x,y,w,h (canvas px) or selection=<saved selection name>), face (Face-Aware Liquify: finds the faces with Apple Vision, then face=n picks one (default 1) and sliders −100…100 set it: eye-size, eye-height, eye-width, eye-tilt (both eyes, or eye-size-left / eye-size-right…; link-eye-size=off unlinks), eye-distance, nose-height, nose-width, smile, upper-lip, lower-lip, mouth-width, mouth-height, forehead, chin-height, jawline, face-width; reset=on sets the face's sliders to 0, reset=all every face's), save-mesh <path.photonmesh> / load-mesh <path> (Load Mesh Options: Photon's own mesh file, stretched to the layer on load), new (another Liquify filter on top), info (default). Points are document px, top-left origin. Options: size (brush diameter px, default 100), density 0–100 (50), pressure 1–100 (100), rate 0–100 (80), ticks (how long twirl/pucker/bloat/smooth/reconstruct are held: dabs, default 10), alt=on, pin=on (Pin Edges), filter=n (which smart filter, by number in the stack, when the layer has several Liquify filters).
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "info (default), " + actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "at": prop("string", "Points: x,y or x1,y1,x2,y2 (document px); mask: all, none or invert; mask-from: selection, transparency or layer-mask; save-mesh / load-mesh: the file's path."),
                "rect": prop(["array", "string"], "mask-from selection: the selection, x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "set": prop(["array", "object", "string"], "key=value options: size, density, pressure, rate, ticks, alt, pin, filter, amount; mode, rect, selection (mask-from); face and the Face-Aware sliders (eye-size=30 smile=40…), reset.", ["items": ["type": "string"]]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action", "at", "set"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        // an alpha channel or a layer mask: one call is one Liquify, which changes its greys for good
        let grey = try DocChannelTools.target(try a.string("layer"), in: &d)
        let whole = d
        if let grey { d.doc = try DocumentChannels.document(of: grey.id, in: d.doc, package: d.package) }
        let l = grey == nil ? try DocOperations.resolve(d.doc, try a.string("layer")) : d.doc.layers[0]
        guard l.canHaveSmartFilters else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Liquify goes on image, pixel, text and shape layers (as in Photoshop).")
        }
        let action = (try a.optString("action") ?? "info").lowercased()
        if let grey, !greyActions.contains(action) {
            throw AgentError.badArgument("On “\(grey.name)” Liquify takes \(greyActions.joined(separator: ", ")): each call changes it for good, so there is no mesh to come back to.")
        }
        var opts: [String: String] = [:]
        for (k, v) in try DocFilterTools.pairs(a) { opts[k] = v }
        if let v = a.raw["rect"] { opts["rect"] = try a.numbers(v, "rect").map { String($0) }.joined(separator: " ") }
        // `restore amount=50` on the command line: an option where the points would go
        var at = try a.optString("at")
        if let s = at, s.contains("=") {
            for (k, v) in (try? SmartFilterParams.pairs([s])) ?? [] { opts[k] = v }
            at = nil
        }
        func num(_ k: String, _ def: Double) throws -> Double {
            guard let s = opts[k] else { return def }
            do { return try SmartFilterParams.number(s) } catch { throw AgentError.badArgument("\(k): “\(s)” isn't a number.") }
        }
        func flag(_ k: String) throws -> Bool {
            guard let s = opts[k] else { return false }
            do { return try SmartFilterParams.bool(s) } catch { throw AgentError.badArgument("\(k): say on or off.") }
        }
        let brush = LiquifyBrush(size: max(try num("size", 100), 1), density: try num("density", 50), pressure: try num("pressure", 100),
                                 rate: try num("rate", 80), pinEdges: try flag("pin"))
        let alt = try flag("alt")

        // the Liquify filter to work on
        var filters = l.filters
        var index: Int?
        if let n = opts["filter"] {
            guard let i = Int(n), filters.indices.contains(i - 1), filters[i - 1].kind == .liquify else {
                throw AgentError.badArgument("filter=\(n): no Liquify filter with that number (see doc filter list).")
            }
            index = i - 1
        } else if action != "new" {
            index = filters.lastIndex { $0.kind == .liquify }
        }
        if action == "info" {
            return try DocOperations.result(d, ["liquify": index.map { describe(filters[$0], at: $0) } ?? .null], layer: l.id)
        }
        if action == "save-mesh" {
            guard let i = index, let m = filters[i].liquify else { throw AgentError.badArgument("“\(l.name)” has no Liquify filter to save.") }
            guard let path = at, !path.isEmpty else { throw AgentError.badArgument("save-mesh needs a file path.") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            try LiquifyMeshFile.write(m, to: url)
            return try DocOperations.result(d, ["liquify": describe(filters[i], at: i), "saved": .string(url.path)], layer: l.id)
        }
        let rect = LiquifyRender.meshRect(of: l, in: d.doc)
        var mesh = index.flatMap { filters[$0].liquify } ?? LiquifyMesh(width: rect.width, height: rect.height)
        var b = brush
        b.size = brush.size * LiquifyRender.meshScale(mesh, rect: rect)

        func points(_ need: Int) throws -> [CGPoint] {
            guard let s = at else { throw AgentError.badArgument("\(action) needs points: x,y\(need > 1 ? ",x2,y2" : "").") }
            let n = try a.numbers(.string(s), "at")
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("“\(s)”: give x,y pairs.") }
            let ps = stride(from: 0, to: n.count, by: 2).map { LiquifyRender.toMesh(CGPoint(x: n[$0], y: n[$0 + 1]), mesh, rect: rect) }
            guard ps.count >= need else { throw AgentError.badArgument("\(action) needs a start and an end: x1,y1,x2,y2.") }
            return ps
        }
        let ticks = max(1, Int(try num("ticks", 10)))
        switch action {
        case "new":
            break
        case "forward-warp", "forward", "warp", "push-left", "push":
            let tool: LiquifyTool = action.hasPrefix("push") ? .pushLeft : .forwardWarp
            let ps = try points(2)
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b, alt: alt) }
        case "reconstruct" where opts["amount"] != nil:
            mesh.reconstruct(amount: try num("amount", 100))
        case "twirl", "pucker", "bloat", "smooth", "reconstruct":
            let tool = LiquifyTool.named(action)!
            let ps = try points(1)
            for p in ps { for _ in 0..<ticks { mesh.dab(tool, at: p, brush: b, alt: alt) } }
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b, alt: alt) }
        case "freeze", "thaw":
            let tool: LiquifyTool = action == "freeze" ? .freezeMask : .thawMask
            let ps = try points(1)
            mesh.dab(tool, at: ps[0], brush: b)
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b) }
        case "restore", "restore-all":
            mesh.restoreAll()
        case "load-mesh":
            guard let path = at, !path.isEmpty else { throw AgentError.badArgument("load-mesh needs a .photonmesh file.") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let loaded: LiquifyMesh
            do { loaded = try LiquifyMeshFile.read(url) } catch {
                throw AgentError.badArgument("\(url.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
            mesh = mesh.loading(loaded)
        case "mask-from":
            guard let src = LiquifyMaskSource.named(at ?? "") else { throw AgentError.badArgument("mask-from takes selection, transparency or layer-mask.") }
            let op = try opts["mode"].map { m -> LiquifyMaskOp in
                guard let o = LiquifyMaskOp.named(m) else { throw AgentError.badArgument("mode: replace, add, subtract, intersect or invert.") }
                return o
            } ?? .replace
            let values = try maskSource(src, opts: opts, layer: l, filters: Array(filters.prefix(index ?? filters.count)), doc: d, mesh: mesh, rect: rect)
            mesh.combineFreeze(values, op)
        case "face", "faces":
            try faceAware(&mesh, opts: opts, layer: l, filters: Array(filters.prefix(index ?? filters.count)), doc: d, rect: rect)
        case "mask":
            switch (at ?? "").lowercased() {
            case "all": mesh.freezeAll()
            case "none": mesh.thawAll()
            case "invert": mesh.invertFreeze()
            default: throw AgentError.badArgument("mask takes all, none or invert.")
            }
        default:
            throw AgentError.badArgument("“\(action)”: say " + actions.joined(separator: ", ") + ".")
        }
        if let grey {
            var f = SmartFilter(.liquify), out = whole
            f.liquify = mesh
            do { try DocumentChannels.filter(f, on: grey.id, in: &out.doc, renderer: DocumentRenderer(package: out.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
            let s = out.doc.alpha(grey.id) ?? grey, o = DocChannelTools.describe(s, in: out)
            try DocOperations.save(out)
            return try DocOperations.result(out, ["channel": o])
        }
        if let i = index {
            filters[i].liquify = mesh
        } else {
            var f = SmartFilter(.liquify)
            f.liquify = mesh
            filters.append(f)
            index = filters.count - 1
        }
        let firstFilter = l.filters.isEmpty
        d.doc.update(l.id) { layer in
            layer.filters = filters
            if firstFilter, layer.filterMask == nil { layer.filterMask = LayerMask(Mask(base: 1)) }   // Photoshop's white filter mask
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["liquify": describe(filters[index!], at: index!)], layer: l.id)
    }

    static func describe(_ f: SmartFilter, at i: Int) -> JSON {
        let m = f.liquify
        return ["n": .number(Double(i + 1)), "enabled": .bool(f.enabled), "summary": .string(f.summary),
                "mesh": m.map { ["cols": .number(Double($0.cols)), "rows": .number(Double($0.rows)),
                                 "maxOffset": .number(($0.maxOffset * 10).rounded() / 10), "frozen": .bool($0.hasFreeze)] } ?? .null,
                "faces": .array((m?.faces ?? []).enumerated().map { describe($1, n: $0 + 1) })]
    }

    static func describe(_ f: LiquifyFace, n: Int) -> JSON {
        let b = f.landmarks.box
        var sliders: [String: JSON] = [:]
        for s in LiquifyFaceSlider.allCases {
            let l = f.settings.value(s, eye: .left), r = f.settings.value(s, eye: .right)
            if s.isPerEye, l != r {
                sliders[s.cliName + "-left"] = .number(l); sliders[s.cliName + "-right"] = .number(r)
            } else if l != 0 {
                sliders[s.cliName] = .number(l)
            }
        }
        return ["n": .number(Double(n)), "box": .array([b.minX, b.minY, b.width, b.height].map { .number((Double($0) * 10).rounded() / 10) }),
                "sliders": .object(sliders), "summary": .string(f.settings.summary.isEmpty ? "unchanged" : f.settings.summary)]
    }

    /// The layer as the workspace sees it (the filters below this Liquify), on transparency, at
    /// most 2400 px on its long edge: what Vision and Mask Options read.
    static func layerRender(_ l: DocLayer, filters: [SmartFilter], doc d: DocOperations.Doc) -> (CGImage, CIImage, CGFloat)? {
        let W = CGFloat(d.doc.canvas.width), H = CGFloat(d.doc.canvas.height)
        let k = min(1, 2400 / max(W, H, 1))
        let renderer = DocumentRenderer(package: d.package)
        let full = CGRect(x: 0, y: 0, width: W * k, height: H * k).integral
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: full)
        guard let img = renderer.filterPreview(l.id, in: d.doc, filters: filters, scale: k, rect: CGRect(x: 0, y: 0, width: W, height: H))?
            .composited(over: clear),
              let cg = renderer.cgImage(img, colorSpace: d.doc.canvas.colorSpace) else { return nil }
        return (cg, CIImage(cgImage: cg), k)
    }

    static func maskSource(_ src: LiquifyMaskSource, opts: [String: String], layer l: DocLayer, filters: [SmartFilter],
                           doc d: DocOperations.Doc, mesh: LiquifyMesh, rect: CGRect) throws -> [UInt8] {
        let W = CGFloat(d.doc.canvas.width), H = CGFloat(d.doc.canvas.height)
        let k = min(1, 2400 / max(W, H, 1))
        let image: CIImage
        switch src {
        case .selection:
            let sel: Mask
            if let name = opts["selection"] {
                guard let s = d.doc.savedSelections.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                    throw AgentError.badArgument("No saved selection “\(name)” (see doc info).")
                }
                sel = s.mask
            } else if let r = opts["rect"] {
                let n = try r.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).map { s -> Double in
                    guard let v = Double(s.trimmingCharacters(in: .whitespaces)) else { throw AgentError.badArgument("rect: x,y,w,h") }
                    return v
                }
                guard n.count == 4 else { throw AgentError.badArgument("rect: x,y,w,h") }
                sel = DocumentSelection.rect(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), canvas: d.doc.size)
            } else {
                throw AgentError.badArgument("mask-from selection needs --rect x,y,w,h or selection=<saved selection name>.")
            }
            image = DocumentSelection.image(sel, width: max(1, Int((W * k).rounded())), height: max(1, Int((H * k).rounded())),
                                            rasters: DocumentSelection.rasters(d.package))
        case .transparency:
            guard let r = layerRender(l, filters: filters, doc: d) else { throw AgentError.badArgument("Couldn't render “\(l.name)”.") }
            image = r.1
        case .layerMask:
            guard l.mask != nil, let m = DocumentRenderer(package: d.package).maskImage(l.id, in: d.doc, scale: k) else {
                throw AgentError.badArgument("“\(l.name)” has no layer mask.")
            }
            image = m
        }
        return LiquifyRender.nodeValues(image, alpha: src == .transparency, scale: k, canvasHeight: H, mesh: mesh, rect: rect)
    }

    /// Face-Aware Liquify: finds the faces (once per filter), then sets the chosen face's sliders.
    static func faceAware(_ mesh: inout LiquifyMesh, opts: [String: String], layer l: DocLayer, filters: [SmartFilter],
                          doc d: DocOperations.Doc, rect: CGRect) throws {
        if mesh.faces.isEmpty {
            guard let (cg, _, k) = layerRender(l, filters: filters, doc: d) else { throw AgentError.badArgument("Couldn't render “\(l.name)”.") }
            mesh.faces = LiquifyFaceDetect.faces(inCanvasRender: cg, scale: k, mesh: mesh, rect: rect).map { LiquifyFace(landmarks: $0) }
        }
        guard !mesh.faces.isEmpty else { throw AgentError.badArgument("No faces were found in “\(l.name)”.") }
        if opts["reset"]?.lowercased() == "all" {
            for i in mesh.faces.indices { mesh.faces[i].settings.reset() }
        }
        let n = try opts["face"].map { s -> Int in
            guard let v = Int(s), mesh.faces.indices.contains(v - 1) else {
                throw AgentError.badArgument("face=\(s): this layer has \(mesh.faces.count) face\(mesh.faces.count == 1 ? "" : "s").")
            }
            return v - 1
        } ?? 0
        var settings = mesh.faces[n].settings
        if let r = opts["reset"], r.lowercased() != "all", (try? SmartFilterParams.bool(r)) == true { settings.reset() }
        let known: Set<String> = ["face", "reset", "filter", "size", "density", "pressure", "rate", "ticks", "alt", "pin"]
        // links first, so a value after unlinking sets one eye
        for (k, v) in opts where k.hasPrefix("link-") {
            guard let s = LiquifyFaceSlider.named(String(k.dropFirst(5))), s.isPerEye else {
                throw AgentError.badArgument("\(k): link-eye-size, link-eye-height, link-eye-width or link-eye-tilt.")
            }
            guard let on = try? SmartFilterParams.bool(v) else { throw AgentError.badArgument("\(k): say on or off.") }
            settings.setLinked(s, on)
        }
        for (k, v) in opts.sorted(by: { $0.key < $1.key }) where !known.contains(k) && !k.hasPrefix("link-") {
            var name = k, eye: LiquifyEye?
            if k.hasSuffix("-left") { name = String(k.dropLast(5)); eye = .left }
            if k.hasSuffix("-right") { name = String(k.dropLast(6)); eye = .right }
            guard let s = LiquifyFaceSlider.named(name) else {
                throw AgentError.badArgument("\(k): not a Face-Aware slider (" + LiquifyFaceSlider.allCases.map(\.cliName).joined(separator: ", ") + ").")
            }
            guard eye == nil || s.isPerEye else { throw AgentError.badArgument("\(k): only the eye sliders have -left / -right.") }
            guard let x = Double(v), x.isFinite else { throw AgentError.badArgument("\(k): “\(v)” isn't a number (−100…100).") }
            if let eye, settings.isLinked(s) { settings.setLinked(s, false) }   // one eye named: set that eye alone
            settings.set(s, x, eye: eye)
        }
        mesh.faces[n].settings = settings
    }
}
