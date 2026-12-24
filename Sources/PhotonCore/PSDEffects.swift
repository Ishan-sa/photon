import CoreGraphics
import Foundation

/// Photoshop layer effects in a PSD: Photon's layer styles as the 'lfx2' Object Effects descriptor
/// (and 'lmfx' when a kind repeats), read back into styles; the patterns they use as the global
/// 'Patt' block; Global Light as image resources 1037/1049.
///
/// Every Photon style has a Photoshop counterpart. What isn't representable (two of a kind that
/// Photoshop allows only once: glows, satin, bevel, pattern overlay) makes the exporter bake the
/// layer's styles into its pixels instead.
enum PSDEffects {
    // MARK: Units and enums

    static func px(_ v: Double) -> PSDValue { .unitFloat(unit: "#Pxl", value: v) }
    static func pct(_ v: Double) -> PSDValue { .unitFloat(unit: "#Prc", value: v) }
    static func ang(_ v: Double) -> PSDValue { .unitFloat(unit: "#Ang", value: v) }

    /// Writing a Grayscale document: its colours are Photoshop's grey ones.
    @TaskLocal static var grayscale = false

    static func color(_ c: RGB) -> PSDValue { .object(colorDescriptor(c)) }

    static func colorDescriptor(_ c: RGB) -> PSDDescriptor {
        if let l = c.ink?.lab {                                                 // a Lab document's
            return PSDDescriptor("LbCl", [("Lmnc", .double(l.l)), ("A   ", .double(l.a)), ("B   ", .double(l.b))])
        }
        if let i = c.ink {                                                      // a CMYK document's: per cent of each ink
            return PSDDescriptor("CMYC", [("Cyn ", .double(i.c * 100)), ("Mgnt", .double(i.m * 100)), ("Ylw ", .double(i.y * 100)), ("Blck", .double(i.k * 100))])
        }
        if grayscale { return PSDDescriptor("Grsc", [("Gry ", .double((1 - c.r) * 100))]) }           // per cent of ink
        return PSDDescriptor("RGBC", [("Rd  ", .double(c.r * 255)), ("Grn ", .double(c.g * 255)), ("Bl  ", .double(c.b * 255))])
    }

    /// Photoshop's 'BlnM' enum values for every blend mode.
    static let blendKeys: [BlendMode: String] = [
        .normal: "Nrml", .dissolve: "Dslv", .darken: "Drkn", .multiply: "Mltp", .colorBurn: "CBrn", .linearBurn: "linearBurn",
        .darkerColor: "darkerColor", .lighten: "Lghn", .screen: "Scrn", .colorDodge: "CDdg", .linearDodge: "linearDodge",
        .lighterColor: "lighterColor", .overlay: "Ovrl", .softLight: "SftL", .hardLight: "HrdL", .vividLight: "vividLight",
        .linearLight: "linearLight", .pinLight: "pinLight", .hardMix: "hardMix", .difference: "Dfrn", .exclusion: "Xclu",
        .subtract: "blendSubtraction", .divide: "blendDivide", .hue: "H   ", .saturation: "Strt", .color: "Clr ", .luminosity: "Lmns",
    ]

    static func blend(_ m: BlendMode) -> PSDValue { .enumerated(type: "BlnM", value: blendKeys[m] ?? "Nrml") }

    /// A Photoshop blend mode value as Photon's (exact = false when unknown).
    static func blend(_ v: PSDValue?) -> (BlendMode, Bool) {
        guard case .enumerated(_, let k)? = v else { return (.normal, true) }
        if let m = blendKeys.first(where: { $0.value == k })?.key { return (m, true) }
        return (.normal, false)
    }

    static func contour(_ c: StyleContour) -> PSDValue {
        .object(PSDDescriptor("ShpC", [
            ("Nm  ", .text(c.name)),
            ("Crv ", .list(c.points.map { p in
                var items: [(String, PSDValue)] = [("Hrzn", .double(p.x * 255)), ("Vrtc", .double(p.y * 255))]
                if p.corner { items.append(("Cnty", .bool(false))) }
                return .object(PSDDescriptor("CrPt", items))
            })),
        ]))
    }

    static func contour(_ d: PSDDescriptor?) -> StyleContour? {
        guard let d, case .list(let l)? = d["Crv "] else { return nil }
        let pts: [ContourPoint] = l.compactMap {
            guard case .object(let o) = $0, let x = o.number("Hrzn"), let y = o.number("Vrtc") else { return nil }
            return ContourPoint(min(max(x / 255, 0), 1), min(max(y / 255, 0), 1), corner: o.bool("Cnty") == false)
        }
        guard pts.count >= 2 else { return nil }
        let name: String = { if case .text(let t)? = d["Nm  "] { return t }; return "Custom" }()
        // a preset under Photoshop's name comes back as Photon's own (same curve, same name)
        if let p = StyleContour.presets.first(where: { $0.name == name }), p.points.count == pts.count,
           zip(p.points, pts).allSatisfy({ abs($0.x - $1.x) < 0.003 && abs($0.y - $1.y) < 0.003 && $0.corner == $1.corner }) { return p }
        return StyleContour(name, pts)
    }

