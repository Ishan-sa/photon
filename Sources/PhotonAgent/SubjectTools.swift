import CoreGraphics
import CoreImage
import Foundation
import PhotonCore

/// Select Subject's engines for agents: list them, run one on a photo, and choose one when a
/// layer mask uses the subject (`subject` / `background` specs).
///
///     photon-cli subject-engines
///     photon-cli subject-mask a.jpg --engine fal --out subject.png
///     photon-cli add-layer a.jpg develop --params '{"exposure":0.5}' --mask subject --subject-engine cloud
enum SubjectTools {
    static let engineProp: JSON = .object([
        "type": "string",
        "description": .string("Select Subject's engine for subject / background masks: \(SubjectEngineChoice.help). auto follows Photon's Settings (Cloud when a cloud service is set up, else the device). A cloud engine that fails falls back to the device, and the result says why. The subject is kept for the photo, so the app and exports use it."),
        "enum": .array((["auto", "cloud", "device"] + SubjectEngines.ids).map { .string($0) }),
    ])

    /// The same choice for document masks (`doc mask … subject`).
    static let docEngineProp: JSON = .object([
        "type": "string",
        "description": .string("Select Subject's engine for subject / background mask specs: \(SubjectEngineChoice.help). auto follows Photon's Settings (Cloud when a cloud service is set up, else the device). A cloud engine that fails falls back to the device, then Apple Vision, and subjectNote says why. A cloud or model result is frozen into the document with its recipe."),
        "enum": .array((["auto", "cloud", "device"] + SubjectEngines.ids).map { .string($0) }),
    ])

    static let all: [Tool] = [
        Tool(name: "list_subject_engines", command: "subject-engines",
             summary: "Select Subject engines and whether each is ready: vision (Apple Vision, built in), model (BiRefNet Core ML model, after `photon-cli install-subject-model`), and cloud services with the user's own key set up in Photon ▸ Settings ▸ AI & Remove (fal = fal.ai BiRefNet v2, replicate, leonardo = remove.bg's API at Leonardo.Ai, custom = your own server). Also says what Photon's setting (Cloud / Device) is and which engine auto would use now.",
             properties: [:], required: [], positionals: [], aliases: [:], run: list),
        Tool(name: "subject_mask", command: "subject-mask",
             summary: "Runs Select Subject on a photo (with its edits, before crop, as the app's masks see it) with the chosen engine and keeps the result for the photo, so its subject / background layer masks and exports use it. Optionally saves the mask as a PNG (white = subject). Returns the engine that ran, the subject's share of the photo and any fallback notice.",
             properties: [
                "photo": .object(["type": "string", "description": "Path to a photo, or a virtual copy's id."]),
                "engine": engineProp,
                "out": .object(["type": "string", "description": "Also save the mask here (PNG)."]),
                "long_edge": .object(["type": "integer", "description": "Size the subject is worked out at (default 2048)."]),
             ],
             required: ["photo"], positionals: ["photo"], aliases: ["subject-engine": "engine"], run: subjectMask),
    ]

    static func list(_ a: Arguments) throws -> ToolOutput {
        let plan = SubjectEngines.plan()
        let engines: [JSON] = SubjectEngines.statuses().map { s in
            ["id": .string(s.id), "name": .string(s.name), "processing": .string(s.processing.rawValue),
             "ready": .bool(s.ready), "detail": .string(s.detail)]
        }
        var o: [String: JSON] = [
            "engines": .array(engines),
            "processing": .string(SubjectSettings.processing?.rawValue ?? "auto"),
            "effectiveProcessing": .string(SubjectEngines.effectiveProcessing.rawValue),
            "autoUses": .string(plan.primary.id),
            "fallbacks": .array(plan.engines.dropFirst().map { .string($0.id) }),
        ]
        if let n = plan.note { o["note"] = .string(n) }
        return ToolOutput(.object(o))
    }

    static func choice(_ a: Arguments, _ key: String) throws -> SubjectEngineChoice? {
        guard let s = try a.optString(key) else { return nil }
        guard let c = SubjectEngineChoice(s) else {
            throw AgentError.badArgument("Unknown Select Subject engine “\(s)”. Use \(SubjectEngineChoice.help).")
        }
        return c
    }

    static func subjectMask(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let e = try ref.settings()
        let src = try ref.source()
        let edge = CGFloat(try a.optInt("long_edge") ?? 2048)
        guard (64...8192).contains(edge) else { throw AgentError.badArgument("“long_edge” is 64…8192 pixels.") }
        let c = try choice(a, "engine") ?? .auto
        let base = Pipeline.develop(src, e, maxDimension: edge)
        let key = Pipeline.subjectKey(src, e)
        let plan = SubjectEngines.plan(c)
        guard let cg = SubjectEngines.cgImage(base, maxEdge: edge) else { throw AgentError.badArgument("Couldn't render the photo.") }
        let run = await SubjectEngines.run(cg, plan: plan)
        // keep it for the photo: cloud and model results on disk; Vision's is what renders anyway
        SubjectMasker.prime(key, SubjectEngines.ciImage(run.mask))
        if run.engineID == "vision" { SubjectMaskStore.remove(key) } else { try? SubjectMaskStore.save(run.mask, key: key, engine: run.engineID) }
        var o: [String: JSON] = ["engine": .string(run.engineID), "engineName": .string(run.engineName),
                                 "width": .number(Double(run.mask.width)), "height": .number(Double(run.mask.height)),
                                 "coverage": .number((coverage(run.mask) * 1000).rounded() / 1000)]
        if let n = run.notice { o["notice"] = .string(n) }
        if let out = try a.optString("out") {
            let url = Operations.path(out)
            try ExportArguments.checkPreview(url, madeFrom: [ref.master, ref.item.companion].compactMap { $0 })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ImageWriter.encode(run.mask, format: .png, quality: 100, metadata: [:]).write(to: url, options: .atomic)
            o["path"] = .string(url.path)
        }
        return ToolOutput(Operations.result(ref, o))
    }

