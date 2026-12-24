import CoreGraphics
import CoreImage
import Foundation
import PhotonCore

/// What a tool returns: a JSON result, and for previews the image itself.
public struct ToolOutput: Sendable {
    public var json: JSON
    public var image: Data?
    public var mimeType: String?
    public init(_ json: JSON, image: Data? = nil, mimeType: String? = nil) {
        self.json = json; self.image = image; self.mimeType = mimeType
    }

    /// Says which arguments did nothing in this call (a pencil flag on a gradient, say).
    func noting(ignored: [String]) -> ToolOutput {
        guard !ignored.isEmpty, case .object(var o) = json else { return self }
        o["ignored"] = .array(ignored.map { .string($0) })
        o["ignoredNote"] = "These arguments don't go with the rest of this call and did nothing."
        var out = self
        out.json = .object(o)
        return out
    }
}

/// The operations behind photon-cli and photon-mcp. Every edit is read from and written to the
/// photo's `<photo>.photon.json` sidecar, the same file the app uses.
public enum Operations {
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])
    /// Export progress (done, total), for the command line.
    nonisolated(unsafe) public static var exportProgress: (@Sendable (Int, Int) -> Void)?
    /// Which Remove engines exist. Tests replace it so nothing loads a model or reads the Keychain.
    nonisolated(unsafe) public static var engineCatalog: @Sendable () -> [InpaintEngine] = { EngineCatalog.available() }

    static func path(_ s: String) -> URL {
        URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL
    }

    // MARK: Browsing

    static func list(_ a: Arguments) throws -> ToolOutput {
        let folder = path(try a.string("folder"))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw AgentError.notFound("No folder at \(folder.path).")
        }
        let fm = FileManager.default
        let photos = try PhotoScanner.scan(folder, virtualCopies: true).map { it in
            let legacy = it.master.deletingLastPathComponent().appendingPathComponent(it.master.lastPathComponent + Sidecar.legacySuffix)
            // a sidecar can hold only snapshots, so look inside it (without touching it)
            let edited = fm.fileExists(atPath: legacy.path) || (PhotoRef.peek(it.id).map { !$0.isDefault } ?? false)
            return ListedPhoto(path: it.id.path, name: it.id.lastPathComponent, raw: it.isRAW, companion: it.companion?.path,
                               copy: it.copyIndex, edited: edited, video: it.isVideo ? VideoTools.rounded(VideoInfo.read(it.master).duration) : nil)
        }
        return ToolOutput(["folder": .string(folder.path), "count": .number(Double(photos.count)), "photos": try JSON(encoding: photos)])
    }

    static func info(_ a: Arguments) throws -> ToolOutput {
        ToolOutput(try JSON(encoding: try PhotoRef.resolve(try a.string("photo")).info()))
    }

    static func getSettings(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        return ToolOutput(result(ref, ["settings": try JSON(encoding: try ref.settings())]))
    }

    static func result(_ ref: PhotoRef, _ fields: [String: JSON]) -> JSON {
        var o = fields
        o["photo"] = .string(ref.id.path)
        if let n = ref.note { o["note"] = .string(n) }
        return .object(o)
    }

    // MARK: Settings

    /// Short names for settings whose own names are long.
    static let shortKeys: [String: [String]] = [
        "sharpen": ["detail", "sharpenAmount"], "noise": ["detail", "noiseLuminance"], "colorNoise": ["detail", "noiseColor"],
        "vignette": ["effects", "vignetteAmount"], "grain": ["effects", "grainAmount"],
        "lensProfile": ["lens", "profile"], "defringe": ["lens", "removeChromaticAberration"],
        "chromaticAberration": ["lens", "removeChromaticAberration"],
        "kelvin": ["light", "whiteBalance", "kelvin"], "kelvinTint": ["light", "whiteBalance", "tint"],
        "profile": ["light", "profile", "name"], "profileAmount": ["light", "profile", "amount"],
        "monochrome": ["light", "treatment", "monochrome"],
        "blurAmount": ["lensBlur", "amount"], "bokeh": ["lensBlur", "shape"], "bokehBoost": ["lensBlur", "boost"], "hdrLimit": ["hdr", "limit"],
    ]
    static let hslProps = ["hue", "saturation", "luminance"]
    static func band(_ name: String) -> Int? {
        ColorBand.allCases.first { $0.label.lowercased() == name.lowercased() }?.rawValue
    }
    static var bandNames: String { ColorBand.allCases.map { $0.label.lowercased() }.joined(separator: ", ") }

    /// `exposure` → light.exposure, `rotate` → transform.rotate, `w` → crop.w, `sharpen` →
    /// detail.sharpenAmount, `saturation.blue` → hsl.saturation.5; other dotted paths as given.
    static func settingPath(_ key: String) throws -> [String] {
        let k = key.trimmingCharacters(in: .whitespaces)
        if let p = shortKeys[k] { return p }
        if k.contains(".") {
            var p = k.split(separator: ".").map(String.init)
            if let full = prefixAliases[p[0]] { p = full.split(separator: ".").map(String.init) + p.dropFirst() }   // curve.lights
            if p.count == 4, p[0] == "light", p[1] == "treatment", p[2] == "mix", Int(p[3]) == nil {             // mix.red
                guard let i = band(p[3]) else { throw AgentError.badArgument("“\(k)”: no colour band “\(p[3])” (use \(bandNames)).") }
                p[3] = String(i)
            }
            if p.count == 2, hslProps.contains(p[0]) { p.insert("hsl", at: 0) }     // saturation.blue
            if p.count == 3, p[0] == "hsl", hslProps.contains(p[1]), Int(p[2]) == nil {
                guard let i = band(p[2]) else { throw AgentError.badArgument("“\(k)”: no colour band “\(p[2])” (use \(bandNames)).") }
                p[2] = String(i)
            }
            return p
        }
        let d = try schema()
        let top = d.object ?? [:]
        // groups of plain values, Develop's own first
        let groups = ["light", "transform", "crop"] + top.keys.sorted().filter { top[$0]?.object != nil && !["light", "transform", "crop"].contains($0) }
        for g in groups where d[g]?[k] != nil { return [g, k] }
        if top[k] != nil { return [k] }
        let known = groups.flatMap { d[$0]?.object?.keys.sorted() ?? [] }
        throw AgentError.badArgument("Unknown setting “\(k)”. Use one of \(known.joined(separator: ", ")), \(shortKeys.keys.sorted().joined(separator: ", ")), quarterTurns, hsl.saturation.blue (or saturation.blue), or a dotted path like light.exposure.")
    }

    /// `set` as ["k=v", …], "k=v" or {"k": v}.
    static func assignments(_ a: Arguments) throws -> [(String, JSON)] {
        guard let v = a.raw["set"], !v.isNull else { return [] }
        if let o = v.object { return o.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
        return try a.strings("set").map { s in
            guard let eq = s.firstIndex(of: "=") else { throw AgentError.badArgument("“\(s)”: write key=value.") }
            return (String(s[..<eq]), JSON.loose(String(s[s.index(after: eq)...])))
        }
    }

    static func objectArgument(_ v: JSON?, _ name: String) throws -> JSON? {
        guard let v, !v.isNull else { return nil }
        let j: JSON
        if let s = v.string {
            do { j = try JSON.parse(s) } catch { throw AgentError.badArgument("“\(name)” isn't valid JSON.") }
        } else { j = v }
        guard j.object != nil else { throw AgentError.badArgument("“\(name)” must be a JSON object.") }
        return j
    }

    static func setSettings(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let current = try ref.settings()
        let replace = try a.bool("replace")
        var tree = try filled(try JSON(encoding: replace ? EditSettings() : current))
        var leaves: [[String]] = []
        let patch = try objectArgument(a.raw["patch"], "patch")
        let sets = try assignments(a)
        let curveSets = try curves(a)
        guard patch != nil || !sets.isEmpty || !curveSets.isEmpty || replace else {
            throw AgentError.badArgument("Give a settings patch (JSON) and/or set key=value pairs.")
        }
        if var patch {
            patch = try bandsToArrays(patch, current: tree)
            try tree.checkKeys(of: patch)
            tree = tree.merging(patch)
            leaves += Self.leaves(patch)
        }
        for (k, v) in sets {
            let p = try settingPath(k)
            tree = try tree.setting(p, to: v)
            if v.object == nil && v.array == nil { leaves.append(p) }
        }
        for (channel, pts) in curveSets { tree = try tree.setting(["toneCurve", channel], to: pts) }
        try checkRanges(tree)
        try checkDevelopRanges(tree)
        let e = try decodeSettings(tree, checking: leaves)
        try validate(e, hdr: LinearDNG.isMerged(ref.master))
        let engine = try SubjectTools.choice(a, "subject_engine")
        try ref.save(e)
        var out = ["settings": try JSON(encoding: e)]
        let w = warnings(e, isRAW: ref.item.isRAW)
        if !w.isEmpty { out["warnings"] = .array(w.map { .string($0) }) }
        for (k, v) in try await SubjectTools.prepareLayers(ref, before: current, after: e, engine: engine) { out[k] = v }
        return ToolOutput(result(ref, out))
    }

    /// Paths of the plain values in a patch (not descending into arrays).
    static func leaves(_ j: JSON, _ prefix: [String] = []) -> [[String]] {
        guard let o = j.object else { return j.array == nil ? [prefix] : [] }
        return o.flatMap { leaves($0.value, prefix + [$0.key]) }
    }

    static func value(_ j: JSON, at p: [String]) -> JSON? {
        var cur: JSON? = j
        for k in p {
            if let i = Int(k), let arr = cur?.array { cur = arr.indices.contains(i) ? arr[i] : nil } else { cur = cur?[k] }
        }
        return cur
    }

    /// Decodes settings and makes sure every value given was really used (the sidecar decoder
    /// quietly falls back to defaults for values of the wrong type).
    static func decodeSettings(_ tree: JSON, checking leaves: [[String]]) throws -> EditSettings {
        let e: EditSettings
        do { e = try tree.decode(EditSettings.self) } catch { throw AgentError.badArgument("Settings couldn't be read: \(describe(error))") }
        let given = tree["layers"]?.array?.count ?? 0
        if e.layers.count != given {
            throw AgentError.badArgument("Only \(e.layers.count) of \(given) layers could be read; check the layers against get_settings output.")
        }
        let back = try filled(try JSON(encoding: e))
        for p in leaves {
            let want = value(tree, at: p), got = value(back, at: p)
            if want != got {
                throw AgentError.badArgument("“\(p.joined(separator: "."))” can't be \(want?.serialized() ?? "null") (Photon read it as \(got?.serialized() ?? "nothing")).")
            }
        }
        return e
    }

    /// In a patch, `"hsl": {"saturation": {"blue": -30}}` sets single bands of the current values.
    static func bandsToArrays(_ patch: JSON, current: JSON) throws -> JSON {
        guard case .object(var p) = patch, case .object(var h) = p["hsl"] ?? .null else { return patch }
        for prop in hslProps {
            guard let bands = h[prop]?.object else { continue }
            var arr = current["hsl"]?[prop]?.array ?? Array(repeating: .number(0), count: ColorBand.allCases.count)
            for (name, v) in bands {
                guard let i = band(name), arr.indices.contains(i) else {
                    throw AgentError.badArgument("“hsl.\(prop).\(name)”: no colour band “\(name)” (use \(bandNames)).")
                }
                arr[i] = v
            }
            h[prop] = .array(arr)
        }
        p["hsl"] = .object(h)
        return .object(p)
    }

    static let detailRanges: [String: ClosedRange<Double>] = [
        "sharpenAmount": 0...150, "sharpenRadius": 0.5...3, "sharpenDetail": 0...100, "sharpenMasking": 0...100,
        "noiseLuminance": 0...100, "noiseColor": 0...100,
    ]

    static func checkRange(_ name: String, _ v: Double, _ r: ClosedRange<Double>) throws {
        guard v.isFinite, r.contains(v) else {
            throw AgentError.badArgument("\(name) = \(v) is out of range (\(r.lowerBound)…\(r.upperBound)).")
        }
    }

    /// Ranges checked before decoding, where the sidecar decoder would quietly clamp or pad.
    static func checkRanges(_ tree: JSON) throws {
        for prop in hslProps {
            guard let v = tree["hsl"]?[prop], !v.isNull else { continue }
            guard let a = v.array, a.count == ColorBand.allCases.count else {
                throw AgentError.badArgument("hsl.\(prop) is \(ColorBand.allCases.count) numbers, one per band (\(bandNames)).")
            }
            for (i, n) in a.enumerated() {
                let name = "hsl.\(prop).\(ColorBand(rawValue: i)!.label.lowercased())"
                guard let x = n.number else { throw AgentError.badArgument("\(name) must be a number.") }
                try checkRange(name, x, -100...100)
            }
        }
        for (group, ranges) in groupRanges {
            for (k, r) in ranges {
                if let n = tree[group]?[k]?.number { try checkRange("\(group).\(k)", n, r) }
            }
        }
    }

    /// Ranges of the Develop sections with their own scales (light and transform are checked in `validate`).
    static let groupRanges: [String: [String: ClosedRange<Double>]] = [
        "detail": detailRanges,
        "lens": ["profileVignetting": 0...200, "distortion": -100...100, "vignetting": -100...100, "vignettingMidpoint": 0...100,
                 "purpleAmount": 0...20, "purpleHueLow": 0...100, "purpleHueHigh": 0...100,
                 "greenAmount": 0...20, "greenHueLow": 0...100, "greenHueHigh": 0...100, "redCyan": -100...100, "blueYellow": -100...100],
        "effects": ["vignetteAmount": -100...100, "vignetteMidpoint": 0...100, "vignetteRoundness": -100...100,
                    "vignetteFeather": 0...100, "vignetteHighlights": 0...100,
                    "grainAmount": 0...100, "grainSize": 0...100, "grainRoughness": 0...100],
    ]

    static let transformRanges: [String: ClosedRange<Double>] = [
        "vertical": -100...100, "horizontal": -100...100, "rotate": -45...45, "aspect": -50...50,
        "scale": 50...150, "offsetX": -30...30, "offsetY": -30...30,
    ]

    /// `hdr`: a merged HDR / panorama, whose Exposure runs ±10 EV (Lightroom's range for them).
    static func validate(_ e: EditSettings, hdr: Bool = false) throws {
        let check = checkRange
        for (k, v) in try JSON(encoding: e.light).object ?? [:] {
            guard let n = v.number else { continue }      // whiteBalance, profile and treatment have their own checks
            try check("light.\(k)", n, k == "exposure" ? (hdr ? HDRSource.exposureRange : -5...5) : -100...100)
        }
        for (k, v) in try JSON(encoding: e.transform).object ?? [:] {
            if let r = transformRanges[k], let n = v.number { try check("transform.\(k)", n, r) }
        }
        let c = e.crop
        try check("crop.x", c.x, 0...1); try check("crop.y", c.y, 0...1)
        try check("crop.w", c.w, 0.001...1); try check("crop.h", c.h, 0.001...1)
        guard c.x + c.w <= 1.0001, c.y + c.h <= 1.0001 else { throw AgentError.badArgument("The crop runs past the photo's edge (x + w and y + h must be ≤ 1).") }
        for (i, l) in e.layers.enumerated() { try check("layers.\(i).opacity", l.opacity, 0...1) }
    }

    static func describe(_ error: Error) -> String {
        guard let d = error as? DecodingError else { return error.localizedDescription }
        func at(_ c: DecodingError.Context) -> String {
            let p = c.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "" : " at \(p)"
        }
        switch d {
        case .typeMismatch(let t, let c): return "expected \(t)\(at(c))."
        case .valueNotFound(_, let c): return "missing value\(at(c))."
        case .keyNotFound(let k, let c): return "missing “\(k.stringValue)”\(at(c))."
        case .dataCorrupted(let c): return "\(c.debugDescription)\(at(c))."
        @unknown default: return error.localizedDescription
        }
    }

    static func reset(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        try ref.save(EditSettings())
        return ToolOutput(result(ref, ["reset": true]))
    }

    // MARK: Layers

    static func kinds(_ a: Arguments) throws -> ToolOutput {
        let list = try Adjustment.Kind.allCases.filter { $0 != .retouch }.map { k -> JSON in
            var o: [String: JSON] = ["kind": .string(k.rawValue), "label": .string(k.label), "params": try payload(of: k.defaultAdjustment).payload]
            // settings that are only written when they're used
            switch k {
            case .brightnessContrast: o["also"] = ["useLegacy": "true: Photoshop's old way, brightness and contrast -100…100"]
            case .hueSaturation:
                let own = ColorRange.allCases.map { "[" + $0.stops.map { String(Int($0)) }.joined(separator: ",") + "]" }.joined(separator: ",")
                o["also"] = ["rangeStops": .string("six sets of four hues in degrees, one per range: where it starts to fade in, is in full, stops being in full, has faded out; [\(own)] unless moved")]
            default: break
            }
            return .object(o)
        }
        return ToolOutput(["kinds": .array(list), "blendModes": .array(BlendMode.allCases.map { .string($0.rawValue) }),
                           "masks": .string(MaskSpec.help)])
    }

    /// An adjustment's own values, without the enum wrapper: what `params` patches.
    static func payload(of adj: Adjustment) throws -> (name: String, payload: JSON, unlabeled: Bool) {
        guard let outer = try JSON(encoding: adj).object, let (name, inner) = outer.first else { throw AgentError.badArgument("Unreadable layer.") }
        if let o = inner.object, o.count == 1, let v = o["_0"] { return (name, v, true) }
        return (name, inner, false)
    }

    static func adjustment(_ base: Adjustment, params: JSON?) throws -> Adjustment {
        guard var p = try objectArgument(params, "params") else { return base }
        let (name, payload, unlabeled) = try payload(of: base)
        if base.kind == .develop, payload["light"] != nil, p["light"] == nil { p = ["light": p] }   // develop params are light values
        try payload.checkKeys(of: p, at: "params")
        let merged = payload.merging(p)
        do {
            return try JSON.object([name: unlabeled ? ["_0": merged] : merged]).decode(Adjustment.self)
        } catch {
            throw AgentError.badArgument("“params” couldn't be used for \(base.kind.rawValue): \(describe(error)) Defaults: \(payload.serialized())")
        }
    }

    static func layerIndex(_ e: EditSettings, _ ref: String) throws -> Int {
        if let i = Int(ref) {
            guard e.layers.indices.contains(i) else { throw AgentError.notFound("No layer \(i): the photo has \(e.layers.count) (0 is the bottom).") }
            return i
        }
        if let i = e.layers.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(ref) == .orderedSame }) { return i }
        let named = e.layers.indices.filter { e.layers[$0].name == ref }
        if named.count == 1 { return named[0] }
        throw AgentError.notFound(named.isEmpty ? "No layer “\(ref)” (use its index, id or name)." : "Several layers are called “\(ref)”; use the index or id.")
    }

    static func blend(_ a: Arguments) throws -> BlendMode? {
        guard let s = try a.optString("blend") else { return nil }
        guard let b = BlendMode.parse(s) else {
            throw AgentError.badArgument("Unknown blend “\(s)”. Use \(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return b
    }

    static func layersResult(_ ref: PhotoRef, _ e: EditSettings, _ i: Int?) throws -> JSON {
        var o: [String: JSON] = ["layers": try JSON(encoding: e.layers.enumerated().map { LayerSummary($1, index: $0) })]
        if let i {
            o["layer"] = try JSON(encoding: LayerSummary(e.layers[i], index: i))
            o["adjustment"] = try payload(of: e.layers[i].adjustment).payload
        }
        return result(ref, o)
    }

    static func addLayer(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        let kindName = try a.string("kind")
        if let k = Adjustment.Kind(rawValue: kindName), Adjustment.Kind.documentOnly.contains(k) {
            throw AgentError.badArgument("\(k.label) layers go in Compose documents (doc color-lookup), not on a photo.")
        }
        guard let kind = Adjustment.Kind(rawValue: kindName), kind != .retouch else {
            throw AgentError.badArgument("Unknown layer kind “\(kindName)”. Use one of \(Adjustment.Kind.allCases.filter { $0 != .retouch && !Adjustment.Kind.documentOnly.contains($0) }.map(\.rawValue).joined(separator: ", ")).")
        }
        let count = e.layers.filter { $0.adjustment.kind == kind }.count
        var layer = Layer(try adjustment(kind.defaultAdjustment, params: a.raw["params"]),
                          name: try a.optString("name") ?? (count == 0 ? kind.label : "\(kind.label) \(count + 1)"))
        if let v = a.raw["mask"], !v.isNull { layer.mask = try MaskSpec.from(v, invert: try a.bool("invert_mask")) }
        else if try a.bool("invert_mask") { var m = Mask(); m.invert = true; layer.mask = m }
        if let o = try a.optDouble("opacity") { layer.opacity = o }
        if let b = try blend(a) { layer.blend = b }
        let at = try a.optInt("index") ?? e.layers.count
        guard (0...e.layers.count).contains(at) else { throw AgentError.badArgument("“index” is 0 (the bottom) to \(e.layers.count) (the top).") }
        e.layers.insert(layer, at: at)
        try validate(e)
        let engine = try SubjectTools.choice(a, "subject_engine")
        try ref.save(e)
        let subject = try await SubjectTools.prepare(ref, e, mask: layer.mask, engine: engine)
        return ToolOutput(adding(subject, to: try layersResult(ref, e, at)))
    }

    /// Extra fields on a result object.
    static func adding(_ fields: [String: JSON], to j: JSON) -> JSON {
        guard !fields.isEmpty, case .object(var o) = j else { return j }
        for (k, v) in fields { o[k] = v }
        return .object(o)
    }

    static func updateLayer(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        let i = try layerIndex(e, try a.string("layer"))
        var l = e.layers[i]
        l.adjustment = try adjustment(l.adjustment, params: a.raw["params"])
        if let n = try a.optString("name") { l.name = n }
        if let o = try a.optDouble("opacity") { l.opacity = o }
        if let b = try blend(a) { l.blend = b }
        if a.has("visible") { l.visible = try a.bool("visible") }
        if try a.bool("clear_mask") { l.mask = nil }
        if let v = a.raw["mask"], !v.isNull { l.mask = try MaskSpec.from(v, invert: try a.bool("invert_mask")) }
        else if try a.bool("invert_mask") { var m = l.mask ?? Mask(); m.invert.toggle(); l.mask = m }
        e.layers[i] = l
        try validate(e)
        let engine = try SubjectTools.choice(a, "subject_engine")
        try ref.save(e)
        // only a new mask (or a named engine) works out the subject
        let subject = a.raw["mask"].map { !$0.isNull } == true || engine != nil
            ? try await SubjectTools.prepare(ref, e, mask: l.mask, engine: engine) : [:]
        return ToolOutput(adding(subject, to: try layersResult(ref, e, i)))
    }

    static func removeLayer(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        let i = try layerIndex(e, try a.string("layer"))
        let gone = e.layers.remove(at: i)
        try ref.save(e)
        var r = try layersResult(ref, e, nil)
        if case .object(var o) = r { o["removed"] = .string(gone.name); r = .object(o) }
        return ToolOutput(r)
    }

    // MARK: Develop tools

    /// A point given in the edited (cropped) view → the photo before crop, both 0…1 top-left.
    static func uncrop(_ x: Double, _ y: Double, _ c: CropRect) -> CGPoint {
        c.isFull ? CGPoint(x: x, y: y) : CGPoint(x: c.x + x * c.w, y: c.y + y * c.h)
    }

    /// White balance like the Basic panel's menu and eyedropper. A RAW gets absolute Kelvin and
    /// tint (relative sliders back to 0); other photos get the relative temperature and tint.
    static func autoWhiteBalance(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        var e = try ref.settings()
        let isRAW = src.asShotWhiteBalance != nil
        let modeName: String
        if let v = a.raw["point"], !v.isNull {
            let n = try a.numbers(v, "point")
            guard n.count == 2, n.allSatisfy({ (0...1).contains($0) }) else { throw AgentError.badArgument("“point” is x,y as fractions (0…1) of the edited view.") }
            var l = AutoWhiteBalance.neutral(src, e, at: uncrop(n[0], n[1], e.crop))
            l.whiteBalance.mode = isRAW ? .custom : nil
            e.light.takeWhiteBalance(from: l)
            modeName = "point"
        } else {
            let name = try a.optString("mode") ?? "auto"
            let menu = WhiteBalanceMode.menu(isRAW: isRAW)
            guard let mode = WhiteBalanceMode(rawValue: name), mode != .custom, menu.contains(mode) else {
                let offered = menu.filter { $0 != .custom }.map(\.rawValue).joined(separator: ", ")
                throw AgentError.badArgument("“mode” on this photo is one of \(offered)\(isRAW ? "" : " (light sources need a RAW)"), or give a point. Set your own with set_settings: \(isRAW ? "kelvin and kelvinTint" : "temperature and tint here, kelvin on a RAW").")
            }
            switch mode {
            case .asShot: e.light.resetWhiteBalance()
            case .auto: e.light.takeWhiteBalance(from: AutoWhiteBalance.auto(src, light: e.light))
            default:
                guard let p = mode.preset else { throw AgentError.badArgument("“\(name)” has no preset values.") }
                e.light.setRAWWhiteBalance(kelvin: p.kelvin, tint: p.tint, mode: mode)
            }
            modeName = mode.rawValue
        }
        try validate(e)
        try ref.save(e)
        var o: [String: JSON] = ["mode": .string(modeName), "temperature": .number(e.light.temperature), "tint": .number(e.light.tint)]
        if let wb = src.whiteBalance(e.light) {
            o["kelvin"] = .number((wb.kelvin).rounded()); o["kelvinTint"] = .number((wb.tint * 10).rounded() / 10)
        }
        return ToolOutput(result(ref, o))
    }

    static func straighten(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        var e = try ref.settings()
        let s = e.workingSize(src.size)
        let units = try a.optString("units") ?? "fraction"
        guard units == "fraction" || units == "pixels" else { throw AgentError.badArgument("“units” is fraction or pixels.") }
        let given = try a.numberLists("guides", each: 4).map { n -> Guide in
            let (kx, ky) = units == "pixels" ? (1.0, 1.0) : (Double(s.width), Double(s.height))
            let g = Guide(x1: n[0] * kx, y1: n[1] * ky, x2: n[2] * kx, y2: n[3] * ky)
            guard hypot(g.x2 - g.x1, g.y2 - g.y1) >= 4 else { throw AgentError.badArgument("A guide needs two distinct points.") }
            return g
        }
        if try a.bool("replace_guides") { e.guides = given } else { e.guides += given }
        guard !e.guides.isEmpty else {
            throw AgentError.badArgument("Give guides along edges that should be straight (x1,y1,x2,y2 as fractions of the “guides” preview).")
        }
        e.transform = Upright.solve(e.transform, guides: e.guides, width: s.width, height: s.height)
        try validate(e)
        try ref.save(e)
        return ToolOutput(result(ref, ["transform": try JSON(encoding: e.transform), "guides": try JSON(encoding: e.guides),
                                       "workingWidth": .number(s.width), "workingHeight": .number(s.height)]))
    }

    static func rotate(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let dir = try a.string("direction").lowercased()
        guard ["cw", "ccw", "right", "left"].contains(dir) else { throw AgentError.badArgument("“direction” is cw (right) or ccw (left).") }
        let src = try ref.source()
        var e = try ref.settings().rotated(clockwise: dir == "cw" || dir == "right", sourceSize: src.size)
        if !e.guides.isEmpty {
            let s = e.workingSize(src.size)
            e.transform = Upright.solve(e.transform, guides: e.guides, width: s.width, height: s.height)
        }
        try ref.save(e)
        return ToolOutput(result(ref, ["quarterTurns": .number(Double(e.quarterTurns))]))
    }

    // MARK: Remove

    static func engines(_ a: Arguments) throws -> ToolOutput {
        let list = engineCatalog().map { e -> JSON in
            ["id": .string(e.id), "name": .string(e.name), "acceptsPrompt": .bool(e.acceptsPrompt)]
        }
        return ToolOutput(["engines": .array(list)])
    }

    static func engine(_ id: String) throws -> InpaintEngine {
        if id == "content-aware" { return ContentAwareEngine() }
        let all = engineCatalog()
        guard let e = all.first(where: { $0.id == id }) else {
            throw AgentError.notFound("Engine “\(id)” isn't available. Ready now: \(all.map(\.id).joined(separator: ", ")). LaMa needs `photon-cli install-lama`; cloud engines are set up in Photon ▸ Settings.")
        }
        return e
    }

    /// One hard brush stroke that covers a rectangle (x, y, w, h fractions of the edited view).
    /// Its round ends are √2 × the short side, so they reach the corners.
    static func stroke(covering r: [Double], crop c: CropRect, width W: Double, height H: Double) throws -> BrushStroke {
        guard r[2] > 0, r[3] > 0, r[0] >= 0, r[1] >= 0, r[0] + r[2] <= 1.0001, r[1] + r[3] <= 1.0001 else {
            throw AgentError.badArgument("A rect is x,y,w,h as fractions (0…1) of the edited view, inside the photo.")
        }
        let o = uncrop(r[0], r[1], c), (cw, ch) = c.isFull ? (1.0, 1.0) : (c.w, c.h)
        let x = o.x * W, y = o.y * H, w = r[2] * cw * W, h = r[3] * ch * H
        let short = min(w, h)
        let a: CGPoint, b: CGPoint
        if w >= h { a = CGPoint(x: x + short / 2, y: y + h / 2); b = CGPoint(x: x + w - short / 2, y: y + h / 2) }
        else { a = CGPoint(x: x + w / 2, y: y + short / 2); b = CGPoint(x: x + w / 2, y: y + h - short / 2) }
        return BrushStroke(points: [CurvePoint(a.x / W, a.y / H), CurvePoint(b.x / W, b.y / H)], size: short * 2.squareRoot() / W, hardness: 1)
    }

    static func strokes(_ a: Arguments, crop c: CropRect, width W: Double, height H: Double) throws -> [BrushStroke] {
        var out = try a.numberLists("rects", each: 4).map { try stroke(covering: $0, crop: c, width: W, height: H) }
        guard let v = a.raw["strokes"], !v.isNull else { return out }
        guard let list = v.array else { throw AgentError.badArgument("“strokes” is a list of {points: [[x,y],…], size}.") }
        for item in list {
            var s = item
            if let text = item.string {
                do { s = try JSON.parse(text) } catch { throw AgentError.badArgument("A stroke must be JSON like {\"points\": [[0.4, 0.5], [0.45, 0.52]], \"size\": 0.02}.") }
            }
            guard let pts = s["points"]?.array, !pts.isEmpty, let size = s["size"]?.number, size > 0 else {
                throw AgentError.badArgument("Each stroke needs points ([[x,y],…]) and a size (fraction of the view's width).")
            }
            let points = try pts.map { p -> CurvePoint in
                let n = try a.numbers(p, "points")
                guard n.count == 2 else { throw AgentError.badArgument("A stroke point is [x, y].") }
                let q = uncrop(n[0], n[1], c)
                return CurvePoint(q.x, q.y)
            }
            out.append(BrushStroke(points: points, size: size * (c.isFull ? 1 : c.w), hardness: s["hardness"]?.number ?? 1))
        }
        return out
    }

    static func remove(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        var e = try ref.settings()
        let s = e.workingSize(src.size)
        let strokes = try strokes(a, crop: e.crop, width: Double(s.width), height: Double(s.height))
        guard !strokes.isEmpty else { throw AgentError.badArgument("Give “rects” (x,y,w,h) or “strokes” covering what to remove.") }
        let engine = try engine(try a.optString("engine") ?? "content-aware")
        let prompt = try a.optString("prompt").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        // the fill goes on the named Retouch layer, or a new "Remove" layer on top (as in the app)
        let target: Int
        if let name = try a.optString("layer") {
            target = try layerIndex(e, name)
            guard case .retouch = e.layers[target].adjustment else { throw AgentError.badArgument("Layer “\(name)” isn't a Retouch layer.") }
        } else {
            e.layers.append(Layer(.retouch(Retouch()), name: "Remove"))
            target = e.layers.count - 1
        }
        var below = e
        below.layers = Array(e.layers.prefix(target + 1))
        below.crop = CropRect()
        let composite = Pipeline.render(src, below, maxDimension: nil, crop: false)
        let patch = try await Remover.run(engine: engine, composite: composite, strokes: strokes, prompt: prompt, photo: ref.master)
        guard case .retouch(var r) = e.layers[target].adjustment else { throw AgentError.badArgument("Layer changed.") }
        r.fills.append(patch)
        e.layers[target].adjustment = .retouch(r)
        do { try ref.save(e) } catch { FillStore.discard(patch.file, for: ref.master); throw error }
        var out = try layersResult(ref, e, target)
        if case .object(var o) = out {
            o["engine"] = .string(engine.id)
            o["fill"] = try JSON(encoding: patch)
            if prompt != nil, !engine.acceptsPrompt { o["warning"] = .string("\(engine.name) ignores prompts; it only removes.") }
            out = .object(o)
        }
        return ToolOutput(out)
    }

    // MARK: Render and export

    public enum View: String, CaseIterable, Sendable { case edited, original, guides, hdr }

    /// The photo as Core Image renders it for a view, long edge at most `longEdge`.
    /// The guides view keeps Lens Corrections: they run before the Transform, so guides sit on
    /// the corrected photo.
    static func renderView(_ ref: PhotoRef, view: View, longEdge: Int) throws -> (image: CIImage, settings: EditSettings, source: SourceImage) {
        let src = try ref.source()
        let e = try ref.settings()
        var s: EditSettings
        switch view {
        case .edited, .hdr: s = e.resolved(src)
        case .original: s = EditSettings()
        case .guides: s = EditSettings(); s.light = e.light; s.lens = e.lens; s.quarterTurns = e.quarterTurns
        }
        let out = Pipeline.outputSize(src, s)
        let k = min(1, Double(longEdge) / max(out.width, out.height, 1))
        let edge: CGFloat? = k < 1 ? max(src.size.width, src.size.height) * k : nil
        if view == .hdr {       // Visualize HDR
            guard e.hdr.enabled else { throw AgentError.badArgument("\(src.url.lastPathComponent) isn't edited in HDR (turn it on with hdr).") }
            return (HDR.visualize(Pipeline.render(src, s, maxDimension: edge, hdr: .hdr)), e, src)
        }
        return (Pipeline.render(src, s, maxDimension: edge), e, src)
    }

    /// The photo as an image to look at, long edge at most `longEdge`.
    static func preview(_ ref: PhotoRef, view: View, longEdge: Int) throws -> CGImage {
        try previewWithHistogram(ref, view: view, longEdge: longEdge).image
    }

    static func previewWithHistogram(_ ref: PhotoRef, view: View, longEdge: Int, proof: SoftProofSettings? = nil)
        throws -> (image: CGImage, histogram: Histogram?, outOfGamut: Double?) {
        var (img, e, src) = try renderView(ref, view: view, longEdge: longEdge)
        let histogram = view == .guides || view == .hdr ? nil : Histogram.compute(img, context: histogramContext)
        let gamut = proof.map { outOfGamutPercent(img, $0) }
        if let proof { img = SoftProof.apply(img, proof) }
        let cg = try drawGuides(img, view == .guides ? e : nil, src)
        return (cg, histogram, gamut)
    }

    static func drawGuides(_ img: CIImage, _ withGuides: EditSettings?, _ src: SourceImage) throws -> CGImage {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cg = context.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: srgb) else {
            throw AgentError.badArgument("Couldn't render \(src.url.lastPathComponent).")
        }
        guard let e = withGuides, !e.guides.isEmpty else { return cg }
        // draw the guides, as the Upright Guides tool shows them
        let W = cg.width, H = cg.height
        guard let g = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        g.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        let ws = e.workingSize(src.size), kx = Double(W) / ws.width, ky = Double(H) / ws.height
        let lw = max(2, Double(max(W, H)) / 400)
        g.setStrokeColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1))
        g.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1))
        g.setLineWidth(lw)
        for gd in e.guides {
            let a = CGPoint(x: gd.x1 * kx, y: Double(H) - gd.y1 * ky), b = CGPoint(x: gd.x2 * kx, y: Double(H) - gd.y2 * ky)
            g.strokeLineSegments(between: [a, b])
            for p in [a, b] { g.fillEllipse(in: CGRect(x: p.x - lw * 2, y: p.y - lw * 2, width: lw * 4, height: lw * 4)) }
        }
        return g.makeImage() ?? cg
    }

    static func render(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let viewName = try a.optString("view") ?? "edited"
        guard let view = View(rawValue: viewName) else { throw AgentError.badArgument("“view” is edited, original, guides or hdr.") }
        let longEdge = try a.optInt("long_edge") ?? 1024
        guard (16...8192).contains(longEdge) else { throw AgentError.badArgument("“long_edge” is 16…8192 pixels.") }
        let format: ExportOptions.Format = try a.optString("format").map { f in
            guard let v = ExportOptions.Format(rawValue: f == "jpg" ? "jpeg" : f), v != .pdf else { throw AgentError.badArgument("“format” is jpeg, png, heic, avif or tiff.") }
            return v
        } ?? .jpeg
        let quality = try ExportArguments.quality(a, 85)
        var proof = try proofSettings(a)
        proof?.gamutWarning = try a.bool("gamut_warning")
        let (cg, histogram, gamut) = try previewWithHistogram(ref, view: view, longEdge: longEdge, proof: proof)
        let data = ImageWriter.encode(cg, format: format, quality: quality, metadata: [:])
        var o: [String: JSON] = ["view": .string(view.rawValue), "width": .number(Double(cg.width)), "height": .number(Double(cg.height)),
                                 "bytes": .number(Double(data.count))]
        if let histogram { o["histogram"] = histogramStats(histogram) }
        if let proof, let gamut { o["softProof"] = proofJSON(proof, gamut) }
        if let out = try a.optString("out") {
            let url = path(out)
            try ExportArguments.checkPreview(url, madeFrom: [ref.master, ref.item.companion].compactMap { $0 })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            o["path"] = .string(url.path)
        }
        return ToolOutput(result(ref, o), image: data, mimeType: format.mimeType)
    }

    static func export(_ a: Arguments) async throws -> ToolOutput {
        var paths = try a.strings("paths")
        if let f = try a.optString("folder") { paths.append(f) }
        guard !paths.isEmpty else { throw AgentError.badArgument("Name photos or a folder to export.") }
        var items: [PhotoItem] = []
        var firstFolder: URL?
        for p in paths {
            let u = path(p)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { throw AgentError.notFound("No file at \(u.path).") }
            if isDir.boolValue { items += try PhotoScanner.scan(u, virtualCopies: true); firstFolder = firstFolder ?? u }
            else { items.append(try PhotoRef.resolve(p).item); firstFolder = firstFolder ?? u.deletingLastPathComponent() }
        }
        var seen = Set<URL>()
        items = items.filter { seen.insert($0.id).inserted }
        guard !items.isEmpty, let folder = firstFolder else { throw AgentError.notFound("No photos found in \(paths.joined(separator: ", ")).") }

        // the presets, or the arguments by themselves
        let presets = try ExportPresetTools.named(try a.strings("preset"))
        let out = try a.optString("out").map(path)
        let existing = a.has("existing") ? try ExportArguments.existing(a) : nil
        let runs = try (presets.isEmpty ? [ExportPreset(name: "", options: ExportOptions(), destination: ExportDestination())] : presets).map { p -> ExportRun.Item in
            var o = p.options
            if let f = try a.optString("format") {
                guard let v = ExportOptions.Format(rawValue: f == "jpg" ? "jpeg" : f), v != .pdf else { throw AgentError.badArgument("“format” is jpeg, heic, avif, png or tiff.") }
                o.format = v
            }
            if a.has("max_kb") || o.format.isLossy == false { o.maxKB = nil }
            try ExportArguments.apply(a, longEdge: "long_edge", to: &o)
            try ExportArguments.applyPhotos(a, to: &o)
            if let w = try ExportArguments.watermark(a) { o.watermark = w }
            if let v = try a.optString("suffix") {
                guard !v.contains("/"), !v.contains(":") else { throw AgentError.badArgument("“suffix” is added to file names, so it can't have / or : in it. Use out for the folder.") }
                o.suffix = v
            }
            if a.has("strip_location") { o.stripLocation = try a.bool("strip_location") }
            if let existing { o.existing = ExportOptions.ExistingFiles(rawValue: existing.rawValue)! }
            // out: the folder; with presets, the one theirs go in
            let dest: URL
            if presets.isEmpty { dest = out ?? ExportNaming.defaultFolder(for: folder) } else {
                var d = p.destination
                if out != nil { d.base = .later }
                guard let u = d.url(photos: folder, chosen: out) else { throw AgentError.badArgument("“\(p.name)” has no folder of its own. Give one with out.") }
                dest = u
            }
            return ExportRun.Item(name: p.name, options: o, folder: dest)
        }

        // a photo whose edits can't be read isn't exported as if it had none
        var unread: [ExportResult] = []
        let jobs = items.compactMap { it -> ExportJob? in
            do { return ExportJob(item: it, settings: try Sidecar.loadOrXMP(for: it.id) ?? EditSettings()) } catch {
                unread.append(ExportResult(name: it.id.lastPathComponent, error: error.localizedDescription))
                return nil
            }
        }
        let progress = exportProgress ?? { _, _ in }
        // a watermark or folder that can't be used is an error, not a list of failures
        for r in runs { _ = try Exporter(options: r.options) }
        let outcomes = await ExportRun.run(jobs, runs, progress: progress)
        func json(_ o: ExportRun.Outcome) -> [String: JSON] {
            let results = o.results + unread
            return ["folder": .string(o.item.folder.path), "count": .number(Double(results.count)), "failed": .number(Double(results.filter { $0.error != nil }.count)),
                    "results": .array(results.map { r in
                        var j: [String: JSON] = ["name": .string(r.name)]
                        if let err = r.error { j["error"] = .string(err) } else {
                            j["path"] = .string(o.item.folder.appendingPathComponent(r.name).path)
                            j["width"] = .number(Double(Int(r.size.width))); j["height"] = .number(Double(Int(r.size.height)))
                            j["quality"] = .number(Double(r.quality)); j["bytes"] = .number(Double(r.bytes)); j["shrunk"] = .bool(r.shrunk)
                        }
                        return .object(j)
                    })]
        }
        if presets.isEmpty { return ToolOutput(.object(json(outcomes[0]))) }
        let each = outcomes.map { o -> JSON in .object(json(o).merging(["preset": .string(o.item.name)]) { $1 }) }
        return ToolOutput(["count": .number(each.reduce(0) { $0 + ($1["count"]?.number ?? 0) }), "failed": .number(each.reduce(0) { $0 + ($1["failed"]?.number ?? 0) }), "presets": .array(each)])
    }
}