    // MARK: Gradients ('Grdn')

    static func gradient(_ g: GradientFill, name: String = "Custom") -> PSDValue {
        let s = g.sortedStops
        let colors: [PSDValue] = s.enumerated().map { i, st in
            .object(PSDDescriptor("Clrt", [
                ("Clr ", color(st.color)), ("Type", .enumerated(type: "Clry", value: "UsrS")),
                ("Lctn", .long(Int((st.location * 4096).rounded()))),
                // a stop's midpoint is that of the segment before it
                ("Mdpn", .long(Int(((i > 0 ? g.midpoint(i - 1) : 0.5) * 100).rounded()))),
            ]))
        }
        let ops = g.effectiveOpacityStops
        let trans: [PSDValue] = ops.enumerated().map { i, st in
            .object(PSDDescriptor("TrnS", [
                ("Opct", pct(st.opacity * 100)), ("Lctn", .long(Int((st.location * 4096).rounded()))),
                ("Mdpn", .long(Int(((i > 0 ? ops[i - 1].midpoint : 0.5) * 100).rounded()))),
            ]))
        }
        return .object(PSDDescriptor("Grdn", [
            ("Nm  ", .text(name)), ("GrdF", .enumerated(type: "GrdF", value: "CstS")), ("Intr", .double(4096)),
            ("Clrs", .list(colors)), ("Trns", .list(trans)),
        ]))
    }

    /// The stops, midpoints and opacity stops of a 'Grdn' (style, angle… are the caller's).
    static func gradient(_ d: PSDDescriptor?, into g: inout GradientFill) -> Bool {
        guard let d, case .list(let cl)? = d["Clrs"] else { return false }
        let interp = max(d.number("Intr") ?? 4096, 1)             // 0 would make every place "not a number"
        var stops: [GradientStop] = [], mids: [Double] = []
        for (i, v) in cl.enumerated() {
            guard case .object(let o) = v else { continue }
            let c = o.object("Clr ").flatMap(PSDAdjustments.color) ?? .black
            stops.append(GradientStop(min(max((o.number("Lctn") ?? 0) / interp, 0), 1), c))
            if i > 0 { mids.append((o.number("Mdpn") ?? 50) / 100) }
        }
        guard stops.count >= 1 else { return false }
        if stops.count == 1 { stops.append(GradientStop(1, stops[0].color)) }
        g.stops = stops
        g.midpoints = mids.allSatisfy { abs($0 - 0.5) < 1e-6 } ? [] : mids
        g.opacities = []
        g.opacityStops = []
        if case .list(let tl)? = d["Trns"] {
            var ops: [GradientOpacityStop] = []
            for v in tl {
                guard case .object(let o) = v else { continue }
                ops.append(GradientOpacityStop(min(max((o.number("Lctn") ?? 0) / interp, 0), 1), min(max((o.number("Opct") ?? 100) / 100, 0), 1)))
                if ops.count > 1 { ops[ops.count - 2].midpoint = GradientFill.clampMid((o.number("Mdpn") ?? 50) / 100) }
            }
            // all opaque at the ends only: nothing to keep
            if !(ops.count == 2 && ops.allSatisfy({ $0.opacity >= 1 }) && ops[0].location == 0 && ops[1].location == 1) { g.opacityStops = ops }
        }
        return true
    }

    static let gradientTypes: [GradientStyle: String] = [.linear: "Lnr ", .radial: "Rdl ", .angle: "Angl", .reflected: "Rflc", .diamond: "Dmnd"]

    // MARK: Patterns

    /// The id a pattern carries in the PSD (Photoshop matches it against the file's 'Patt').
    static func patternID(_ p: PatternFill) -> String {
        if let b = BuiltInPattern(id: p.patternID) { return "photon-builtin-" + b.rawValue }
        return p.patternID
    }

    static func pattern(_ p: PatternFill) -> PSDValue {
        .object(PSDDescriptor("Ptrn", [("Nm  ", .text(p.name)), ("Idnt", .text(patternID(p)))]))
    }

    static func phase(_ p: PatternFill) -> PSDValue {
        .object(PSDDescriptor("Pnt ", [("Hrzn", .double(p.offsetX)), ("Vrtc", .double(p.offsetY))]))
    }

    // MARK: - Writing