    /// Share of the mask that's selected (0…1).
    static func coverage(_ m: CGImage) -> Double {
        let g = SubjectEngines.greyBytesOf(m)
        guard !g.isEmpty else { return 0 }
        return Double(g.reduce(0) { $0 + Int($1) }) / Double(g.count * 255)
    }

    /// For add_layer / update_layer: when `mask` reads the subject, makes sure the photo's subject
    /// comes from the chosen engine. With no engine named, a subject already kept for the photo is
    /// reused (no new cloud call). Returns notes for the result.
    /// Object Selection boxes in the mask run the engine too (BiRefNet on the box's crop; see
    /// `ObjectSelection`).
    static func prepare(_ ref: PhotoRef, _ e: EditSettings, mask: Mask?, engine: SubjectEngineChoice?) async throws -> [String: JSON] {
        var o = try await prepareObjects(ref, e, mask: mask, engine: engine)
        for (k, v) in try await prepareSubject(ref, e, mask: mask, engine: engine, objects: !o.isEmpty) { o[k] = v }
        return o
    }

    /// The Object Selection boxes in `mask`, with the chosen engine where one fits.
    static func prepareObjects(_ ref: PhotoRef, _ e: EditSettings, mask: Mask?, engine: SubjectEngineChoice?) async throws -> [String: JSON] {
        let boxes: [CGRect] = (mask?.items ?? []).compactMap {
            if case .object(let x, let y, let w, let h) = $0.shape { return CGRect(x: x, y: y, width: w, height: h) }
            return nil
        }
        guard !boxes.isEmpty else { return [:] }
        let src = try ref.source()
        let key = Pipeline.subjectKey(src, e)
        let c = engine ?? .auto
        let base = ObjectSelection.plan(c).engines.isEmpty ? CIImage.empty() : Pipeline.develop(src, e, maxDimension: 2048)
        var o: [String: JSON] = [:]
        for box in boxes {
            let run = await ObjectSelection.prepare(base: base, box: box, key: key, choice: c)
            if o["objectEngine"] == nil { o["objectEngine"] = .string(run.engine); o["objectEngineName"] = .string(run.engineName) }
            if o["objectNote"] == nil, let n = run.notice { o["objectNote"] = .string(n) }
        }
        return o
    }

    static func prepareSubject(_ ref: PhotoRef, _ e: EditSettings, mask: Mask?, engine: SubjectEngineChoice?, objects: Bool) async throws -> [String: JSON] {
        guard let mask, mask.items.contains(where: { DocumentMasks.usesSubject($0.shape) }) else {
            if engine != nil, !objects { return ["subjectNote": "The mask doesn't use the subject, so no Select Subject engine ran."] }
            return [:]
        }
        let src = try ref.source()
        let key = Pipeline.subjectKey(src, e)
        let c = engine ?? .auto
        let plan = SubjectEngines.plan(c)
        if engine == nil, let kept = SubjectMaskStore.engine(for: key) {
            return ["subjectEngine": .string(kept), "subjectNote": .string("Used the subject already worked out for this photo (\(kept)).")]
        }
        if plan.isVisionOnly {
            SubjectMaskStore.remove(key)
            SubjectMasker.forget(key)
            var o: [String: JSON] = ["subjectEngine": "vision"]
            if let n = plan.note { o["subjectNote"] = .string(n) }
            return o
        }
        let base = Pipeline.develop(src, e, maxDimension: 2048)
        let (name, notice) = await SubjectMasker.prepare(base: base, key: key, choice: c, persist: true)
        var o: [String: JSON] = ["subjectEngine": .string(SubjectMaskStore.engine(for: key) ?? "vision"), "subjectEngineName": .string(name)]
        if let notice { o["subjectNote"] = .string(notice) }
        return o
    }

    /// For set_settings / apply_preset: when the change brings a layer mask that reads the subject
    /// (or names an engine), makes sure the photo's subject comes from the chosen engine, as
    /// add_layer does. Returns notes for the result.
    static func prepareLayers(_ ref: PhotoRef, before: EditSettings, after e: EditSettings, engine: SubjectEngineChoice?) async throws -> [String: JSON] {
        let old = Set(before.layers.compactMap(\.mask))
        let added = e.layers.compactMap(\.mask).filter { !old.contains($0) }
        let reads = { (m: Mask) in m.items.contains { item in
            if case .object = item.shape { return true }
            return DocumentMasks.usesSubject(item.shape)
        } }
        let all = e.layers.compactMap(\.mask).filter(reads)
        guard engine != nil || added.contains(where: reads) else { return [:] }
        return try await prepare(ref, e, mask: all.isEmpty ? nil : Mask(base: 0, items: all.flatMap(\.items)), engine: engine)
    }
}
