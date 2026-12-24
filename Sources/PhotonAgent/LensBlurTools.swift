import CoreGraphics
import CoreImage
import Foundation
import PhotonCore

/// Develop's Lens Blur panel from the command line and MCP, and its depth model.
///
///     photon-cli lens-blur a.heic --amount 60 --shape catEye --focus subject
///     photon-cli lens-blur a.heic --focus 0.4,0.5 --brush "blur:0.05:0.1,0.2;0.2,0.2"
///     photon-cli lens-blur a.heic --depth-out depth.png
///     photon-cli install-depth-model DepthAnythingV2SmallF16.mlpackage
enum LensBlurTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let shapes = BokehShape.allCases.map(\.rawValue)

    static let all: [Tool] = [
        Tool(name: "lens_blur", command: "lens-blur",
             summary: "Lightroom's Lens Blur: blurs what's in front of and behind the subject by the photo's depth, which comes from the photo's own depth map (portrait HEIC and JPEG) or from the depth model (install_depth_model). Any setting given turns it on. Without settings it reports the photo's depth: where it comes from, the subject's depths and the settings now.",
             properties: [
                "photo": prop("string", "Path to a photo, or a virtual copy's id."),
                "amount": prop("number", "Blur Amount, 0–100 (default 50)."),
                "shape": prop("string", "Bokeh: circle, bubble (discs with a bright rim), blade (5-blade), ring or catEye.", ["enum": .array(shapes.map { .string($0) })]),
                "boost": prop("number", "How much bright points stand out in the blur, 0–100 (default 50)."),
                "focus": prop("string", "What's in focus: subject (Subject Focus), a point \"x,y\" (Point Focus) or an area \"x,y,w,h\" (Area Focus), as fractions of the photo before crop."),
                "focal_range": prop("string", "Or the Focal Range itself: \"near,far\", or \"nearEdge near far farEdge\" as Lightroom writes it, depths from 0 (nearest) to 100 (farthest)."),
                "brush": prop(["array", "string"], "Refine's strokes: \"focus:SIZE:x,y;x,y…\" makes what's painted sharp, \"blur:SIZE:…\" blurs it. SIZE is the brush's width as a fraction of the photo's.", ["items": ["type": "string"]]),
                "brush_amount": prop("number", "The strokes' Amount, 1–100 (default 100)."),
                "clear_brushes": prop("boolean", "Removes the strokes there are first."),
                "off": prop("boolean", "Turns Lens Blur off, keeping its settings."),
                "depth_out": prop("string", "Saves the depth to this path as Visualize Depth shows it (PNG or JPEG): near things yellow and red, far ones blue, what's in focus white."),
             ],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: lensBlur),
        Tool(name: "install_depth_model", command: "install-depth-model",
             summary: "Installs the depth model Lens Blur uses for photos without a depth map: a Core ML .mlpackage or .mlmodelc (Depth Anything V2 Small as Apple converted it; scripts/depth-model/install.sh downloads and installs it). Without a path, says whether one is installed.",
             properties: ["path": prop("string", "The .mlpackage or .mlmodelc."), "name": prop("string", "What to call it (default Depth Anything V2 Small)."),
                          "distance": prop("boolean", "The model gives larger numbers to farther things (default: to nearer ones, as Depth Anything V2 does)."),
                          "uninstall": prop("boolean", "Removes the installed one.")],
             required: [], positionals: ["path"], aliases: [:], run: install),
    ]

    static func install(_ a: Arguments) async throws -> ToolOutput {
        if try a.bool("uninstall") { try DepthModel.uninstall(); PhotoDepths.forgetMissing() }
        if let p = try a.optString("path") {
            let url = Operations.path(p)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
            try await DepthModel.install(package: url, name: try a.optString("name"), givesDistance: a.has("distance") ? try a.bool("distance") : nil)
            PhotoDepths.forgetMissing()
        }
        var o: [String: JSON] = ["installed": .bool(DepthModel.isInstalled)]
        if let n = DepthModel.installedName { o["model"] = .string(n); o["path"] = .string(DepthModel.path) } else { o["howToInstall"] = .string(DepthModel.installHint) }
        return ToolOutput(.object(o))
    }

    static func lensBlur(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let before = try ref.settings()
        var e = before, set = false
        func number(_ k: String, _ r: ClosedRange<Double>, _ put: (Double) -> Void) throws {
            guard let v = try a.optDouble(k) else { return }
            try Operations.checkRange(k, v, r); put(v); set = true
        }
        try number("amount", 0...100) { e.lensBlur.amount = $0 }
        try number("boost", 0...100) { e.lensBlur.boost = $0 }
        if let s = try a.optString("shape") {
            guard let v = BokehShape.named(s) else { throw AgentError.badArgument("“shape” is \(shapes.joined(separator: ", ")).") }
            e.lensBlur.shape = v; set = true
        }
        let src = try ref.source()
        func depth() throws -> PhotoDepth {
            do { return try PhotoDepths.compute(url: src.url, isRAW: src.isRAW, lensProfile: e.lens.profile) } catch { throw AgentError.badArgument(error.localizedDescription) }
        }
        if a.has("focus"), a.has("focal_range") { throw AgentError.badArgument("Give focus or focal_range, not both.") }
        if let f = try a.optString("focus") {
            if f.lowercased() == "subject" { e.lensBlur.range = nil } else {
                let n = f.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? .nan }
                guard n.count == 2 || n.count == 4, n.allSatisfy({ (0...1).contains($0) }) else { throw AgentError.badArgument("“focus” is subject, x,y or x,y,w,h, each 0–1.") }
                let w = n.count == 4 ? n[2] : 0, h = n.count == 4 ? n[3] : 0
                let p = Pipeline.onDepthMap(CGPoint(x: n[0], y: n[1]), src.size, e), q = Pipeline.onDepthMap(CGPoint(x: n[0] + w, y: n[1] + h), src.size, e)
                e.lensBlur.range = try depth().focus(x: Double(min(p.x, q.x)), y: Double(min(p.y, q.y)), w: Double(abs(q.x - p.x)), h: Double(abs(q.y - p.y)))
            }
            set = true
        }
        if let t = try a.optString("focal_range") { e.lensBlur.range = try range(t); set = true }
        if try a.bool("clear_brushes") { e.lensBlur.strokes = []; set = true }
        let amount = try a.optDouble("brush_amount") ?? 100
        try Operations.checkRange("brush_amount", amount, 1...100)
        for s in try a.strings("brush") { e.lensBlur.strokes.append(try stroke(s, amount, src.size, e)); set = true }
        let off = try a.bool("off")
        if off { e.lensBlur.active = false } else if set { e.lensBlur.active = true }
        if e != before { try ref.save(e) }

        var o: [String: JSON] = ["lensBlur": try JSON(encoding: e.lensBlur), "changed": .bool(e != before)]
        if let out = try a.optString("depth_out") {
            _ = try depth()
            var v = e; v.lensBlur.active = true
            guard let img = Pipeline.depthView(src, v, maxDimension: 2048, crop: true, focus: true),
                  let cg = Operations.context.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { throw AgentError.badArgument("The depth couldn't be drawn.") }
            let url = Operations.path(out)
            try ExportArguments.checkPreview(url, madeFrom: [ref.master, ref.item.companion].compactMap { $0 })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ImageWriter.encode(cg, format: url.pathExtension.lowercased() == "png" ? .png : .jpeg, quality: 90, metadata: [:]).write(to: url, options: .atomic)
            o["depthOut"] = .string(url.path)
        }
        // the settings are saved either way: they wait for the depth
        do {
            let d = try PhotoDepths.compute(url: src.url, isRAW: src.isRAW, lensProfile: e.lens.profile)
            var j: [String: JSON] = ["source": .string(d.fromFile ? "the photo's own depth map" : d.source), "focalRange": .string(d.range(e.lensBlur).text)]
            if let s = d.subject { j["subject"] = [.number((s.lowerBound * 1000).rounded() / 10), .number((s.upperBound * 1000).rounded() / 10)] }
            o["depth"] = .object(j)
        } catch { o["warnings"] = [.string(error.localizedDescription + (e.lensBlur.active ? " The settings are saved, but nothing is blurred until there is one." : ""))] }
        return ToolOutput(Operations.result(ref, o))
    }

    static func range(_ t: String) throws -> FocalRange {
        let v = t.split(whereSeparator: { $0 == " " || $0 == "," }).map { Double($0) ?? .nan }
        if v.count == 2, v.allSatisfy({ (0...100).contains($0) }), v[0] <= v[1] { return FocalRange(sharp: v[0], v[1]) }
        guard let r = FocalRange(text: t) else { throw AgentError.badArgument("“\(t)”: a focal range is near,far or nearEdge near far farEdge, depths from 0 (near) to 100 (far).") }
        return r
    }

    static func stroke(_ s: String, _ amount: Double, _ size: CGSize, _ e: EditSettings) throws -> LensBlurStroke {
        let p = s.split(separator: ":").map(String.init)
        guard p.count == 3, let k = LensBlurStroke.Kind(rawValue: p[0].lowercased()), let w = Double(p[1]), w > 0, w <= 1 else {
            throw AgentError.badArgument("“\(s)”: a brush is focus:SIZE:x,y;x,y… or blur:SIZE:x,y;x,y…")
        }
        let pts = try p[2].split(separator: ";").map { q -> CurvePoint in
            let n = q.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? .nan }
            guard n.count == 2, n.allSatisfy(\.isFinite) else { throw AgentError.badArgument("“\(q)”: a brush point is x,y.") }
            let c = Pipeline.beforeTransform(CGPoint(x: n[0], y: n[1]), size, e)
            return CurvePoint(c.x, c.y)
        }
        guard !pts.isEmpty else { throw AgentError.badArgument("“\(s)” has no points.") }
        return LensBlurStroke(kind: k, amount: amount, stroke: BrushStroke(points: pts, size: w, hardness: 0.5, flow: 1))
    }
}