    /// Kinds Photoshop lets a layer have more than once (lmfx lists).
    static let multiKeys: [LayerStyleKind: String] = [
        .dropShadow: "dropShadowMulti", .innerShadow: "innerShadowMulti", .colorOverlay: "solidFillMulti",
        .gradientOverlay: "gradientFillMulti", .stroke: "frameFXMulti",
    ]

    /// True when Photoshop can take every style as an effect.
    static func representable(_ styles: [LayerStyle]) -> Bool {
        for k in LayerStyleKind.allCases where multiKeys[k] == nil {
            if styles.filter({ $0.kind == k }).count > 1 { return false }
        }
        return true
    }

    static func key(_ k: LayerStyleKind) -> String {
        switch k {
        case .dropShadow: "DrSh"
        case .innerShadow: "IrSh"
        case .outerGlow: "OrGl"
        case .innerGlow: "IrGl"
        case .stroke: "FrFX"
        case .colorOverlay: "SoFi"
        case .gradientOverlay: "GrFl"
        case .bevel: "ebbl"
        case .satin: "ChFX"
        case .patternOverlay: "patternFill"
        }
    }

    /// One style as its effect descriptor.
    static func descriptor(_ st: LayerStyle) -> PSDDescriptor {
        let k = key(st.kind)
        var it: [(String, PSDValue)] = [("enab", .bool(st.enabled)), ("present", .bool(true)), ("showInDialog", .bool(true))]
        switch st {
        case .dropShadow(let x), .innerShadow(let x):
            it += [("Md  ", blend(x.blend)), ("Clr ", color(x.color)), ("Opct", pct(x.opacity * 100)), ("uglg", .bool(x.useGlobalLight)),
                   ("lagl", ang(x.angle)), ("Dstn", px(x.distance)), ("Ckmt", px(x.spread)), ("blur", px(x.size)), ("Nose", pct(x.noise * 100)),
                   ("AntA", .bool(x.antiAlias)), ("TrnS", contour(x.contour))]
            if st.kind == .dropShadow { it.append(("layerConceals", .bool(x.knocksOut))) }
        case .outerGlow(let x), .innerGlow(let x):
            it += [("Md  ", blend(x.blend)), ("Opct", pct(x.opacity * 100))]
            if let g = x.gradient { it.append(("Grad", gradient(g))) } else { it.append(("Clr ", color(x.color))) }
            it += [("GlwT", .enumerated(type: "BETE", value: x.technique == .precise ? "PrBL" : "SfBL")), ("Ckmt", px(x.spread)),
                   ("blur", px(x.size)), ("Nose", pct(x.noise * 100)), ("ShdN", pct(0)), ("AntA", .bool(x.antiAlias)),
                   ("TrnS", contour(x.contour)), ("Inpr", pct(x.range))]
            if st.kind == .innerGlow { it.append(("glwS", .enumerated(type: "IGSr", value: x.source == .center ? "SrcC" : "SrcE"))) }
        case .stroke(let x):
            let styl = switch x.position { case .outside: "OutF"; case .inside: "InsF"; case .center: "CtrF" }
            let paint = switch x.fillType { case .color: "SClr"; case .gradient: "GrFl"; case .pattern: "Ptrn" }
            it += [("Styl", .enumerated(type: "FStl", value: styl)), ("PntT", .enumerated(type: "FrFl", value: paint)),
                   ("Md  ", blend(x.blend)), ("Opct", pct(x.opacity * 100)), ("Sz  ", px(x.width)), ("Clr ", color(x.color))]
            if let g = x.gradient {
                it += [("Grad", gradient(g)), ("Angl", ang(g.angle)),
                       ("Type", .enumerated(type: "GrdT", value: x.shapeBurst ? "shapeburst" : (gradientTypes[g.style] ?? "Lnr "))),
                       ("Rvrs", .bool(g.reverse)), ("Scl ", pct(g.scale)), ("Algn", .bool(x.alignWithLayer))]
            }
            if let p = x.pattern {
                it += [("Ptrn", pattern(p)), ("Lnkd", .bool(p.linked)), ("phase", phase(p)), ("patternScale", pct(p.scale)),
                       ("patternAngle", ang(p.angle))]
            }
        case .colorOverlay(let x):
            it += [("Md  ", blend(x.blend)), ("Clr ", color(x.color)), ("Opct", pct(x.opacity * 100))]
        case .gradientOverlay(let x):
            let g = x.gradient
            it += [("Md  ", blend(x.blend)), ("Opct", pct(x.opacity * 100)), ("Grad", gradient(g)), ("Angl", ang(g.angle)),
                   ("Type", .enumerated(type: "GrdT", value: gradientTypes[g.style] ?? "Lnr ")), ("Rvrs", .bool(g.reverse)),
                   ("Dthr", .bool(false)), ("Algn", .bool(x.alignWithLayer)), ("Scl ", pct(g.scale)),
                   ("Ofst", .object(PSDDescriptor("Pnt ", [("Hrzn", pct(0)), ("Vrtc", pct(0))])))]
        case .bevel(let x):
            let bvlS = switch x.style {
            case .innerBevel: "InrB"; case .outerBevel: "OtrB"; case .emboss: "Embs"; case .pillowEmboss: "PlEb"; case .strokeEmboss: "strokeEmboss"
            }
            let bvlT = switch x.technique { case .smooth: "SfBL"; case .chiselHard: "PrBL"; case .chiselSoft: "Slmt" }
            it += [("hglM", blend(x.highlightBlend)), ("hglC", color(x.highlightColor)), ("hglO", pct(x.highlightOpacity * 100)),
                   ("sdwM", blend(x.shadowBlend)), ("sdwC", color(x.shadowColor)), ("sdwO", pct(x.shadowOpacity * 100)),
                   ("bvlT", .enumerated(type: "bvlT", value: bvlT)), ("bvlS", .enumerated(type: "BESl", value: bvlS)),
                   ("uglg", .bool(x.useGlobalLight)), ("lagl", ang(x.angle)), ("Lald", ang(x.altitude)), ("srgR", pct(x.depth)),
                   ("blur", px(x.size)), ("bvlD", .enumerated(type: "BESs", value: x.up ? "In  " : "Out ")),
                   ("TrnS", contour(x.glossContour)), ("antialiasGloss", .bool(x.glossAntiAlias)), ("Sftn", px(x.soften)),
                   ("useShape", .bool(x.contourEnabled)), ("MpgS", contour(x.contour)), ("AntA", .bool(x.contourAntiAlias)),
                   ("Inpr", pct(x.contourRange)), ("useTexture", .bool(x.textureEnabled)), ("InvT", .bool(x.textureInvert)),
                   ("Algn", .bool(x.texture.linked)), ("Scl ", pct(x.texture.scale)), ("textureDepth", pct(x.textureDepth)),
                   ("Ptrn", pattern(x.texture)), ("phase", phase(x.texture))]
        case .satin(let x):
            it += [("Md  ", blend(x.blend)), ("Clr ", color(x.color)), ("AntA", .bool(x.antiAlias)), ("Invr", .bool(x.invert)),
                   ("Opct", pct(x.opacity * 100)), ("lagl", ang(x.angle)), ("Dstn", px(x.distance)), ("blur", px(x.size)),
                   ("MpgS", contour(x.contour))]
        case .patternOverlay(let x):
            it += [("Md  ", blend(x.blend)), ("Opct", pct(x.opacity * 100)), ("Ptrn", pattern(x.pattern)), ("Angl", ang(x.pattern.angle)),
                   ("Scl ", pct(x.pattern.scale)), ("Algn", .bool(x.pattern.linked)), ("phase", phase(x.pattern))]
        }
        return PSDDescriptor(k, it)
    }

