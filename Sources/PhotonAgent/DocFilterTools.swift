import Foundation
import PhotonCore

/// `photon-cli doc filter <doc> <layer> add <kind> [k=v…] | set <n> k=v… | remove <n> | move <n> <to> | clear | mask … | list`
/// and the `photon_doc_filter` MCP tool: Photoshop's Smart Filters on a document layer.
enum DocFilterTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_filter", command: "doc filter",
             summary: """
             A layer's Smart Filters (Photoshop's non-destructive filters), applied in order to the layer's own pixels before its masks and styles. Only image, pixel, text and shape layers take them. action add <kind> [key=value…]: a new filter on top of the stack with Photoshop's defaults (kinds: \(SmartFilterParams.kindsHelp)). set <n> key=value…: change filter n (its number in list, from 1 = the first applied). remove <n>. move <n> <to>: reorder (order matters). clear: every filter and the filter mask. mask reveal|hide|delete|enable|disable|invert|selection: the filter mask (hide = black: no filtering until painted). list (default): the filters and their settings. Keys per kind are listed by list; sizes are px at 100% (gaussian-blur radius=4, unsharp-mask amount=80 radius=1.5 threshold=2, add-noise amount=10% distribution=gaussian mono=on, motion-blur angle=30 distance=20, oil-paint stylization=4 shine=1.3, lens-flare centerx=30 centery=20 lens=35mm, clouds foreground=#ffffff background=#3060a0 seed=7, extrude type=pyramids size=40 depth=60 mode=level-based, lens-correction distortion=12 vertical=-25 angle=1.5 scale=105 edge=edge-extension). lens-correction is Filter ▸ Lens Correction: distortion (Remove Distortion, + fixes barrel), redcyan / greenmagenta / blueyellow (the fringe fixes), vignette and midpoint, vertical / horizontal perspective (−vertical straightens verticals that lean in at the top), angle (degrees clockwise), scale (50–150%) and edge (edge-extension, transparency, black, white); its Auto Correction tab is a lens profile: profile=auto (matched to the photo's camera and lens; the result says which), profile="<profile name>", profile=/path/to/file.lcp or profile=none, with geometric=, ca=, vignette-profile= and auto-scale= (on|off); photon_doc_lens_profiles lists the profiles. adaptive-wide-angle is Filter ▸ Adaptive Wide Angle, which makes what is drawn straight straight and keeps the shapes of the rest: correction=fisheye|perspective|auto|full-spherical (auto goes by the photo's lens profile, full-spherical is for a 2:1 panorama), scale (50–150%), focal (mm) and crop (the sensor's crop factor), all from the photo's metadata when they aren't given; each line= adds a constraint, places in % of the layer before the filter: line=x:y:x:y (straight), line=x:y:x:y:horizontal or :vertical or :<degrees clockwise>, with :bend=<%> for a lens the settings don't quite describe; polygon=x:y:x:y:x:y… keeps something flat; removeline=<n>, removepolygon=<n> and constraints=none take them away; move=x:y shifts the picture in its frame (%). The result lists each constraint, whether it could be used and how straight it came out (px). custom is Filter ▸ Other ▸ Custom: matrix= its 25 weights, row by row (0:0:0:0:0/0:0:-1:0:0/0:-1:5:-1:0/0:0:-1:0:0/0:0:0:0:0), or 9 for the middle 3 × 3 (0:-1:0/-1:5:-1/0:-1:0), scale= what the sum is divided by, offset= levels added; load= and save= read and write Photoshop's .acf files. displace needs map=/path/to/picture (PSD, PNG, JPEG, TIFF…; a copy is kept in the document; none removes it): its red moves pixels across and its green down, 128 not at all, one px a level at horizontal=100 vertical=100 (%), with fit=stretch-to-fit|tile and undefined=wrap-around|repeat-edge-pixels. shear takes points= down:right pairs in % of the layer (0:0/50:20/100:0, right from -50 to 50), a smooth curve the rows follow. blur-gallery (or field-blur, iris-blur, tilt-shift, spin-blur, path-blur, which start with that pin) is Filter ▸ Blur Gallery, a lens-like blur set by pins; each of these adds one, places and lengths in % of the layer (lengths of its width), blur in px, later numbers optional: field=x:y:blur (the blur there, running smoothly to the next pin), iris=x:y:blur:width:height:angle:roundness:inner (sharp inside an ellipse), tilt=x:y:blur:angle:sharp:fade (sharp along a band: half its width, then where the blur is full), spin=x:y:angle:width:height:turn:inner:centre x:centre y (turns what is inside an ellipse, as a spinning wheel; angle in degrees, the centre in % of its half-width and half-height from the middle), path=x:y:x:y…@start:end[:start turn:end turn] (smears along a curve through the points, “c” after a point makes a corner; the speeds are px at each end; the turns are Edit Blur Shapes, degrees clockwise from the path); speed (0–500%), taper, centered and flash (basic-blur, rear-sync-flash) are the paths' settings; strobe, flashes and flashduration are Motion Effects, for both; pins=none removes them all; bokeh, bokehcolor, lightlow and lighthigh (0–255) are its Bokeh settings. box-blur, motion-blur and mosaic saved by earlier versions of Photon measured their size wrongly and keep that look (list shows exact=off); exact=on updates one, which changes how it looks. plug-in is a plug-in's filter (photon_plugins lists them): add takes its identifier or name as the kind, and its own settings; one whose plug-in is missing, off or another version says so in list, keeps its last result, and update=on takes the version installed now. neural is Filter ▸ Neural Filters…, which photon_doc_neural adds and runs again. Every filter also takes enabled=on|off (its eye), blend=<mode> and opacity=0–1 or % (its blending options). With channel:<name> or mask:<layer> as the layer, add runs the filter on that alpha channel for good.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "list (default), add, set, remove, move, clear or mask.",
                               ["enum": ["list", "add", "set", "remove", "move", "clear", "mask"]]),
                "kind": prop("string", "add: the filter kind; set/remove/move: its number in list (from 1); mask: reveal, hide, delete, enable, disable, invert, or selection (filters only inside `selection`)."),
                "selection": SelectionSpec.prop("mask selection: where the filters show. On channel:<name> or mask:<layer>: only there."),
                "channels": DocChannelTools.channelsProp,
                "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}; move: the new number.", ["items": ["type": "string"]]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action", "kind", "set"], aliases: [:], run: run),
    ]

    static func pairs(_ a: Arguments) throws -> [(String, String)] {
        guard let v = a.raw["set"], !v.isNull else { return [] }
        if case .object(let o) = v {
            return o.sorted { $0.key < $1.key }.map { k, j in
                (k.lowercased(), j.string ?? j.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? j.bool.map { $0 ? "on" : "off" } ?? "")
            }
        }
        // a file's path stays whole (map=, load=, save=), and so does profile="<name, with spaces>"
        let words = try a.strings("set"), files = words.filter { w in fileKeys.contains { w.lowercased().hasPrefix($0 + "=") } }
        return try DocLensProfileTools.words(words.filter { !files.contains($0) }) + files.map { w in
            let e = w.firstIndex(of: "=")!
            return (w[..<e].lowercased(), String(w[w.index(after: e)...]))
        }
    }

    private static let fileKeys = ["map", "load", "save"]

    /// The key=value pairs onto a filter, with the files they name: Displace's map, and Custom's .acf files.
    static func apply(_ pairs: [(String, String)], to f: SmartFilter, layer l: DocLayer, doc d: DocOperations.Doc) throws -> SmartFilter {
        func mine(_ k: String) -> Bool { f.kind == .displace && k == "map" || f.kind == .custom && (k == "load" || k == "save") }
        func url(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        var (f, pairs) = try PlugInTools.updated(f, pairs)
        do {
            for (k, v) in pairs where mine(k) && k != "save" {
                if k == "load" { try f.load(customFile: try Data(contentsOf: url(v))) }
                else { f.displaceMap = v.lowercased() == "none" ? nil : try DisplaceMap.load(url(v), into: d.package) }
            }
        } catch { throw AgentError.badArgument("Can't use “\(pairs.first { mine($0.0) }?.1 ?? "")”: \((error as? SmartFilterParams.BadValue)?.description ?? error.localizedDescription)") }
        f = try DocLensProfileTools.apply(pairs.filter { !mine($0.0) }, to: f, layer: l, doc: d)
        if f.kind == .adaptiveWideAngle { f = try DocWideAngle.checked(f, layer: l, doc: d) }
        for (k, v) in pairs where mine(k) && k == "save" { try f.customFile.write(to: url(v), options: .atomic) }
        return f
    }

    /// A filter by number in list (from 1), or by kind (its first one).
    static func index(_ ref: String, in filters: [SmartFilter]) throws -> Int {
        if let n = Int(ref.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) {
            guard filters.indices.contains(n - 1) else {
                throw AgentError.badArgument("The layer has \(filters.count) smart filter\(filters.count == 1 ? "" : "s"); there's no #\(n).")
            }
            return n - 1
        }
        if let i = filters.firstIndex(where: { $0.plugIn?.identifier == ref.lowercased() || $0.kind == .plugIn && $0.label.lowercased() == ref.lowercased() }) { return i }
        guard let k = SmartFilterKind.named(ref) else { throw AgentError.badArgument("“\(ref)”: give a filter's number in list (from 1).") }
        guard let i = filters.firstIndex(where: { $0.kind == k }) else { throw AgentError.badArgument("The layer has no \(k.label).") }
        return i
    }

    static func describe(_ l: DocLayer, in d: PhotonDocument? = nil, lens: LensProfileContext? = nil, size: CGSize? = nil) -> JSON {
        .array(l.filters.enumerated().map { i, f in
            var o: [String: JSON] = ["n": .number(Double(i + 1)), "kind": .string(f.kind.cliName), "label": .string(f.label),
                                     "enabled": .bool(f.enabled), "blend": .string(f.blend.rawValue), "opacity": .number(f.opacity)]
            var vals: [String: JSON] = [:]
            for (k, v) in SmartFilterParams.describe(f) { vals[k] = .string(v) }
            o["values"] = .object(vals)
            if f.kind == .plugIn { o["plugin"] = PlugInTools.describe(f) }
            if let u = f.neural { o["neural"] = .array(u.filters.map { .string("\($0.kind.rawValue): \($0.summary)") }) }
            if let d, let n = NeuralFilters.notice(l, at: i, in: d), f.kind == .neural { o["notice"] = .string("\(n) From here: doc neural update.") }
            if let c = f.channels { o["channels"] = .string(c.label) }
            if f.kind == .adaptiveWideAngle, let s = size { o["constraints"] = DocWideAngle.constraints(f, size: s) }
            if let p = f.lensProfile { o["profile"] = DocLensProfileTools.correctionJSON(p, context: lens) }
            return .object(o)
        })
    }

    static func maskJSON(_ l: DocLayer) -> JSON {
        guard let m = l.filterMask else { return .null }
        return ["enabled": .bool(m.enabled), "linked": .bool(m.linked), "items": .number(Double(m.mask.items.count)),
                "base": .number(m.mask.base), "invert": .bool(m.mask.invert)]
    }

    /// `add`'s kind: one of Photon's, or a plug-in's identifier or name.
    private static func start(_ a: Arguments, _ words: [(String, String)], in d: PhotonDocument, of package: DocumentPackage, layer: DocLayer? = nil) throws -> SmartFilter {
        guard let name = try a.optString("kind") else { throw AgentError.badArgument("add needs a kind: \(SmartFilterParams.kindsHelp).") }
        if SmartFilterKind.named(name) == .neural { throw AgentError.badArgument("Neural Filters are run with doc neural apply (photon_doc_neural), --output smart-filter.") }
        if let layer, SmartFilterKind.named(name) == .adaptiveWideAngle { return .wideAngle(for: LensProfileContext.layer(layer, in: d, package: package)) }
        if let k = SmartFilterKind.named(name), k != .plugIn { return new(k, named: name, words) }
        if let f = try PlugInTools.filter(name, in: d) { return f }
        if SmartFilterKind.named(name) == .plugIn { throw AgentError.badArgument("add needs the plug-in's identifier or name (plugins lists them).") }
        throw AgentError.badArgument("There's no filter or plug-in “\(name)”. The kinds: \(SmartFilterParams.kindsHelp).")
    }

    /// The filter `add` starts from. Each of Filter ▸ Blur Gallery's commands opens with its pin, unless the pins are given.
    private static func new(_ k: SmartFilterKind, named name: String, _ words: [(String, String)]) -> SmartFilter {
        var f = SmartFilter(k)
        if k == .blurGallery, !words.contains(where: { ["field", "iris", "tilt", "spin", "path", "pins"].contains($0.0) }) { f.blurGallery = .starting(name) }
        return f
    }

    /// A filter on an alpha channel: it has no Smart Filters, so its greys change for good.
    private static func run(_ a: Arguments, on s: NamedSelection, _ doc: DocOperations.Doc) async throws -> ToolOutput {
        var d = doc
        let action = (try a.optString("action") ?? "list").lowercased()
        guard action == "add" else { throw AgentError.badArgument("An alpha channel has no Smart Filters to \(action): add changes its pixels.") }
        let words = try pairs(a), start = try start(a, words, in: d.doc, of: d.package), k = start.kind
        guard DocumentChannels.canFilter(k) else { throw AgentError.badArgument("\(k.label) doesn't work on an alpha channel.") }
        let f = try apply(words, to: start, layer: DocChannelTools.standIn(in: d.doc), doc: d), sel = try await SelectionSpec.from(a, in: d)
        do { try DocumentChannels.filter(f, on: s.id, selection: sel?.mask, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
        try DocOperations.save(d)
        return DocChannelTools.answer(["done": .string(f.label), "channel": d.doc.alpha(s.id).map { DocChannelTools.describe($0, in: d) } ?? .null], d)
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let channels = try DocChannelTools.colors(a, in: d)
        if let s = try DocChannelTools.target(try a.string("layer"), in: &d) {
            if channels != nil { throw AgentError.badArgument("“channels” is for a layer's colour channels, not an alpha channel.") }
            return try await run(a, on: s, d)
        }
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let action = (try a.optString("action") ?? "list").lowercased()
        if channels != nil, !["add", "set"].contains(action) { throw AgentError.badArgument("“channels” goes with add and set.") }
        var filters = l.filters
        var mask = l.filterMask
        var changed = false
        func needsPixels() throws {
            guard l.canHaveSmartFilters else {
                throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): smart filters go on image, pixel, text and shape layers (as in Photoshop).")
            }
        }
        switch action {
        case "list":
            break
        case "add":
            try needsPixels()
            let words = try pairs(a)
            try DocOperations.has(modesIn: words, d.doc)
            var f = try apply(words, to: try start(a, words, in: d.doc, of: d.package, layer: l), layer: l, doc: d)
            f.channels = channels
            filters.append(f)
            changed = true
        case "set":
            let i = try index(try a.string("kind"), in: filters)
            let p = try pairs(a)
            try DocOperations.has(modesIn: p, d.doc)
            guard !p.isEmpty || a.has("channels") else { throw AgentError.badArgument("set needs key=value pairs.") }
            filters[i] = try apply(p, to: filters[i], layer: l, doc: d)
            if a.has("channels") { filters[i].channels = channels }
            changed = true
        case "remove", "delete":
            filters.remove(at: try index(try a.string("kind"), in: filters))
            if filters.isEmpty { mask = nil }                 // Photoshop drops the filter mask with the last filter
            changed = true
        case "move":
            let i = try index(try a.string("kind"), in: filters)
            let words = (try? a.strings("set")) ?? []
            let toWord = words.first.map { $0.hasPrefix("to=") ? String($0.dropFirst(3)) : $0 }
            guard let t = toWord.flatMap({ Int($0) }), (1...filters.count).contains(t) else {
                throw AgentError.badArgument("move needs the new number, 1…\(filters.count).")
            }
            let f = filters.remove(at: i)
            filters.insert(f, at: t - 1)
            changed = true
        case "clear":
            filters = []; mask = nil
            changed = true
        case "mask":
            try needsPixels()
            let what = (try a.optString("kind") ?? "reveal").lowercased()
            switch what {
            case "reveal", "add": mask = LayerMask(Mask(base: 1))
            case "hide": mask = LayerMask(Mask(base: 0))
            case "delete", "remove": mask = nil
            case "enable", "disable":
                guard mask != nil else { throw AgentError.badArgument("The layer has no filter mask.") }
                mask?.enabled = what == "enable"
            case "invert":
                guard mask != nil else { throw AgentError.badArgument("The layer has no filter mask.") }
                mask?.mask.invert.toggle()
            case "selection":
                guard let sel = try await SelectionSpec.from(a, in: d) else { throw AgentError.badArgument("mask selection needs the selection.") }
                var m = mask ?? LayerMask(Mask(base: 1))
                m.mask = try DocumentSelection.mask(sel.mask, in: DocumentMaskSpace(layer: l, in: d.doc, linked: m.linked), canvas: d.doc.size, package: d.package)
                mask = m
            default: throw AgentError.badArgument("“\(what)”: mask takes reveal, hide, delete, enable, disable, invert or selection.")
            }
            changed = true
        default:
            throw AgentError.badArgument("“\(action)”: say list, add, set, remove, move, clear or mask.")
        }
        if changed {
            if !filters.isEmpty, mask == nil, action == "add", l.filters.isEmpty { mask = LayerMask(Mask(base: 1)) }   // Photoshop adds a white filter mask
            d.doc.update(l.id) { $0.filters = filters; $0.filterMask = mask }
            try DocOperations.save(d)
        }
        let now = d.doc.layer(l.id) ?? l
        let lens = now.filters.contains { $0.lensProfile != nil } ? LensProfileContext.layer(now, in: d.doc, package: d.package) : nil
        return try DocOperations.result(d, ["filters": describe(now, in: d.doc, lens: lens, size: DocumentRenderer.bounds(of: now, in: d.doc)?.size), "filterMask": maskJSON(now)], layer: l.id)
    }
}
