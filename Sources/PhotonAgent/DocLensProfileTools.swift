import Foundation
import PhotonCore

/// `photon-cli doc lens-profiles <doc> <layer> [search]` and the `photon_doc_lens_profiles` MCP
/// tool: the lens profiles for a layer's photo (Lens Correction's Auto Correction tab), and the
/// profile options of `doc filter … lens-correction` (profile=auto|"name"|file.lcp, geometric=,
/// ca=, vignette-profile=, auto-scale=).
enum DocLensProfileTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_lens_profiles", command: "doc lens-profiles",
             summary: """
             Lens profiles for a layer (Filter ▸ Lens Correction's Auto Correction tab): Adobe's Lens Correction Profiles (.lcp) installed with Camera Raw / Photoshop (and the user's own), matched to the layer's photo by its camera make and model, lens, focal length and aperture. Returns the photo's metadata, the profiles that match (best first, with the reason; "auto" is the one profile=auto picks) and, with search, installed profiles whose make, camera, lens or profile name contains the text. Use a profile with doc filter <doc> <layer> add lens-correction profile=auto (or profile="<profile name>" or profile=/path/to/file.lcp) geometric=on ca=on vignette-profile=on auto-scale=on. With no profiles installed the lists are empty.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "search": prop("string", "Also list installed profiles whose make, camera, lens or profile name contains this text."),
                "dir": prop("string", "Search the .lcp files in this folder instead of the installed ones."),
                "limit": prop("integer", "At most this many profiles per list (default 25)."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "search"], aliases: [:], run: run),
    ]

    static func library(_ dir: String?) -> LensProfileLibrary {
        guard let dir else { return .shared }
        return .at(dir.split(separator: ":").map { URL(fileURLWithPath: (String($0) as NSString).expandingTildeInPath, isDirectory: true) })
    }

    static func json(_ p: LensProfileSummary) -> JSON {
        var o: [String: JSON] = ["name": .string(p.profileName), "lens": .string(p.displayName), "camera": .string(p.cameraName),
                                 "make": .string(p.makeName), "raw": .bool(p.rawProfile), "file": .string(p.path)]
        if let a = p.focalMin, let b = p.focalMax { o["focal"] = .string(a == b ? "\(fmt(a)) mm" : "\(fmt(a))–\(fmt(b)) mm") }
        return .object(o)
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    static func shotJSON(_ s: LensShotInfo?) -> JSON {
        guard let s else { return .null }
        var o: [String: JSON] = ["raw": .bool(s.isRaw), "summary": .string(s.summary)]
        if let v = s.make { o["make"] = .string(v) }
        if let v = s.model { o["model"] = .string(v) }
        if let v = s.lens { o["lens"] = .string(v) }
        if let v = s.focalLength { o["focalLength"] = .number(v) }
        if let v = s.fNumber { o["fNumber"] = .number(v) }
        if let v = s.focusDistance { o["focusDistance"] = .number(v) }
        return .object(o)
    }

    /// The profile on a Lens Correction filter, for `doc filter` lists.
    static func correctionJSON(_ p: LensProfileCorrection, context: LensProfileContext?) -> JSON {
        var o: [String: JSON] = [
            "name": .string(p.profileName), "lens": .string(p.displayName), "camera": .string(p.cameraPrettyName.isEmpty ? p.model : p.cameraPrettyName),
            "make": .string(p.make), "raw": .bool(p.rawProfile), "automatic": .bool(p.automatic), "summary": .string(p.summary),
            "geometric": .bool(p.geometric), "ca": .bool(p.chromatic), "vignette": .bool(p.vignette), "autoScale": .bool(p.autoScale),
            "corrects": .array(p.activeParts.map { .string($0) }),
        ]
        if let f = p.file { o["file"] = .string(f) }
        if let f = p.focalLength { o["focalLength"] = .number(f) }
        if let n = p.fNumber { o["fNumber"] = .number(n) }
        var notes: [String] = []
        if let c = context {
            if let n = p.cropNote(layerSize: c.layerSize) { notes.append(n) }
            if c.rawDecoderCorrects { notes.append("This raw photo's own lens correction is on in Camera Raw (Lens ▸ Profile); turn it off so the lens isn't corrected twice.") }
            if let s = c.shot, s.isRaw != p.rawProfile {
                notes.append(p.rawProfile ? "The profile was made from raw files; this photo is a rendered image." : "The profile was made from rendered images; this photo is a raw file.")
            }
        }
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return .object(o)
    }

    /// `doc filter` add/set: the Custom keys through SmartFilterParams, the profile options here.
    static func apply(_ pairs: [(String, String)], to f: SmartFilter, layer l: DocLayer, doc d: DocOperations.Doc) throws -> SmartFilter {
        let (opts, rest) = LensProfileOptions.split(pairs)
        do {
            var g = try SmartFilterParams.apply(rest, to: f)
            if !opts.isEmpty { g = try LensProfileOptions.apply(opts, to: g, context: LensProfileContext.layer(l, in: d.doc, package: d.package)) }
            return g
        } catch let e as SmartFilterParams.BadValue { throw AgentError.badArgument(e.description) }
    }

    /// key=value words with `profile=<name with spaces>` kept whole.
    static func words(_ w: [String]) throws -> [(String, String)] {
        let (profile, rest) = LensProfileOptions.extract(w)
        do { return try SmartFilterParams.pairs(rest) + (profile.map { [("profile", $0)] } ?? []) }
        catch { throw AgentError.badArgument("\(error)") }
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let ctx = LensProfileContext.layer(l, in: d.doc, package: d.package)
        let lib = library(try a.optString("dir"))
        let limit = try a.optInt("limit") ?? 25
        guard (1...1000).contains(limit) else { throw AgentError.badArgument("“limit” is 1…1000.") }
        let installed = lib.index()
        let matches = lib.matches(for: ctx.shot, in: installed)
        var o: [String: JSON] = [
            "photo": shotJSON(ctx.shot),
            "installed": .number(Double(installed.count)),
            "matched": .array(matches.prefix(limit).map { m in
                var j = json(m.profile)
                if case .object(var x) = j { x["score"] = .number(Double(m.score)); x["reason"] = .string(m.reason); j = .object(x) }
                return j
            }),
            "auto": matches.first.map { json($0.profile) } ?? .null,
        ]
        if let s = try a.optString("search"), !s.trimmingCharacters(in: .whitespaces).isEmpty {
            let hits = lib.search(text: s, in: installed)
            o["search"] = .array(hits.prefix(limit).map(json))
            o["searchCount"] = .number(Double(hits.count))
        }
        if installed.isEmpty {
            o["note"] = .string("No lens profiles found (Adobe's Camera Raw profiles aren't installed). Load one with doc filter … lens-correction profile=/path/to/file.lcp.")
        } else if ctx.shot == nil {
            o["note"] = .string("The layer's photo has no camera or lens information: pick a profile by name (search).")
        } else if matches.isEmpty {
            o["note"] = .string("No installed profile matches \(ctx.shot!.summary).")
        } else {
            o["note"] = .string("profile=auto picks \(matches[0].profile.displayName) (\(matches[0].profile.profileName)), matched by \(matches[0].reason).")
        }
        return try DocOperations.result(d, o, layer: l.id)
    }
}