    /// The 'lfx2' block (the first of each kind) and, when a kind repeats, an 'lmfx' block with
    /// every instance. Patterns the styles use are added to `patterns`.
    /// A group's effects are in 'lfxs' instead, written like 'lmfx' (Photoshop doesn't look for a group's in 'lfx2').
    static func blocks(_ styles: [LayerStyle], group: Bool = false, patterns: inout [PatternFill]) -> [PSDFile.Block] {
        guard !styles.isEmpty else { return [] }
        for p in styles.flatMap(\.patterns) where !patterns.contains(where: { patternID($0) == patternID(p) }) { patterns.append(p) }
        let head: [(String, PSDValue)] = [("Scl ", pct(100)), ("masterFXSwitch", .bool(true))]
        var single = head
        for k in LayerStyleKind.allCases.reversed() {
            if let st = styles.first(where: { $0.kind == k }) { single.append((key(k), .object(descriptor(st)))) }
        }
        func block(_ key: String, _ d: PSDDescriptor) -> PSDFile.Block {
            var b = PSDBytes(); b.u32(0); b.u32(16); d.write(&b)
            return PSDFile.Block(key: key, data: b.data)
        }
        var out = group ? [] : [block("lfx2", PSDDescriptor("null", single))]
        let repeats = multiKeys.keys.contains { k in styles.filter { $0.kind == k }.count > 1 }
        if repeats || group {
            var multi = head
            for k in LayerStyleKind.allCases.reversed() {
                let list = styles.filter { $0.kind == k }
                guard !list.isEmpty else { continue }
                if let mk = multiKeys[k] {
                    multi.append((mk, .list(list.map { .object(descriptor($0)) })))
                } else {
                    multi.append((key(k), .object(descriptor(list[0]))))
                }
            }
            out.append(block(group ? "lfxs" : "lmfx", PSDDescriptor("null", multi)))
        }
        return out
    }

