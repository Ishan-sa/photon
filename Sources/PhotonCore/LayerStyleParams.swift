import Foundation

/// Layer styles as key=value words, for the CLI/MCP (`doc style … add drop-shadow size=8`) and
/// the harness (`--ps-style dropShadow:size=8`).
///
/// Keys (each style takes the ones that apply): enabled, color (#rrggbb), blend, opacity (0–1 or
/// 75%), angle, global (use global light), distance, spread / choke, size, noise, knockout,
/// technique (softer/precise; smooth/chisel-hard/chisel-soft), range, source (center/edge),
/// position (outside/inside/center), gradient (#a,#b[,…] colours spread evenly), gradient-style
/// (linear/radial/angle/reflected/diamond), reverse, scale (%), align, style (bevel: inner/outer/
/// emboss/pillow), depth (%), direction (up/down), soften, altitude, highlight, highlight-blend,
/// highlight-opacity, shadow, shadow-blend, shadow-opacity; contour (a preset: linear, cone,
/// cone-inverted, cove-deep, cove-shallow, gaussian, half-round, ring, ring-double, rolling-slope,
/// rounded-steps, sawtooth), anti-alias, invert (satin), pattern (a built-in or library pattern),
/// pattern-scale / scale, link, fill (stroke: color/gradient/pattern), shape-burst, gloss-contour,
/// gloss-anti-alias, contour-range, texture (a pattern; on), texture-depth, texture-scale,
/// texture-invert, texture-link.
public enum LayerStyleParams {
    public struct BadValue: Error, CustomStringConvertible {
        public let description: String
        init(_ s: String) { description = s }
    }

    public static let keysHelp = "enabled, color, blend, opacity, angle, global, distance, spread/choke, size, noise, knockout, contour, anti-alias, technique, range, source, position, fill, gradient, gradient-style (incl. shape-burst on a stroke), reverse, scale, align, pattern, link, invert, style, depth, direction, soften, altitude, highlight, highlight-blend, highlight-opacity, shadow, shadow-blend, shadow-opacity, gloss-contour, gloss-anti-alias, contour-range, texture, texture-depth, texture-scale, texture-invert, texture-link"

    /// A new style of `kind` (Photoshop's defaults) with `pairs` applied.
    public static func make(_ kind: LayerStyleKind, _ pairs: [(String, String)]) throws -> LayerStyle {
        try apply(pairs, to: kind.defaultStyle)
    }

    /// Splits "a=1,b=2" or ["a=1", "b=2"] into pairs.
    public static func pairs(_ words: [String]) throws -> [(String, String)] {
        try words.flatMap { $0.split(separator: ",", omittingEmptySubsequences: true).map(String.init) }
            .reduce(into: [(String, String)]()) { out, w in
                // gradient=#000,#fff: the colours after the first ride along as bare words
                if !w.contains("="), let last = out.last, last.0 == "gradient" {
                    out[out.count - 1].1 += "," + w; return
                }
                guard let eq = w.firstIndex(of: "=") else { throw BadValue("“\(w)”: expected key=value") }
                out.append((String(w[..<eq]).trimmingCharacters(in: .whitespaces).lowercased(),
                            String(w[w.index(after: eq)...]).trimmingCharacters(in: .whitespaces)))
            }
    }

    public static func apply(_ pairs: [(String, String)], to style: LayerStyle) throws -> LayerStyle {
        var st = style
        for (k, v) in pairs { st = try apply(k, v, to: st) }
        return st
    }

    // MARK: Values

    public static func number(_ v: String) throws -> Double {
        let t = v.trimmingCharacters(in: CharacterSet(charactersIn: "%°px "))
        guard let d = Double(t), d.isFinite else { throw BadValue("“\(v)” isn't a number") }
        return d
    }

    /// 0–1, or a percent ("75%", or a number above 1).
    public static func fraction(_ v: String) throws -> Double {
        let d = try number(v)
        let f = v.hasSuffix("%") || d > 1 ? d / 100 : d
        return min(max(f, 0), 1)
    }

