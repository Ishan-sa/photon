import CoreImage
import Foundation
import PhotonCore

/// Auto tone, presets and the histogram, for agents.
extension Operations {
    // MARK: Auto tone

    static let toneKeys = ["exposure", "contrast", "highlights", "shadows", "whites", "blacks"]

    static func autoTone(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let src = try ref.source()
        var e = try ref.settings()
        let only = try a.strings("only").flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
        if let k = only.first(where: { !toneKeys.contains($0) }) { throw AgentError.badArgument("“only” takes \(toneKeys.joined(separator: ", ")), not “\(k)”.") }
        let auto = AutoTone.estimate(src, e)
        if only.isEmpty { e.light = auto } else {
            for k in only {
                switch k {
                case "exposure": e.light.exposure = auto.exposure
                case "contrast": e.light.contrast = auto.contrast
                case "highlights": e.light.highlights = auto.highlights
                case "shadows": e.light.shadows = auto.shadows
                case "whites": e.light.whites = auto.whites
                default: e.light.blacks = auto.blacks
                }
            }
        }
        try validate(e)
        try ref.save(e)
        let light = try JSON(encoding: e.light)
        return ToolOutput(result(ref, Dictionary(uniqueKeysWithValues: toneKeys.map { ($0, light[$0] ?? .null) })))
    }

    // MARK: Histogram