    /// Image resources 1037 (Global Angle) and 1049 (Global Altitude).
    static func globalLightResources(_ doc: PhotonDocument) -> [(id: Int, data: Data)] {
        var a = PSDBytes(); a.i32(Int(doc.globalLightAngle.rounded()))
        var h = PSDBytes(); h.i32(Int(doc.globalLightAltitude.rounded()))
        return [(0x040D, a.data), (0x0419, h.data)]
    }

    // MARK: - Reading

    struct Read {
        var styles: [LayerStyle] = []
        var notes: [String] = []
    }

    /// The layer's effects (a group's 'lfxs', 'lmfx', then 'lfx2'), nil when it has none Photon can read.
    /// `pattern` resolves a 'Ptrn' (name, id) to a Photon pattern.
    static func read(_ rec: PSDLayerRecord, pattern: @escaping (String, String) -> PatternFill?) -> Read? {
        guard let data = rec.block("lfxs") ?? rec.block("lmfx") ?? rec.block("lfx2"), data.count > 8 else { return nil }
        var c = PSDCursor(data)
        guard (try? c.u32()) != nil, (try? c.u32()) == 16, let d = try? PSDDescriptor.read(&c) else { return nil }
        let r = EffectReader(pattern: pattern)
        return r.read(d)
    }
}

/// Reads one effects descriptor into styles, collecting what didn't come across.
final class EffectReader {
    let pattern: (String, String) -> PatternFill?
    var notes: [String] = []
    var approx = false
    init(pattern: @escaping (String, String) -> PatternFill?) { self.pattern = pattern }

    func number(_ o: PSDDescriptor, _ k: String, _ def: Double) -> Double { o.number(k) ?? def }

    func pat(_ o: PSDDescriptor?) -> PatternFill? {
        guard let o else { return nil }
        var name = "Pattern", id = ""
        if case .text(let t)? = o["Nm  "] { name = t }
        if case .text(let t)? = o["Idnt"] { id = t }
        if let p = pattern(name, id) { return p }
        notes.append("the pattern “\(name)” wasn't in the file (a built-in is used instead)")
        return nil
    }

    func mode(_ o: PSDDescriptor, _ k: String = "Md  ") -> BlendMode {
        let r = PSDEffects.blend(o[k])
        if !r.1 { approx = true }
        return r.0
    }

    func enumValue(_ o: PSDDescriptor, _ k: String) -> String? {
        if case .enumerated(_, let v)? = o[k] { return v }
        return nil
    }

    func color(_ o: PSDDescriptor, _ k: String, _ def: RGB) -> RGB {
        guard let c = o.object(k), let v = PSDAdjustments.color(c) else { return def }
        return v
    }

    func contour(_ o: PSDDescriptor, _ k: String, _ def: StyleContour) -> StyleContour { PSDEffects.contour(o.object(k)) ?? def }

    func phase(_ o: PSDDescriptor, _ p: inout PatternFill) {
        guard let ph = o.object("phase") else { return }
        p.offsetX = ph.number("Hrzn") ?? 0; p.offsetY = ph.number("Vrtc") ?? 0
    }