    public static func bool(_ v: String) throws -> Bool {
        switch v.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: throw BadValue("“\(v)”: say on or off")
        }
    }

    public static func color(_ v: String) throws -> RGB {
        var s = v.trimmingCharacters(in: .whitespaces)
        switch s.lowercased() {
        case "black": return .black
        case "white": return .white
        case "red": return RGB(1, 0, 0)
        default: break
        }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { throw BadValue("“\(v)”: colours are #rrggbb") }
        return RGB(Double((n >> 16) & 0xff) / 255, Double((n >> 8) & 0xff) / 255, Double(n & 0xff) / 255)
    }

    public static func hex(_ c: RGB) -> String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", b(c.r), b(c.g), b(c.b))
    }

    public static func blend(_ v: String) throws -> BlendMode {
        let k = v.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        guard let m = BlendMode.allCases.first(where: { $0.rawValue.lowercased() == k }) else {
            throw BadValue("“\(v)”: blend is one of \(BlendMode.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return m
    }

    static func gradientStops(_ v: String) throws -> [GradientStop] {
        let cs = try v.split(separator: ",").map { try color(String($0)) }
        guard cs.count >= 2 else { throw BadValue("gradient: two colours at least, #a,#b") }
        return cs.enumerated().map { GradientStop(Double($0.offset) / Double(cs.count - 1), $0.element) }
    }

    public static func contour(_ v: String) throws -> StyleContour {
        guard let c = StyleContour.named(v) else {
            throw BadValue("“\(v)”: contour is one of \(StyleContour.presets.map(\.cliName).joined(separator: ", "))")
        }
        return c
    }

    /// A pattern by built-in name, library id or name.
    public static func pattern(_ v: String) throws -> PatternFill {
        guard let p = PatternLibrary.shared.find(v) else {
            throw BadValue("“\(v)”: no such pattern (built-ins: \(BuiltInPattern.allCases.map(\.rawValue).joined(separator: ", ")), or a library pattern's name)")
        }
        return p
    }

    /// pattern, scale, angle, link, offset-x/offset-y on a pattern (prefix stripped by the caller).
    static func applyPattern(_ k: String, _ v: String, _ p: inout PatternFill) throws -> Bool {
        switch k {
        case "pattern": let keep = p; p = try pattern(v); p.scale = keep.scale; p.angle = keep.angle; p.linked = keep.linked
        case "scale", "pattern-scale": p.scale = min(max(try number(v), 1), 1000)
        case "angle", "pattern-angle": p.angle = try number(v)
        case "link", "linked": p.linked = try bool(v)
        case "offset-x", "offsetx": p.offsetX = try number(v)
        case "offset-y", "offsety": p.offsetY = try number(v)
        default: return false
        }
        return true
    }

    static func gradientStyle(_ v: String) throws -> GradientStyle {
        guard let s = GradientStyle(rawValue: v.lowercased()) else {
            throw BadValue("“\(v)”: gradient style is \(GradientStyle.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return s
    }

    static func applyGradient(_ k: String, _ v: String, _ g: inout GradientFill) throws -> Bool {
        switch k {
        case "gradient": g.stops = try gradientStops(v); g.opacities = []
        case "gradient-style", "gradientstyle": g.style = try gradientStyle(v)
        case "angle": g.angle = try number(v)
        case "scale": g.scale = min(max(try number(v), 10), 150)
        case "reverse": g.reverse = try bool(v)
        default: return false
        }
        return true
    }

    // MARK: Keys

    static func apply(_ k0: String, _ v: String, to style: LayerStyle) throws -> LayerStyle {
        let k = k0 == "antialias" || k0 == "anti-aliased" ? "anti-alias" : k0
        func unknown() -> BadValue { BadValue("\(style.kind.label) has no “\(k)” (keys: \(keysHelp))") }
        if k == "enabled" || k == "visible" { var s = style; s.enabled = try bool(v); return s }
        switch style {
        case .dropShadow(var x), .innerShadow(var x):
            switch k {
            case "color": x.color = try color(v)
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            case "angle": x.angle = try number(v); x.useGlobalLight = false
            case "global", "global-light", "usegloballight": x.useGlobalLight = try bool(v)
            case "distance": x.distance = max(try number(v), 0)
            case "spread", "choke": x.spread = min(max(try number(v), 0), 100)
            case "size": x.size = max(try number(v), 0)
            case "noise": x.noise = try fraction(v)
            case "knockout", "knocksout": x.knocksOut = try bool(v)
            case "contour": x.contour = try contour(v)
            case "anti-alias": x.antiAlias = try bool(v)
            default: throw unknown()
            }
            if case .dropShadow = style { return .dropShadow(x) }
            return .innerShadow(x)
        case .outerGlow(var x), .innerGlow(var x):
            switch k {
            case "color": x.color = try color(v); x.gradient = nil
            case "gradient": x.gradient = GradientFill(); x.gradient?.stops = try gradientStops(v)
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            case "spread", "choke": x.spread = min(max(try number(v), 0), 100)
            case "size": x.size = max(try number(v), 0)
            case "technique":
                guard let t = GlowTechnique(rawValue: v.lowercased()) else { throw BadValue("technique: softer or precise") }
                x.technique = t
            case "range": x.range = min(max(try number(v), 1), 100)
            case "source":
                guard let s = GlowSource(rawValue: v.lowercased()) else { throw BadValue("source: center or edge") }
                x.source = s
            case "noise": x.noise = try fraction(v)
            case "contour": x.contour = try contour(v)
            case "anti-alias": x.antiAlias = try bool(v)
            default: throw unknown()
            }
            if case .outerGlow = style { return .outerGlow(x) }
            return .innerGlow(x)
        case .stroke(var x):
            switch k {
            case "size", "width": x.width = max(try number(v), 0)
            case "position":
                guard let p = StrokeAlignment(rawValue: v.lowercased() == "centre" ? "center" : v.lowercased()) else { throw BadValue("position: outside, inside or center") }
                x.position = p
            case "color": x.color = try color(v); x.fillType = .color
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            case "align": x.alignWithLayer = try bool(v)
            case "fill", "fill-type", "filltype":
                guard let t = StrokeFillType(rawValue: v.lowercased()) else { throw BadValue("fill: color, gradient or pattern") }
                if t == .gradient, x.gradient == nil { x.gradient = GradientFill() }
                if t == .pattern, x.pattern == nil { x.pattern = PatternFill(.checker) }
                x.fillType = t
            case "shape-burst", "shapeburst": x.shapeBurst = try bool(v); if x.shapeBurst { x.gradient = x.gradient ?? GradientFill(); x.fillType = .gradient }
            case "gradient-style" where v.lowercased().replacingOccurrences(of: "-", with: "") == "shapeburst":
                x.shapeBurst = true; x.gradient = x.gradient ?? GradientFill(); x.fillType = .gradient
            case "pattern", "pattern-scale", "link", "linked", "offset-x", "offset-y", "pattern-angle":
                var p = x.pattern ?? PatternFill(.checker)
                _ = try applyPattern(k, v, &p)
                x.pattern = p; x.fillType = .pattern
            default:
                var g = x.gradient ?? GradientFill()
                guard try applyGradient(k, v, &g) else { throw unknown() }
                if k == "gradient-style" { x.shapeBurst = false }
                x.gradient = g
                x.fillType = .gradient
            }
            return .stroke(x)
        case .colorOverlay(var x):
            switch k {
            case "color": x.color = try color(v)
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            default: throw unknown()
            }
            return .colorOverlay(x)
        case .gradientOverlay(var x):
            switch k {
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            case "align": x.alignWithLayer = try bool(v)
            case "style": x.gradient.style = try gradientStyle(v)
            default:
                guard try applyGradient(k, v, &x.gradient) else { throw unknown() }
            }
            return .gradientOverlay(x)
        case .bevel(var x):
            switch k {
            case "style":
                let s = v.lowercased().replacingOccurrences(of: "-", with: "")
                switch s {
                case "inner", "innerbevel": x.style = .innerBevel
                case "outer", "outerbevel": x.style = .outerBevel
                case "emboss": x.style = .emboss
                case "pillow", "pillowemboss": x.style = .pillowEmboss
                case "stroke", "strokeemboss": x.style = .strokeEmboss
                default: throw BadValue("style: inner, outer, emboss, pillow or stroke")
                }
            case "technique":
                switch v.lowercased().replacingOccurrences(of: "-", with: "") {
                case "smooth": x.technique = .smooth
                case "chiselhard", "hard", "chisel": x.technique = .chiselHard
                case "chiselsoft", "soft": x.technique = .chiselSoft
                default: throw BadValue("technique: smooth, chisel-hard or chisel-soft")
                }
            case "depth": x.depth = min(max(try number(v), 1), 1000)
            case "direction":
                switch v.lowercased() {
                case "up": x.up = true
                case "down": x.up = false
                default: throw BadValue("direction: up or down")
                }
            case "size": x.size = max(try number(v), 0)
            case "soften": x.soften = max(try number(v), 0)
            case "angle": x.angle = try number(v); x.useGlobalLight = false
            case "altitude": x.altitude = min(max(try number(v), 0), 90)
            case "global", "global-light", "usegloballight": x.useGlobalLight = try bool(v)
            case "highlight", "highlight-color": x.highlightColor = try color(v)
            case "highlight-blend", "highlight-mode": x.highlightBlend = try blend(v)
            case "highlight-opacity": x.highlightOpacity = try fraction(v)
            case "shadow", "shadow-color": x.shadowColor = try color(v)
            case "shadow-blend", "shadow-mode": x.shadowBlend = try blend(v)
            case "shadow-opacity": x.shadowOpacity = try fraction(v)
            case "gloss-contour", "gloss": x.glossContour = try contour(v)
            case "gloss-anti-alias", "gloss-antialias": x.glossAntiAlias = try bool(v)
            case "contour": x.contour = try contour(v); x.contourEnabled = true
            case "contour-enabled": x.contourEnabled = try bool(v)
            case "contour-range": x.contourRange = min(max(try number(v), 1), 100)
            case "anti-alias", "contour-anti-alias": x.contourAntiAlias = try bool(v)
            case "texture":
                if let on = try? bool(v) { x.textureEnabled = on } else {
                    let keep = x.texture
                    x.texture = try pattern(v); x.texture.scale = keep.scale; x.texture.linked = keep.linked; x.textureEnabled = true
                }
            case "texture-depth": x.textureDepth = min(max(try number(v), -1000), 1000)
            case "texture-scale": x.texture.scale = min(max(try number(v), 1), 1000)
            case "texture-invert": x.textureInvert = try bool(v)
            case "texture-link": x.texture.linked = try bool(v)
            default: throw unknown()
            }
            return .bevel(x)
        case .satin(var x):
            switch k {
            case "color": x.color = try color(v)
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            case "angle": x.angle = try number(v)
            case "distance": x.distance = max(try number(v), 0)
            case "size": x.size = max(try number(v), 0)
            case "contour": x.contour = try contour(v)
            case "anti-alias": x.antiAlias = try bool(v)
            case "invert": x.invert = try bool(v)
            default: throw unknown()
            }
            return .satin(x)
        case .patternOverlay(var x):
            switch k {
            case "blend", "mode": x.blend = try blend(v)
            case "opacity": x.opacity = try fraction(v)
            default: guard try applyPattern(k, v, &x.pattern) else { throw unknown() }
            }
            return .patternOverlay(x)
        }
    }

    // MARK: Describing

    /// The style's settings as key/value words (what `doc style list` prints).
    public static func describe(_ style: LayerStyle) -> [(String, String)] {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
        func pct(_ v: Double) -> String { n((v * 100).rounded()) + "%" }
        func grad(_ g: GradientFill) -> [(String, String)] {
            [("gradient", g.stops.map { hex($0.color) }.joined(separator: ",")), ("gradient-style", g.style.rawValue),
             ("angle", n(g.angle)), ("scale", n(g.scale) + "%"), ("reverse", g.reverse ? "on" : "off")]
        }
        func pat(_ p: PatternFill) -> [(String, String)] {
            [("pattern", p.isBuiltIn ? String(p.patternID.dropFirst("builtin.".count)) : p.name), ("scale", n(p.scale) + "%"),
             ("angle", n(p.angle)), ("link", p.linked ? "on" : "off")]
        }
        var out: [(String, String)] = [("enabled", style.enabled ? "on" : "off")]
        switch style {
        case .dropShadow(let x), .innerShadow(let x):
            out += [("color", hex(x.color)), ("blend", x.blend.rawValue), ("opacity", pct(x.opacity)),
                    ("angle", n(x.angle)), ("global", x.useGlobalLight ? "on" : "off"), ("distance", n(x.distance)),
                    (style.kind == .dropShadow ? "spread" : "choke", n(x.spread) + "%"), ("size", n(x.size)), ("noise", pct(x.noise))]
            if style.kind == .dropShadow { out.append(("knockout", x.knocksOut ? "on" : "off")) }
            out += [("contour", x.contour.cliName), ("anti-alias", x.antiAlias ? "on" : "off")]
        case .outerGlow(let x), .innerGlow(let x):
            out += [x.gradient.map { ("gradient", $0.stops.map { hex($0.color) }.joined(separator: ",")) } ?? ("color", hex(x.color)),
                    ("blend", x.blend.rawValue), ("opacity", pct(x.opacity)), ("technique", x.technique.rawValue),
                    (style.kind == .outerGlow ? "spread" : "choke", n(x.spread) + "%"), ("size", n(x.size)),
                    ("range", n(x.range) + "%"), ("noise", pct(x.noise))]
            if style.kind == .innerGlow { out.append(("source", x.source.rawValue)) }
            out += [("contour", x.contour.cliName), ("anti-alias", x.antiAlias ? "on" : "off")]
        case .stroke(let x):
            out += [("size", n(x.width)), ("position", x.position.rawValue), ("blend", x.blend.rawValue), ("opacity", pct(x.opacity)),
                    ("fill", x.fillType.rawValue)]
            switch x.fillType {
            case .gradient:
                out += grad(x.gradient ?? GradientFill()) + [("align", x.alignWithLayer ? "on" : "off"), ("shape-burst", x.shapeBurst ? "on" : "off")]
            case .pattern: out += pat(x.pattern ?? PatternFill(.checker))
            case .color: out.append(("color", hex(x.color)))
            }
        case .colorOverlay(let x):
            out += [("color", hex(x.color)), ("blend", x.blend.rawValue), ("opacity", pct(x.opacity))]
        case .gradientOverlay(let x):
            out += [("blend", x.blend.rawValue), ("opacity", pct(x.opacity))] + grad(x.gradient) + [("align", x.alignWithLayer ? "on" : "off")]
        case .bevel(let x):
            out += [("style", x.style.rawValue), ("technique", x.technique.rawValue), ("depth", n(x.depth) + "%"),
                    ("direction", x.up ? "up" : "down"), ("size", n(x.size)), ("soften", n(x.soften)),
                    ("angle", n(x.angle)), ("altitude", n(x.altitude)), ("global", x.useGlobalLight ? "on" : "off"),
                    ("highlight", hex(x.highlightColor)), ("highlight-blend", x.highlightBlend.rawValue), ("highlight-opacity", pct(x.highlightOpacity)),
                    ("shadow", hex(x.shadowColor)), ("shadow-blend", x.shadowBlend.rawValue), ("shadow-opacity", pct(x.shadowOpacity)),
                    ("gloss-contour", x.glossContour.cliName), ("gloss-anti-alias", x.glossAntiAlias ? "on" : "off")]
            if x.contourEnabled { out += [("contour", x.contour.cliName), ("contour-range", n(x.contourRange) + "%")] }
            if x.textureEnabled {
                out += [("texture", x.texture.isBuiltIn ? String(x.texture.patternID.dropFirst("builtin.".count)) : x.texture.name),
                        ("texture-depth", n(x.textureDepth) + "%"), ("texture-scale", n(x.texture.scale) + "%"), ("texture-invert", x.textureInvert ? "on" : "off")]
            }
        case .satin(let x):
            out += [("color", hex(x.color)), ("blend", x.blend.rawValue), ("opacity", pct(x.opacity)), ("angle", n(x.angle)),
                    ("distance", n(x.distance)), ("size", n(x.size)), ("contour", x.contour.cliName), ("anti-alias", x.antiAlias ? "on" : "off"),
                    ("invert", x.invert ? "on" : "off")]
        case .patternOverlay(let x):
            out += [("blend", x.blend.rawValue), ("opacity", pct(x.opacity))] + pat(x.pattern)
        }
        return out
    }
}