    /// Like the app's histogram: a linear working space at half float.
    nonisolated(unsafe) static let histogramContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
    ])

    /// A compact reading of a histogram: clipping, luminance percentiles and means in display
    /// values (0–255), and the luminance spread over 16 even buckets (percent of pixels each).
    static func histogramStats(_ h: Histogram) -> JSON {
        let width = 256.0 / Double(Histogram.bins)
        func centre(_ bin: Int) -> Double { (Double(bin) + 0.5) * width }
        func mean(_ c: [Float]) -> Double {
            let total = c.reduce(0, +)
            guard total > 0 else { return 0 }
            return (c.enumerated().reduce(0.0) { $0 + centre($1.offset) * Double($1.element) } / Double(total)).rounded()
        }
        let lum = h.luminance
        let total = Double(lum.reduce(0, +))
        var percentiles: [String: JSON] = [:]
        if total > 0 {
            for p in [1, 5, 25, 50, 75, 95, 99] {
                var acc = 0.0, bin = lum.count - 1
                for (i, c) in lum.enumerated() {
                    acc += Double(c)
                    if acc >= total * Double(p) / 100 { bin = i; break }
                }
                percentiles["p\(p)"] = .number(centre(bin).rounded())
            }
        }
        let per = max(1, lum.count / 16)
        let buckets: [JSON] = stride(from: 0, to: lum.count, by: per).map { i in
            let share = total > 0 ? Double(lum[i..<min(i + per, lum.count)].reduce(0, +)) / total * 100 : 0
            return .number((share * 10).rounded() / 10)
        }
        func pct(_ f: Float) -> JSON { .number((Double(f) * 10000).rounded() / 100) }
        return [
            "highlightClippingPercent": pct(h.highlightClipping),
            "shadowClippingPercent": pct(h.shadowClipping),
            "crushedShadowsPercent": pct(h.crushedShadows),
            "luminancePercentiles": .object(percentiles),
            "meanLuminance": .number(mean(lum)),
            "meanRGB": [.number(mean(h.red)), .number(mean(h.green)), .number(mean(h.blue))],
            "luminanceBuckets": .array(buckets),
        ]
    }

    static func histogram(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let name = try a.optString("view") ?? "edited"
        guard let view = View(rawValue: name), view == .edited || view == .original else { throw AgentError.badArgument("“view” is edited or original.") }
        let (img, e, src) = try renderView(ref, view: view, longEdge: Int(Histogram.maxEdge))
        var o = histogramStats(Histogram.compute(img, context: histogramContext)).object ?? [:]
        o["view"] = .string(view.rawValue)
        if view == .edited, e.hdr.enabled { o["hdr"] = HDRTools.stats(src, e) }
        if let proof = try proofSettings(a) { o["softProof"] = proofJSON(proof, outOfGamutPercent(img, proof)) }
        return ToolOutput(result(ref, o))
    }

    // MARK: Soft proof

    /// `proof`: srgb, p3, adobe, or the path of an ICC profile; `intent`: relative (default) or perceptual.
    static func proofSettings(_ a: Arguments) throws -> SoftProofSettings? {
        guard let name = try a.optString("proof") else { return nil }
        var s = SoftProofSettings()
        switch name.lowercased() {
        case "srgb": s.profile = .sRGB
        case "p3", "displayp3", "display-p3": s.profile = .displayP3
        case "adobe", "adobergb": s.profile = .adobeRGB
        default:
            let p = path(name).path
            guard FileManager.default.fileExists(atPath: p), SoftProof.canLoad(p) else {
                throw AgentError.badArgument("“proof” is srgb, p3, adobe or the path of an ICC output profile Photon can read.")
            }
            s.profile = .icc(path: p)
        }
        if let i = try a.optString("intent") {
            guard let v = ProofIntent(rawValue: i) else { throw AgentError.badArgument("“intent” is relative or perceptual.") }
            s.intent = v
        }
        return s
    }

    static func proofJSON(_ s: SoftProofSettings, _ outOfGamut: Double) -> JSON {
        ["profile": .string(s.profile.label), "intent": .string(s.intent.rawValue), "outOfGamutPercent": .number(outOfGamut)]
    }

    /// Percent of pixels outside the proof's gamut: those the gamut warning paints.
    static func outOfGamutPercent(_ img: CIImage, _ settings: SoftProofSettings) -> Double {
        var plain = settings, warned = settings
        plain.gamutWarning = false; warned.gamutWarning = true
        let ext = img.extent
        let k = min(1, Histogram.maxEdge / max(ext.width, ext.height))
        let w = max(1, Int(ext.width * k)), h = max(1, Int(ext.height * k))
        func pixels(_ s: SoftProofSettings) -> [UInt8] {
            let small = SoftProof.apply(img, s)
                .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            histogramContext.render(small, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                                    format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return buf
        }
        let a = pixels(plain), b = pixels(warned)
        var out = 0
        for i in stride(from: 0, to: a.count, by: 4)
            where abs(Int(a[i]) - Int(b[i])) > 3 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 3 || abs(Int(a[i + 2]) - Int(b[i + 2])) > 3 { out += 1 }
        return (Double(out) / Double(w * h) * 10000).rounded() / 100
    }

    // MARK: Presets

    /// The user's presets, where the app keeps them (PHOTON_PRESETS_DIR overrides it, as in the app).
    /// Another store for one task only (tests, which run side by side).
    @TaskLocal static var presetStoreHere: PresetStore?
    public static var presetStore: PresetStore {
        get { presetStoreHere ?? sharedPresetStore }
        set { sharedPresetStore = newValue }
    }
    nonisolated(unsafe) private static var sharedPresetStore = PresetStore(
        folder: ProcessInfo.processInfo.environment["PHOTON_PRESETS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? PresetStore.defaultFolder)

    static func presetJSON(_ p: Preset, appliedTo e: EditSettings? = nil) throws -> JSON {
        guard case .object(var o) = try JSON(encoding: p) else { return .null }
        o["builtIn"] = .bool(p.isBuiltIn)
        o["version"] = nil
        if let e { o["applied"] = .bool(p.isApplied(to: e)) }
        return .object(o)
    }

    /// A preset by id or name (ignoring case): the user's first, then Photon's built-ins.
    static func findPreset(_ key: String) throws -> Preset {
        let user = presetStore.list()
        let all = user + Preset.builtIns
        if let id = UUID(uuidString: key), let p = all.first(where: { $0.id == id }) { return p }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        func same(_ p: Preset) -> Bool { p.name.compare(k, options: .caseInsensitive) == .orderedSame }
        let mine = user.filter(same)
        if mine.count > 1 { throw AgentError.badArgument("Several presets are called “\(k)”; use its id from list_presets.") }
        if let p = mine.first ?? Preset.builtIns.first(where: same) { return p }
        throw AgentError.notFound("No preset “\(k)”. There are: \(all.map(\.name).joined(separator: ", ")).")
    }

    static func listPresets(_ a: Arguments) throws -> ToolOutput {
        let e = try a.optString("photo").map { try PhotoRef.resolve($0).settings() }
        let user = try presetStore.list().map { try presetJSON($0, appliedTo: e) }
        let builtIn = try Preset.builtIns.map { try presetJSON($0, appliedTo: e) }
        let f = presetStore.folders()
        return ToolOutput(["presets": .array(user + builtIn), "folder": .string(presetStore.folder.path),
                           "presetGroups": .array(([PresetFolders.builtIn] + f.names).map { n in
                               .object(["name": .string(n), "hidden": .bool(f.hidden.contains(n)), "builtIn": .bool(n == PresetFolders.builtIn)]) }),
                           "groups": .array(PresetGroup.allCases.map { .string($0.rawValue) })])
    }

    static func applyPreset(_ a: Arguments) async throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let p = try findPreset(try a.string("preset"))
        let before = try ref.settings()
        let e = p.apply(to: before).fitting(ref.master)
        try validate(e, hdr: abs(e.light.exposure) > 5)         // (past ±5 only a merged HDR's is left)
        let engine = try SubjectTools.choice(a, "subject_engine")
        try ref.save(e)
        var o: [String: JSON] = ["preset": .string(p.name), "groups": .array(PresetGroup.allCases.filter(p.groups.contains).map { .string($0.rawValue) }),
                                 "settings": try JSON(encoding: e)]
        // a preset with layers masked to the subject: Select Subject's engine, as add_layer
        if ref.item.isVideo, let n = p.apply(to: before).videoNote { o["videoNote"] = .string(n) }
        for (k, v) in try await SubjectTools.prepareLayers(ref, before: before, after: e, engine: engine) { o[k] = v }
        return ToolOutput(result(ref, o))
    }

    static func presetGroups(_ a: Arguments) throws -> Set<PresetGroup> {
        let names = try a.strings("groups").flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return PresetGroup.defaultSelection }
        return Set(try names.map { n in
            guard let g = PresetGroup(rawValue: n) else {
                throw AgentError.badArgument("Unknown preset group “\(n)”. Use \(PresetGroup.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            return g
        })
    }

    static func savePreset(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let name = try a.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentError.badArgument("A preset needs a name.") }
        func same(_ p: Preset) -> Bool { p.name.compare(name, options: .caseInsensitive) == .orderedSame }
        if Preset.builtIns.contains(where: same) { throw AgentError.badArgument("“\(name)” is one of Photon's built-in presets; choose another name.") }
        let groups = try presetGroups(a)
        let existing = presetStore.list().filter(same)
        if existing.count > 1 { throw AgentError.badArgument("Several presets are called “\(name)”; delete one first.") }
        if !existing.isEmpty, !(try a.bool("replace")) {
            throw AgentError.badArgument("A preset called “\(existing[0].name)” exists; pass replace to overwrite it.")
        }
        let folder = try a.optString("folder").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let p = Preset(name: name, from: try ref.settings(), groups: groups, id: existing.first?.id ?? UUID(),
                       folder: folder == PresetFolders.userPresets ? nil : (folder ?? existing.first?.folder))
        let url = try presetStore.save(p)
        if let folder { try presetStore.newFolder(folder) }
        return ToolOutput(["preset": try presetJSON(p), "file": .string(url.path), "replaced": .bool(!existing.isEmpty)])
    }

    static func deletePreset(_ a: Arguments) throws -> ToolOutput {
        let p = try findPreset(try a.string("preset"))
        guard !p.isBuiltIn else { throw AgentError.badArgument("“\(p.name)” is built into Photon and can't be deleted.") }
        try presetStore.delete(p.id)
        return ToolOutput(["deleted": .string(p.name)])
    }
}