    func readOne(_ k: String, _ o: PSDDescriptor) -> LayerStyle? {
            let enabled = o.bool("enab") ?? true
            var st: LayerStyle
            switch k {
            case "DrSh", "IrSh":
                var x = StyleShadow()
                x.blend = mode(o); x.color = color(o, "Clr ", .black)
                x.opacity = number(o, "Opct", 75) / 100; x.useGlobalLight = o.bool("uglg") ?? true; x.angle = number(o, "lagl", 120)
                x.distance = number(o, "Dstn", 5); x.spread = number(o, "Ckmt", 0); x.size = number(o, "blur", 5)
                x.noise = number(o, "Nose", 0) / 100; x.antiAlias = o.bool("AntA") ?? false
                x.contour = contour(o, "TrnS", .linear)
                x.knocksOut = o.bool("layerConceals") ?? true
                st = k == "DrSh" ? .dropShadow(x) : .innerShadow(x)
            case "OrGl", "IrGl":
                var x = StyleGlow()
                x.blend = mode(o); x.opacity = number(o, "Opct", 75) / 100
                x.color = color(o, "Clr ", x.color)
                if let gd = o.object("Grad") { var g = GradientFill(); if PSDEffects.gradient(gd, into: &g) { x.gradient = g } }
                x.technique = enumValue(o, "GlwT") == "PrBL" ? .precise : .softer
                x.spread = number(o, "Ckmt", 0); x.size = number(o, "blur", 5); x.noise = number(o, "Nose", 0) / 100
                x.antiAlias = o.bool("AntA") ?? false; x.contour = contour(o, "TrnS", .linear); x.range = number(o, "Inpr", 50)
                x.source = enumValue(o, "glwS") == "SrcC" ? .center : .edge
                st = k == "OrGl" ? .outerGlow(x) : .innerGlow(x)
            case "FrFX":
                var x = StyleStroke()
                let styl = enumValue(o, "Styl")
                x.position = styl == "InsF" ? StrokeAlignment.inside : (styl == "CtrF" ? StrokeAlignment.center : StrokeAlignment.outside)
                x.blend = mode(o); x.opacity = number(o, "Opct", 100) / 100; x.width = number(o, "Sz  ", 3)
                x.color = color(o, "Clr ", .black)
                if let gd = o.object("Grad") {
                    var g = GradientFill()
                    if PSDEffects.gradient(gd, into: &g) {
                        g.angle = number(o, "Angl", 90); g.reverse = o.bool("Rvrs") ?? false; g.scale = number(o, "Scl ", 100)
                        let t = enumValue(o, "Type") ?? "Lnr "
                        x.shapeBurst = t == "shapeburst"
                        g.style = PSDEffects.gradientTypes.first { $0.value == t }?.key ?? .linear
                        x.gradient = g
                    }
                    x.alignWithLayer = o.bool("Algn") ?? true
                }
                if var p = pat(o.object("Ptrn")) {
                    p.linked = o.bool("Lnkd") ?? true
                    p.scale = number(o, "patternScale", number(o, "Scl ", 100)); p.angle = number(o, "patternAngle", 0)
                    if let ph = o.object("phase") { p.offsetX = ph.number("Hrzn") ?? 0; p.offsetY = ph.number("Vrtc") ?? 0 }
                    x.pattern = p
                }
                let paint = enumValue(o, "PntT")
                if paint == "GrFl", x.gradient != nil { x.fillType = StrokeFillType.gradient }
                else if paint == "Ptrn", x.pattern != nil { x.fillType = StrokeFillType.pattern }
                else { x.fillType = StrokeFillType.color }
                st = .stroke(x)
            case "SoFi":
                var x = StyleColorOverlay()
                x.blend = mode(o); x.color = color(o, "Clr ", RGB(1, 0, 0)); x.opacity = number(o, "Opct", 100) / 100
                st = .colorOverlay(x)
            case "GrFl":
                var x = StyleGradientOverlay()
                x.blend = mode(o); x.opacity = number(o, "Opct", 100) / 100
                var g = GradientFill()
                _ = PSDEffects.gradient(o.object("Grad"), into: &g)
                g.angle = number(o, "Angl", 90); g.reverse = o.bool("Rvrs") ?? false; g.scale = number(o, "Scl ", 100)
                let t = enumValue(o, "Type") ?? "Lnr "
                if let s = PSDEffects.gradientTypes.first(where: { $0.value == t })?.key { g.style = s } else { notes.append("a Shape Burst gradient overlay is drawn linear") }
                x.gradient = g; x.alignWithLayer = o.bool("Algn") ?? true
                st = .gradientOverlay(x)
            case "ebbl":
                var x = StyleBevel()
                x.highlightBlend = mode(o, "hglM"); x.highlightColor = color(o, "hglC", .white)
                x.highlightOpacity = number(o, "hglO", 75) / 100
                x.shadowBlend = mode(o, "sdwM"); x.shadowColor = color(o, "sdwC", .black)
                x.shadowOpacity = number(o, "sdwO", 75) / 100
                let tech = enumValue(o, "bvlT")
                x.technique = tech == "PrBL" ? BevelTechnique.chiselHard : (tech == "Slmt" ? BevelTechnique.chiselSoft : BevelTechnique.smooth)
                let styles: [String: BevelStyle] = ["OtrB": .outerBevel, "Embs": .emboss, "PlEb": .pillowEmboss, "strokeEmboss": .strokeEmboss]
                x.style = enumValue(o, "bvlS").flatMap { styles[$0] } ?? BevelStyle.innerBevel
                x.useGlobalLight = o.bool("uglg") ?? true; x.angle = number(o, "lagl", 120); x.altitude = number(o, "Lald", 30)
                x.depth = number(o, "srgR", 100); x.size = number(o, "blur", 5); x.up = enumValue(o, "bvlD") != "Out "
                x.glossContour = contour(o, "TrnS", .linear); x.glossAntiAlias = o.bool("antialiasGloss") ?? false
                x.soften = number(o, "Sftn", 0)
                x.contourEnabled = o.bool("useShape") ?? false; x.contour = contour(o, "MpgS", .linear)
                x.contourAntiAlias = o.bool("AntA") ?? false; x.contourRange = number(o, "Inpr", 50)
                x.textureEnabled = o.bool("useTexture") ?? false; x.textureInvert = o.bool("InvT") ?? false
                x.textureDepth = number(o, "textureDepth", 100)
                var tex = x.texture
                if x.textureEnabled, let p = pat(o.object("Ptrn")) { tex = p }
                tex.linked = o.bool("Algn") ?? true
                tex.scale = number(o, "Scl ", 100)
                phase(o, &tex)
                x.texture = tex
                st = .bevel(x)
            case "ChFX":
                var x = StyleSatin()
                x.blend = mode(o); x.color = color(o, "Clr ", .black)
                x.antiAlias = o.bool("AntA") ?? true; x.invert = o.bool("Invr") ?? true; x.opacity = number(o, "Opct", 50) / 100
                x.angle = number(o, "lagl", 19); x.distance = number(o, "Dstn", 11); x.size = number(o, "blur", 14)
                x.contour = contour(o, "MpgS", .gaussian)
                st = .satin(x)
            case "patternFill":
                var x = StylePatternOverlay()
                x.blend = mode(o); x.opacity = number(o, "Opct", 100) / 100
                if var p = pat(o.object("Ptrn")) {
                    p.scale = number(o, "Scl ", 100); p.angle = number(o, "Angl", 0); p.linked = o.bool("Algn") ?? true
                    if let ph = o.object("phase") { p.offsetX = ph.number("Hrzn") ?? 0; p.offsetY = ph.number("Vrtc") ?? 0 }
                    x.pattern = p
                }
                st = .patternOverlay(x)
            default:
                return nil
            }
            st.enabled = enabled
            return st
        }

