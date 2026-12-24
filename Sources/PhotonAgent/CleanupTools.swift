import CoreGraphics
import Foundation
import PhotonCore

/// Develop ▸ Remove ▸ Distraction Removal from the command line and MCP: dust, people in the background and
/// window reflections, found by themselves.
///
///     photon-cli distractions dust *.ARW --find-only        (what it would take out)
///     photon-cli distractions dust *.ARW                    (several photos check each other: dust sits still)
///     photon-cli distractions dust sky.ARW --sensitivity 80 --skip 3
///     photon-cli distractions people street.ARW --only 2,3
enum CleanupTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// What fills people's gaps when no engine is named: the better of the ones on this Mac.
    nonisolated(unsafe) static var fillEngine: () -> InpaintEngine = { LaMaModel.engine() ?? ContentAwareEngine() }
    static let kinds = ["dust", "people", "reflections"]

    static let all: [Tool] = [
        Tool(name: "remove_distractions", command: "distractions",
             summary: "Develop's Remove ▸ Distraction Removal. dust finds sensor dust (small, soft, round shadows) and heals it with ordinary Remove spots on a “Dust” layer; light switches, sockets, ceiling lights, knobs, birds and texture are left alone, so it would rather miss a faint spot. Give it every photo of a shoot at once: dust sits at the same place on the sensor in all of them, which confirms faint spots and rules out things. people finds people in the background and leaves out who the photo is of; each is filled on a “People” layer. reflections needs an engine Photon doesn't come with. find_only lists what was found, numbered, without changing anything; skip and only pick from those numbers.",
             properties: [
                "kind": prop("string", "dust, people or reflections.", ["enum": .array(kinds.map { .string($0) })]),
                "photos": prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1).", ["items": ["type": "string"]]),
                "find_only": prop("boolean", "Only list what's found."),
                "sensitivity": prop("number", "dust: 0–100 (default 50). Higher finds fainter spots, and more that aren't dust."),
                "only": prop(["array", "string", "number"], "Take out only these numbers (one photo at a time).", ["items": ["type": "number"]]),
                "skip": prop(["array", "string", "number"], "Leave these numbers (one photo at a time).", ["items": ["type": "number"]]),
                "engine": prop("string", "people: the engine that fills the gaps, from list_engines. Default: LaMa when it's installed, else content-aware."),
                "include_subject": prop("boolean", "people: take out whoever the photo is of too."),
             ], required: ["kind", "photos"], positionals: ["kind", "photos"], aliases: [:], run: run),
        Tool(name: "visualize_spots", command: "visualize-spots",
             summary: "The Remove tool's Visualize Spots: the edited photo as white outlines on black, where dust shows as small dots and rings.",
             properties: [
                "photo": prop("string", "The photo."),
                "threshold": prop("number", "0–100 (default 50): higher shows fainter spots."),
                "long_edge": prop("integer", "Longest side in pixels (default 2048)."),
                "out": prop("string", "Also save the picture to this path (PNG)."),
             ], required: ["photo"], positionals: ["photo"], aliases: [:], run: visualize),
    ]

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let kind = try a.string("kind").lowercased()
        guard kinds.contains(kind) else { throw AgentError.badArgument("The kind is \(kinds.joined(separator: ", ")), not “\(kind)”.") }
        var refs: [PhotoRef] = [], seen: Set<URL> = []
        for r in try a.strings("photos").map(PhotoRef.resolve) where seen.insert(r.id).inserted { refs.append(r) }
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        if let v = refs.first(where: { $0.item.isVideo }) { throw AgentError.badArgument("distractions is for photos, and \(v.id.lastPathComponent) is a video.") }
        func numbers(_ k: String) throws -> Set<Int>? {
            guard let v = a.raw[k], !v.isNull else { return nil }
            let n = try v.number.map { [$0] } ?? a.numbers(v, k)
            guard n.allSatisfy({ $0 == $0.rounded() && $0 >= 1 }) else { throw AgentError.badArgument("“\(k)” is the numbers find_only lists: 1, 2, …") }
            guard refs.count == 1 else { throw AgentError.badArgument("“\(k)” goes with one photo: every photo has its own numbers.") }
            return Set(n.map(Int.init))
        }
        let pick = Pick(only: try numbers("only"), skip: try numbers("skip") ?? [], findOnly: try a.bool("find_only"))
        guard pick.only == nil || pick.skip.isEmpty else { throw AgentError.badArgument("Give “only” or “skip”, not both.") }
        switch kind {
        case "dust": return try dust(a, refs, pick)
        case "people": return try await people(a, refs, pick)
        default: return try await reflections(refs, pick)
        }
    }

    struct Pick {
        var only: Set<Int>?
        var skip: Set<Int>
        var findOnly: Bool
        func check(_ count: Int, _ what: String) throws {
            if let n = (only ?? skip).max(), n > count { throw AgentError.badArgument("There's no \(what) \(n): \(count == 0 ? "none was found" : "\(count) found").") }
        }
        func takes(_ n: Int) -> Bool { only?.contains(n) ?? !skip.contains(n) }
    }

    /// A place on the uncropped photo → in the edited view.
    private static func view(_ p: CGPoint, _ c: CropRect) -> (x: Double, y: Double) { c.isFull ? (p.x, p.y) : ((p.x - c.x) / c.w, (p.y - c.y) / c.h) }
    private static func short(_ v: Double, _ places: Double = 1e4) -> JSON { .number((v * places).rounded() / places) }

    private static func dust(_ a: Arguments, _ refs: [PhotoRef], _ pick: Pick) throws -> ToolOutput {
        let sensitivity = try a.optDouble("sensitivity") ?? DustDetector.defaultSensitivity
        guard (0...100).contains(sensitivity) else { throw AgentError.badArgument("“sensitivity” is 0 to 100.") }
        var frames: [DustDetector.Frame] = [], errors: [URL: String] = [:]
        for r in refs {
            do { try autoreleasepool { frames.append(.init(id: r.id, try r.source(), try r.settings(), sensitivity: sensitivity)) } }
            catch { if refs.count == 1 { throw error }; errors[r.id] = error.localizedDescription }
        }
        let found = Dictionary(zip(frames.map(\.id), DustDetector.confirm(frames)), uniquingKeysWith: { x, _ in x })
        var rows: [JSON] = [], total = 0
        for r in refs {
            var o: [String: JSON] = ["photo": .string(r.id.path)]
            if let e = errors[r.id] { o["error"] = .string(e); rows.append(.object(o)); continue }
            let spots = found[r.id] ?? []
            try pick.check(spots.count, "spot")
            let go = pick.findOnly ? [] : spots.indices.filter { pick.takes($0 + 1) }
            let crop = try r.settings().crop
            o["spots"] = .array(spots.enumerated().map { n, s in
                let p = view(CGPoint(x: s.x, y: s.y), crop)
                var d: [String: JSON] = ["number": .number(Double(n + 1)), "x": short(p.x), "y": short(p.y), "size": short(s.radius * 2 / (crop.isFull ? 1 : crop.w)),
                                         "darkens": short(1 - exp(-s.depth), 1e3), "confidence": short(s.confidence, 100)]
                if refs.count > 1 { d["frames"] = .number(Double(s.frames)) }
                if !(0...1).contains(p.x) || !(0...1).contains(p.y) { d["outsideCrop"] = true }
                if !pick.findOnly { d["removed"] = .bool(go.contains(n)) }
                return .object(d)
            })
            if !go.isEmpty {
                do {
                    try FileLock.hold(r.master.deletingPathExtension(), kind: "tool", wait: 120) {
                        guard let e = DustDetector.healed(try r.source(), try r.settings(), spots: go.map { spots[$0] }) else { return }
                        try r.save(e)
                    }
                    total += go.count
                } catch { if refs.count == 1 { throw error }; o["error"] = .string(error.localizedDescription) }
            }
            if let n = r.note { o["note"] = .string(n) }
            rows.append(.object(o))
        }
        var out: [String: JSON] = ["photos": .array(rows)]
        if !pick.findOnly { out["removed"] = .number(Double(total)); out["layer"] = .string(DustDetector.layerName) }
        return ToolOutput(.object(out))
    }

    private static func people(_ a: Arguments, _ refs: [PhotoRef], _ pick: Pick) async throws -> ToolOutput {
        let named = try a.optString("engine")
        let engine: InpaintEngine? = pick.findOnly ? nil : try named.map(Operations.engine) ?? fillEngine()
        let subject = try a.bool("include_subject")
        var rows: [JSON] = [], total = 0
        for r in refs {
            var o: [String: JSON] = ["photo": .string(r.id.path)]
            do {
                let src = try r.source(), before = try r.settings(), all = PeopleCleanup.find(src, before)
                try pick.check(all.count, "person")
                // naming somebody by number is asking for them, whoever the photo is of
                let gone = engine == nil ? [] : all.filter { pick.takes($0.id + 1) && (pick.only != nil || subject || !$0.isSubject) }
                o["people"] = .array(all.map { p in
                    let at = view(p.box.origin, before.crop), k = before.crop.isFull ? (1.0, 1.0) : (before.crop.w, before.crop.h)
                    var d: [String: JSON] = ["number": .number(Double(p.id + 1)), "rect": .array([short(at.x), short(at.y), short(p.box.width / k.0), short(p.box.height / k.1)]),
                                             "subject": .bool(p.isSubject)]
                    if engine != nil { d["removed"] = .bool(gone.contains { $0.id == p.id }) }
                    return .object(d)
                })
                if let engine, !gone.isEmpty {
                    let after = try await PeopleCleanup.remove(gone, of: all, from: src, before, photo: r.master, engine: engine)
                    try save(after, over: before, r)
                    total += gone.count
                }
            } catch { if refs.count == 1 { throw error }; o["error"] = .string(error.localizedDescription) }
            if let n = r.note { o["note"] = .string(n) }
            rows.append(.object(o))
        }
        var out: [String: JSON] = ["photos": .array(rows)]
        if let engine { out["removed"] = .number(Double(total)); out["engine"] = .string(engine.id); out["layer"] = .string(PeopleCleanup.layerName) }
        return ToolOutput(.object(out))
    }

    /// Saves what took a while to work out, unless the photo was edited meanwhile (its new fills go then).
    private static func save(_ after: EditSettings, over before: EditSettings, _ r: PhotoRef) throws {
        do {
            try FileLock.hold(r.master.deletingPathExtension(), kind: "tool", wait: 120) {
                guard try r.settings() == before else { throw AgentError.badArgument("\(r.id.lastPathComponent) was changed meanwhile: try again.") }
                try r.save(after)
            }
        } catch {
            let old = Set(DocumentFactory.fills(of: before))
            for f in DocumentFactory.fills(of: after) where !old.contains(f) { FillStore.discard(f, for: r.master) }
            throw error
        }
    }

    private static func reflections(_ refs: [PhotoRef], _ pick: Pick) async throws -> ToolOutput {
        guard let engine = ReflectionEngines.available().first else {
            throw AgentError.notFound("There's no engine for reflections on this Mac: taking one out well needs a model trained for it, and none comes with Photon.")
        }
        guard !pick.findOnly else { return ToolOutput(["engine": .string(engine.id)]) }
        for r in refs {
            let before = try r.settings()
            try save(try await ReflectionCleanup.remove(from: try r.source(), before, photo: r.master, engine: engine), over: before, r)
        }
        return ToolOutput(["photos": .array(refs.map { ["photo": .string($0.id.path)] }), "engine": .string(engine.id), "layer": .string(ReflectionCleanup.layerName)])
    }

    static func visualize(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let t = try a.optDouble("threshold") ?? VisualizeSpots.defaultThreshold, edge = try a.optInt("long_edge") ?? 2048
        guard (0...100).contains(t) else { throw AgentError.badArgument("“threshold” is 0 to 100.") }
        guard (16...8192).contains(edge) else { throw AgentError.badArgument("“long_edge” is 16…8192 pixels.") }
        let img = VisualizeSpots.apply(try Operations.renderView(ref, view: .edited, longEdge: edge).image, threshold: t)
        let cg = try Operations.drawGuides(img, nil, try ref.source())
        let data = ImageWriter.encode(cg, format: .png, quality: 100, metadata: [:])
        var o: [String: JSON] = ["threshold": .number(t), "width": .number(Double(cg.width)), "height": .number(Double(cg.height))]
        if let out = try a.optString("out") {
            let url = Operations.path(out)
            try ExportArguments.checkPreview(url, madeFrom: [ref.master, ref.item.companion].compactMap { $0 })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            o["path"] = .string(url.path)
        }
        return ToolOutput(Operations.result(ref, o), image: data, mimeType: "image/png")
    }
}
