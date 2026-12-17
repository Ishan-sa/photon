import Foundation

/// Lens Correction's Auto Correction settings as key=value (CLI, MCP, harness):
///
///   profile=auto | none | "<profile name>" | /path/to/file.lcp
///   geometric=on|off  ca=on|off  vignette-profile=on|off  auto-scale=on|off
///   profile-dir=<folder>   (search these profiles instead of the installed ones)
///
/// They sit beside the Custom keys (distortion=…, vignette=…, edge=…), which `SmartFilterParams`
/// applies.
public enum LensProfileOptions {
    enum Key { case profile, geometric, chromatic, vignette, autoScale, dir }

    static let keys: [String: Key] = [
        "profile": .profile, "lensprofile": .profile,
        "geometric": .geometric, "geometricdistortion": .geometric, "geo": .geometric,
        "ca": .chromatic, "chromatic": .chromatic, "chromaticaberration": .chromatic,
        "vignetteprofile": .vignette, "profilevignette": .vignette,
        "autoscale": .autoScale, "autoscaleimage": .autoScale,
        "profiledir": .dir, "profilesdir": .dir,
    ]

    static func norm(_ k: String) -> String { k.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") }

    public static func isOption(_ key: String) -> Bool { keys[norm(key)] != nil }

    /// Pulls `profile=…` out of raw words before they are split at spaces and commas (a profile's
    /// name holds both): quoted ("…" or '…') up to the closing quote, else up to the next `key=`.
    public static func extract(_ words: [String]) -> (profile: String?, rest: [String]) {
        var profile: String?
        var rest: [String] = []
        let start = try! NSRegularExpression(pattern: "(^|[\\s,])(lens-?profile|profile)=", options: [.caseInsensitive])
        let next = try! NSRegularExpression(pattern: "[\\s,]+[A-Za-z][A-Za-z_-]*=", options: [])
        for w in words {
            let ns = w as NSString
            guard let m = start.firstMatch(in: w, range: NSRange(location: 0, length: ns.length)) else { rest.append(w); continue }
            let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            if !before.isEmpty { rest.append(before) }
            var tail = ns.substring(from: m.range.location + m.range.length)
            var value: String
            if let q = tail.first, "\"'“‘".contains(q) {
                let close: Character = q == "“" ? "”" : q == "‘" ? "’" : q
                let body = tail.dropFirst()
                if let e = body.firstIndex(of: close) {
                    value = String(body[..<e]); tail = String(body[body.index(after: e)...])
                } else {
                    value = String(body); tail = ""
                }
            } else {
                let t = tail as NSString
                if let n = next.firstMatch(in: tail, range: NSRange(location: 0, length: t.length)) {
                    value = t.substring(to: n.range.location); tail = t.substring(from: n.range.location)
                } else {
                    value = tail; tail = ""
                }
            }
            value = value.trimmingCharacters(in: .whitespaces)
            profile = value
            let r = tail.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if !r.isEmpty { rest.append(r) }
        }
        return (profile, rest)
    }

    /// Splits key=value pairs into these options and the rest.
    public static func split(_ pairs: [(String, String)]) -> (options: [(String, String)], rest: [(String, String)]) {
        var o: [(String, String)] = [], r: [(String, String)] = []
        for p in pairs { if isOption(p.0) { o.append(p) } else { r.append(p) } }
        return (o, r)
    }

    /// Applies the options to a Lens Correction filter: the profile first (resolved for the layer),
    /// then the checkboxes.
    public static func apply(_ opts: [(String, String)], to filter: SmartFilter, context: LensProfileContext,
                             library: LensProfileLibrary? = nil) throws -> SmartFilter {
        guard !opts.isEmpty else { return filter }
        guard filter.kind == .lensCorrection else {
            throw SmartFilterParams.BadValue("\(filter.kind.label) has no lens profile (profile=… is Lens Correction's)")
        }
        var f = filter
        var lib = library ?? .shared
        if let d = opts.first(where: { keys[norm($0.0)] == .dir })?.1 {
            lib = .at(d.split(separator: ":").map { URL(fileURLWithPath: (String($0) as NSString).expandingTildeInPath, isDirectory: true) })
        }
        if let spec = opts.last(where: { keys[norm($0.0)] == .profile })?.1 {
            f.lensProfile = try resolve(spec, old: f.lensProfile, context: context, library: lib)
        }
        for (k, v) in opts {
            guard let key = keys[norm(k)], ![.profile, .dir].contains(key) else { continue }
            let on = try SmartFilterParams.bool(v)
            guard f.lensProfile != nil else {
                throw SmartFilterParams.BadValue("\(k) needs a lens profile first: profile=auto or profile=\"<name>\" (doc lens-profiles lists them)")
            }
            switch key {
            case .geometric: f.lensProfile?.geometric = on
            case .chromatic: f.lensProfile?.chromatic = on
            case .vignette: f.lensProfile?.vignette = on
            case .autoScale: f.lensProfile?.autoScale = on
            default: break
            }
        }
        return f
    }

    /// profile=auto | none | name | file.lcp → the correction (nil for none).
    public static func resolve(_ spec: String, old: LensProfileCorrection?, context: LensProfileContext,
                               library lib: LensProfileLibrary) throws -> LensProfileCorrection? {
        let s = spec.trimmingCharacters(in: .whitespaces)
        switch s.lowercased() {
        case "", "none", "off", "no":
            return nil
        case "auto", "automatic":
            guard let m = lib.best(for: context.shot) else { throw SmartFilterParams.BadValue(noMatch(context, lib)) }
            let p = try lib.profile(m.profile)
            return LensProfileCorrection.resolve(p, context: context, automatic: true).keepingSwitches(of: old)
        default:
            if s.lowercased().hasSuffix(".lcp") {
                let url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
                do {
                    let p = try LensProfile.read(url)
                    return LensProfileCorrection.resolve(p, context: context, automatic: false).keepingSwitches(of: old)
                } catch { throw SmartFilterParams.BadValue("\(error)") }
            }
            guard let hit = lib.named(s, shot: context.shot) else {
                throw SmartFilterParams.BadValue(lib.index().isEmpty
                    ? "No lens profiles found (Adobe's Camera Raw profiles aren't installed); load a file with profile=/path/to/file.lcp"
                    : "No installed lens profile named “\(s)” (doc lens-profiles lists them)")
            }
            return LensProfileCorrection.resolve(try lib.profile(hit), context: context, automatic: false).keepingSwitches(of: old)
        }
    }

    /// A profile carried to another layer (Filter ▸ Last Filter): Auto matches again for that
    /// layer's photo (nil when nothing matches), a chosen profile is resolved again for its shot
    /// (kept as it is when the profile isn't installed here).
    public static func reresolved(_ c: LensProfileCorrection, context: LensProfileContext,
                                  library lib: LensProfileLibrary = .shared) -> LensProfileCorrection? {
        if c.automatic {
            guard let m = lib.best(for: context.shot), let p = try? lib.profile(m.profile) else { return nil }
            return LensProfileCorrection.resolve(p, context: context, automatic: true).keepingSwitches(of: c)
        }
        guard let s = lib.index().first(where: { $0.profileName == c.profileName && URL(fileURLWithPath: $0.path).lastPathComponent == c.file }),
              let p = try? lib.profile(s) else { return c }
        return LensProfileCorrection.resolve(p, context: context, automatic: false).keepingSwitches(of: c)
    }

    static func noMatch(_ c: LensProfileContext, _ lib: LensProfileLibrary) -> String {
        if lib.index().isEmpty { return "No lens profiles found (Adobe's Camera Raw profiles aren't installed); load a file with profile=/path/to/file.lcp" }
        guard let s = c.shot else {
            return "The layer's photo has no camera or lens information, so Auto can't pick a profile; name one with profile=\"<name>\" (doc lens-profiles lists them)"
        }
        return "No lens profile matches \(s.summary.isEmpty ? "this photo" : s.summary); name one with profile=\"<name>\" (doc lens-profiles lists them)"
    }
}