    func read(_ d: PSDDescriptor) -> PSDEffects.Read? {
        let all = d.bool("masterFXSwitch") ?? true
        var byKind: [LayerStyleKind: [LayerStyle]] = [:]
        for k in d.keys {
            var base: String = k
            for (kind, mk) in PSDEffects.multiKeys where mk == k { base = PSDEffects.key(kind) }
            var list: [PSDDescriptor] = []
            if let o = d.object(k) { list = [o] }
            if case .list(let l)? = d[k] { for e in l { if case .object(let o) = e { list.append(o) } } }
            for o in list {
                let present: Bool = o.bool("present") ?? true
                if !present { continue }
                guard var st = readOne(base, o) else {
                    if k != "Scl " && k != "masterFXSwitch" { notes.append("an effect Photon doesn't have (" + k + ")") }
                    continue
                }
                if !all { st.enabled = false }
                byKind[st.kind, default: []].append(st)
            }
        }
        var styles: [LayerStyle] = []
        for kind in LayerStyleKind.allCases { styles += byKind[kind] ?? [] }
        if approx { notes.append("effect blend modes Photon doesn't have were approximated") }
        if styles.isEmpty && notes.isEmpty { return nil }
        return PSDEffects.Read(styles: styles, notes: notes)
    }
}

extension PSDEffects {
    /// Global Light from image resources 1037/1049.
    static func globalLight(_ file: PSDFile) -> (angle: Double, altitude: Double)? {
        guard let a = file.resource(0x040D), a.count >= 4 else { return nil }
        var c = PSDCursor(a)
        guard let angle = try? c.i32() else { return nil }
        var alt = 30.0
        if let h = file.resource(0x0419), h.count >= 4 { var d = PSDCursor(h); alt = Double((try? d.i32()) ?? 30) }
        return (Double(angle), alt)
    }

    // MARK: - Patterns ('Patt')

    /// The patterns as Photoshop's global 'Patt' block: RGB, 8-bit, uncompressed.
    static func pattBlock(_ patterns: [PatternFill], assets: URL?) -> PSDFile.Block? {
        var b = PSDBytes()
        for p in patterns {
            guard let tile = PatternTiles.tile(p, assets: assets), let planes = grayscale ? grayPlane(tile) : rgbPlanes(tile) else { continue }
            let w = tile.width, h = tile.height
            var one = PSDBytes()
            one.u32(1); one.u32(grayscale ? 1 : 3); one.u16(UInt16(h)); one.u16(UInt16(w))
            one.unicode(p.name, nullTerminated: true)
            let id = Array(patternID(p).utf8.prefix(255))
            one.u8(UInt8(id.count)); one.bytes(id)
            // virtual memory array list
            var vm = PSDBytes()
            vm.u32(0); vm.u32(0); vm.u32(UInt32(h)); vm.u32(UInt32(w))
            vm.u32(UInt32(planes.count))
            for plane in planes {
                var a = PSDBytes()
                a.u32(8); a.u32(0); a.u32(0); a.u32(UInt32(h)); a.u32(UInt32(w)); a.u16(8); a.u8(0); a.bytes(plane)
                vm.u32(1); vm.u32(UInt32(a.data.count)); vm.bytes(a.data)
            }
            vm.u32(0); vm.u32(0)                     // no user mask, no sheet mask
            one.u32(3); one.u32(UInt32(vm.data.count)); one.bytes(vm.data)
            one.align(4)
            b.u32(UInt32(one.data.count)); b.bytes(one.data)
        }
        return b.data.isEmpty ? nil : PSDFile.Block(key: "Patt", data: b.data)
    }

    /// The tile in a Grayscale file: one plane of grey numbers (Gray Gamma 2.2's).
    static func grayPlane(_ cg: CGImage) -> [[UInt8]]? {
        let g = GrayProfile.gamma22
        return rgbPlanes(cg)?.withUnsafeBufferPointer { p in
            [(0..<p[0].count).map { i in
                UInt8((g.numbers(RGB(Double(p[0][i]) / 255, Double(p[1][i]) / 255, Double(p[2][i]) / 255)).r * 255).rounded())
            }]
        }
    }

    /// An opaque-ish tile's R, G, B planes (straight colour).
    static func rgbPlanes(_ cg: CGImage) -> [[UInt8]]? {
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: LayerRaster.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: w * h), count: 3)
        for i in 0..<(w * h) { planes[0][i] = p[i * 4]; planes[1][i] = p[i * 4 + 1]; planes[2][i] = p[i * 4 + 2] }
        return planes
    }

    struct FilePattern { var id: String; var name: String; var image: CGImage }

    /// The patterns in 'Patt' / 'Pat2' / 'Pat3' blocks (RGB and greyscale, raw or RLE).
    static func readPatterns(_ blocks: [PSDFile.Block]) -> [FilePattern] {
        var out: [FilePattern] = []
        for blk in blocks where ["Patt", "Pat2", "Pat3"].contains(blk.key) {
            var c = PSDCursor(blk.data)
            while c.remaining >= 4 {
                guard let len = try? Int(c.u32()), len > 0, len <= c.remaining else { break }
                let start = c.pos
                if let p = try? readPattern(&c) { out.append(p) }
                c.pos = start + len
                // patterns are padded to 4
                let pad = (4 - (len % 4)) % 4
                if c.remaining >= pad { try? c.skip(pad) }
            }
        }
        return out
    }

    static func readPattern(_ c: inout PSDCursor) throws -> FilePattern {
        guard try c.u32() == 1 else { throw PSDError.unsupported("pattern version") }
        let mode = Int(try c.u32())
        let h = Int(try c.u16()), w = Int(try c.u16())
        let name = try c.unicode()
        let n = Int(try c.u8())
        let id = String(decoding: try c.bytes(n), as: UTF8.self)
        if mode == 2 { try c.skip(256 * 3 + 4) }
        guard [1, 3].contains(mode), try c.u32() == 3 else { throw PSDError.unsupported("pattern mode") }
        _ = try c.u32()
        let top = Int(try c.u32()), left = Int(try c.u32()), bottom = Int(try c.u32()), right = Int(try c.u32())
        let pw = right - left, ph = bottom - top
        guard pw > 0, ph > 0, pw <= 300_000, ph <= 300_000, pw * ph < 50_000_000 else { throw PSDError.truncated }
        let count = Int(try c.u32())
        var planes: [[UInt8]] = []
        for _ in 0..<(count + 2) {
            guard c.remaining >= 4 else { break }
            guard try c.u32() != 0 else { continue }
            let len = Int(try c.u32())
            let end = c.pos + len
            guard try c.u32() == 8 else { c.pos = end; continue }
            try c.skip(16)
            _ = try c.u16()
            let comp = try c.u8()
            let body = try c.bytes(end - c.pos)
            if comp == 0 {
                planes.append([UInt8](body.prefix(pw * ph)))
            } else {
                // RLE: row byte counts, then PackBits rows
                var rc = PSDCursor(body)
                var counts: [Int] = []
                for _ in 0..<ph { counts.append(Int(try rc.u16())) }
                var plane: [UInt8] = []
                for k in counts { plane += PackBits.decode(try rc.bytes(k), count: pw) }
                planes.append(plane)
            }
            c.pos = end
        }
        guard let r = planes.first, r.count >= pw * ph else { throw PSDError.truncated }
        let g = mode == 3 && planes.count > 1 ? planes[1] : r, b = mode == 3 && planes.count > 2 ? planes[2] : r
        guard let img = PSDImport.Builder.rgba(pw, ph, r, g, b, nil, space: LayerRaster.srgb) else { throw PSDError.truncated }
        _ = (w, h)
        return FilePattern(id: id, name: name, image: img)
    }
}
