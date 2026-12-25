import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// Layer ▸ Copy CSS and Copy SVG: layers as web code. Colours are sRGB, positions canvas px.
public enum LayerWebCode {
    public enum Kind: String, CaseIterable, Sendable { case css, svg }

    /// Whether the layer has anything to say in web code: an adjustment has no picture of its own.
    public static func canCopy(_ l: DocLayer) -> Bool {
        if case .adjustment = l.content { return false }
        return !l.isGroup || l.children.contains(where: canCopy)
    }

    // MARK: Small parts

    /// At most three decimals, and no more than needed.
    static func n(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r.within(1e9))) : String(format: "%.3f", r).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }
    static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    static func rgb(_ c: RGB, _ a: Double = 1) -> String {
        let t = "\(byte(c.r)), \(byte(c.g)), \(byte(c.b))"
        return a >= 0.9995 ? "rgb(\(t))" : "rgba(\(t), \(n(a)))"
    }
    static func hex(_ c: RGB) -> String { String(format: "#%02x%02x%02x", byte(c.r), byte(c.g), byte(c.b)) }
    static func escaped(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\t" }))          // the others aren't allowed in XML
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The CSS name of a blend mode, for the ones CSS has.
    static func blend(_ m: BlendMode) -> String? {
        switch m {
        case .multiply: "multiply"
        case .screen: "screen"
        case .overlay: "overlay"
        case .darken: "darken"
        case .lighten: "lighten"
        case .colorDodge: "color-dodge"
        case .colorBurn: "color-burn"
        case .hardLight: "hard-light"
        case .softLight: "soft-light"
        case .difference: "difference"
        case .exclusion: "exclusion"
        case .hue: "hue"
        case .saturation: "saturation"
        case .color: "color"
        case .luminosity: "luminosity"
        default: nil
        }
    }

    /// Stops 0…1 with their opacity, in drawing order; more of them where a midpoint bends the blend.
    static func stops(_ g: GradientFill) -> [(at: Double, color: RGB, alpha: Double)] {
        var at = Set(g.stops.map(\.location) + g.opacityStops.map(\.location) + [0, 1])
        if g.midpoints.contains(where: { abs($0 - 0.5) > 1e-6 }) || g.opacityStops.contains(where: { abs($0.midpoint - 0.5) > 1e-6 }) {
            for i in 0...32 { at.insert(Double(i) / 32) }
        }
        let all = at.filter { (0...1).contains($0) }.sorted().map { (at: $0, color: g.color(at: $0), alpha: min(max(g.opacity(at: $0), 0), 1)) }
        return g.reverse ? all.reversed().map { (1 - $0.at, $0.color, $0.alpha) } : all
    }

    static func font(_ r: TextRun) -> (family: String, weight: Int, italic: Bool) {
        let f = CTFontCreateWithName(r.font as CFString, 12, nil), traits = CTFontCopyTraits(f) as NSDictionary
        let w = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        let known: [(Double, Int)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        let weight = known.min { abs($0.0 - w) < abs($1.0 - w) }!.1
        return (CTFontCopyFamilyName(f) as String, r.fauxBold ? max(weight, 700) : weight,
                r.fauxItalic || CTFontGetSymbolicTraits(f).contains(.traitItalic))
    }

    static func shadowOffset(_ d: StyleShadow, _ doc: PhotonDocument) -> CGPoint {
        let a = (d.useGlobalLight ? doc.globalLightAngle : d.angle) * .pi / 180
        return CGPoint(x: -cos(a) * d.distance, y: sin(a) * d.distance)
    }

    // MARK: - CSS

    /// A rule per layer, topmost first; groups give their layers'.
    public static func css(_ ids: [UUID], in doc: PhotonDocument, renderer: DocumentRenderer) -> String {
        let order = DocumentLayerOps.displayOrder(doc), wanted = DocumentLayerOps.withDescendants(ids, in: doc)
        var used = Set<String>()
        return order.enumerated().compactMap { i, id -> String? in
            guard wanted.contains(id), let l = doc.layer(id), !l.isGroup, canCopy(l) else { return nil }
            var name = className(l.name)
            if !used.insert(name).inserted { var k = 2; while !used.insert("\(name)_\(k)").inserted { k += 1 }; name += "_\(k)" }
            let lines = rule(l, name: name, z: order.count - i, in: doc, renderer: renderer)
            return ".\(name) {\n" + lines.map { "  \($0);\n" }.joined() + "}\n"
        }.joined(separator: "\n")
    }

    static func className(_ s: String) -> String {
        let t = String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return t.isEmpty ? "layer" : t.first!.isNumber || t.first == "-" ? "_" + t : t
    }

    static func cssGradient(_ g: GradientFill, opacity: Double = 1) -> String {
        let s = stops(g)
        func list(_ s: [(at: Double, color: RGB, alpha: Double)]) -> String { s.map { "\(rgb($0.color, $0.alpha * opacity)) \(n($0.at * 100))%" }.joined(separator: ", ") }
        // CSS turns clockwise from "up", Photoshop anticlockwise from "right"
        let turn = (90 - g.angle).truncatingRemainder(dividingBy: 360), angle = n(turn < 0 ? turn + 360 : turn) + "deg"
        // scaled about the middle
        func scaled(_ s: [(at: Double, color: RGB, alpha: Double)]) -> [(at: Double, color: RGB, alpha: Double)] {
            s.map { (0.5 + ($0.at - 0.5) * g.scale / 100, $0.color, $0.alpha) }
        }
        switch g.style {
        case .linear: return "linear-gradient(\(angle), \(list(scaled(s))))"
        case .reflected: return "linear-gradient(\(angle), \(list(scaled(mirrored(s)))))"
        case .radial, .diamond: return "radial-gradient(circle, \(list(s.map { ($0.at * g.scale / 100, $0.color, $0.alpha) })))"
        // the first colour points along the angle and the turn goes anticlockwise: the other way round in CSS
        case .angle: return "conic-gradient(from \(angle), \(list(s.reversed().map { (1 - $0.at, $0.color, $0.alpha) })))"
        }
    }

    static func mirrored(_ s: [(at: Double, color: RGB, alpha: Double)]) -> [(at: Double, color: RGB, alpha: Double)] {
        s.reversed().map { (0.5 - $0.at / 2, $0.color, $0.alpha) } + s.filter { $0.at > 0 }.map { (0.5 + $0.at / 2, $0.color, $0.alpha) }
    }

    private static func rule(_ l: DocLayer, name: String, z: Int, in doc: PhotonDocument, renderer: DocumentRenderer) -> [String] {
        var out: [String] = []
        var box = renderer.visibleBounds(of: l, in: doc) ?? doc.canvasRect
        let turn = l.content.placement?.rotation ?? 0
        if let t = l.content.placement, turn != 0, !t.isDistorted {
            // the box before it's turned: CSS turns it about its middle
            let s = DocumentRenderer.contentSize(of: l, in: doc), w = s.width * abs(t.scaleX), h = s.height * abs(t.scaleY)
            box = CGRect(x: CGFloat(t.x) - w / 2, y: CGFloat(t.y) - h / 2, width: w, height: h)
        }
        let styles = l.styles.filter(\.enabled)
        var fill: FillContent.Kind?, text = false
        switch l.content {
        case .shape(let s):
            fill = s.fill?.kind
            let k = min(abs(s.transform.scaleX), abs(s.transform.scaleY))
            switch s.live {
            case .rectangle(_, _, let r)? where r.contains { $0 > 0 }:
                out.append("border-radius: " + (Set(r).count == 1 ? [r[0]] : r).map { n($0 * k) + "px" }.joined(separator: " "))
            case .ellipse?: out.append("border-radius: 50%")
            default: break
            }
            if let st = s.stroke, st.width > 0 {
                out.append("border: \(n(st.width * k))px \(st.dash.isEmpty ? "solid" : "dashed") \(rgb(st.color))")
                if st.alignment == .inside { out.append("box-sizing: border-box") }
            }
        case .fill(let f): fill = f.kind
        case .text(let t):
            text = true
            let r = TypeLayout.baseRun(t), f = font(r), k = abs(t.transform.scaleY), px = r.size * doc.canvas.ppi / 72 * k
            out += ["font-size: \(n(px))px", "font-family: \"\(f.family.replacingOccurrences(of: "\"", with: ""))\""]
            var color = r.color
            for case .colorOverlay(let o) in styles where o.opacity >= 0.9995 && o.blend == .normal { color = o.color }
            out.append("color: \(rgb(color, l.fill))")
            if f.weight != 400 { out.append("font-weight: \(f.weight == 700 ? "bold" : "\(f.weight)")") }
            if f.italic { out.append("font-style: italic") }
            if r.allCaps { out.append("text-transform: uppercase") }
            if r.smallCaps { out.append("font-variant: small-caps") }
            if r.tracking != 0 { out.append("letter-spacing: \(n(r.tracking / 1000))em") }
            let deco = [r.underline ? "underline" : nil, r.strikethrough ? "line-through" : nil].compactMap { $0 }
            if !deco.isEmpty { out.append("text-decoration: " + deco.joined(separator: " ")) }
            out.append("line-height: \(n(r.leading.map { r.size > 0 ? $0 / r.size : 1.2 } ?? 1.2))")
            switch t.paragraphStyle(0).alignment {
            case .left: break
            case .center: out.append("text-align: center")
            case .right: out.append("text-align: right")
            default: out.append("text-align: justify")
            }
            if t.orientation == .vertical { out.append("writing-mode: vertical-rl") }
        default: out.append("background-image: url(\"\(name).png\")")
        }
        if !text {
            // what's painted on top of the fill wins
            for case .gradientOverlay(let o) in styles where fill != nil && o.blend == .normal { fill = .gradient(o.gradient) }
            for case .colorOverlay(let o) in styles where fill != nil && o.blend == .normal && o.opacity >= 0.9995 { fill = .solid(o.color) }
            switch fill {
            case .solid(let c)?: out.append("background-color: \(rgb(c, l.fill))")
            case .gradient(let g)?: out.append("background-image: \(cssGradient(g, opacity: l.fill))")
            case .pattern?: out.append("background-image: url(\"\(name).png\")")
            case nil: break
            }
        }
        if l.opacity < 0.9995 { out.append("opacity: \(n(l.opacity))") }
        if let b = blend(l.blend) { out.append("mix-blend-mode: \(b)") }
        var shadows: [String] = []
        for s in styles {
            switch s {
            case .dropShadow(let d):
                let o = shadowOffset(d, doc), hard = d.size * d.spread / 100
                shadows.append("\(n(o.x))px \(n(o.y))px \(n(d.size - (text ? 0 : hard)))px" + (text ? "" : " \(n(hard))px") + " " + rgb(d.color, d.opacity))
            case .innerShadow(let d) where !text:
                let o = shadowOffset(d, doc), hard = d.size * d.spread / 100
                shadows.append("inset \(n(o.x))px \(n(o.y))px \(n(d.size - hard))px \(n(hard))px " + rgb(d.color, d.opacity))
            case .outerGlow(let g): shadows.append("0px 0px \(n(g.size))px " + (text ? "" : "\(n(g.size * g.spread / 100))px ") + rgb(g.color, g.opacity))
            case .innerGlow(let g) where !text: shadows.append("inset 0px 0px \(n(g.size))px \(n(g.size * g.spread / 100))px " + rgb(g.color, g.opacity))
            case .stroke(let k) where !text && k.fillType == .color:
                shadows.append((k.position == .inside ? "inset " : "") + "0px 0px 0px \(n(k.position == .center ? k.width / 2 : k.width))px " + rgb(k.color, k.opacity))
            default: break
            }
        }
        if !shadows.isEmpty { out.append("\(text ? "text" : "box")-shadow: " + shadows.joined(separator: ", ")) }
        if turn != 0, l.content.placement?.isDistorted == false { out.append("transform: rotate(\(n(turn))deg)") }
        out += ["position: absolute", "left: \(n(box.minX))px", "top: \(n(box.minY))px", "width: \(n(box.width))px", "height: \(n(box.height))px", "z-index: \(z)"]
        return out
    }

    // MARK: - SVG

    /// One SVG drawing of the layers, cropped to them. Shapes and plain type stay vectors and text;
    /// anything SVG has no words for (photos, brush strokes, masks, most effects, clipping masks)
    /// goes in as a picture at its size. nil: none of them shows anything.
    public static func svg(_ ids: [UUID], in doc: PhotonDocument, renderer: DocumentRenderer) -> String? {
        var w = SVGWriter(doc: doc, renderer: renderer)
        let picked = Set(DocumentLayerOps.topmost(ids, in: doc))
        var body = ""
        func walk(_ ls: [DocLayer]) {
            var i = 0
            while i < ls.count {
                // a clipping mask is drawn in one piece when its base is wanted
                var j = i + 1
                while j < ls.count, ls[j].clipped, !ls[i].clipped { j += 1 }
                if picked.contains(ls[i].id) {
                    let run = ls[i..<j].filter { picked.contains($0.id) }
                    body += run.count > 1 ? w.picture(run.map(\.id), name: ls[i].name) : w.layer(ls[i])
                    i = j
                } else {
                    walk(ls[i].children); i += 1
                }
            }
        }
        walk(doc.layers)
        guard !body.isEmpty, let b = w.box?.integral, b.width >= 1, b.height >= 1 else { return nil }
        let defs = w.defs.isEmpty ? "" : "  <defs>\n\(w.defs)  </defs>\n"
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(n(b.width))" height="\(n(b.height))" viewBox="\(n(b.minX)) \(n(b.minY)) \(n(b.width)) \(n(b.height))">
        \(defs)\(body)</svg>

        """
    }
}

private struct SVGWriter {
    let doc: PhotonDocument
    let renderer: DocumentRenderer
    var defs = ""
    var box: CGRect?
    private var count = 0

    init(doc: PhotonDocument, renderer: DocumentRenderer) { self.doc = doc; self.renderer = renderer }

    private func n(_ v: Double) -> String { LayerWebCode.n(v) }
    private mutating func name(_ k: String) -> String { count += 1; return "\(k)\(count)" }
    private mutating func cover(_ r: CGRect) { box = box?.union(r) ?? r }

    /// The attributes every element shares.
    private func common(_ l: DocLayer, opacity: Bool = true) -> String {
        var s = " id=\"\(LayerWebCode.escaped(l.name.replacingOccurrences(of: " ", with: "_")))\""
        if opacity, l.opacity < 0.9995 { s += " opacity=\"\(n(l.opacity))\"" }
        if let b = LayerWebCode.blend(l.blend), !(l.isGroup && passThrough(l)) { s += " style=\"mix-blend-mode:\(b)\"" }
        return s
    }
    private func passThrough(_ l: DocLayer) -> Bool { if case .group(let g) = l.content { g.passThrough } else { false } }

    mutating func layer(_ l: DocLayer) -> String {
        guard l.visible, LayerWebCode.canCopy(l) else { return "" }
        guard l.mask?.enabled != true, l.vectorMask?.enabled != true, l.filters.allSatisfy({ !$0.enabled }), l.blendIf == nil, l.advancedBlending == nil else { return picture([l.id], name: l.name) }
        let styles = l.styles.filter(\.enabled)
        if l.isGroup {
            // an adjustment or a clipping mask inside works on the picture under it
            guard styles.isEmpty, l.children.allSatisfy({ !$0.clipped && LayerWebCode.canCopy($0) }) else { return picture([l.id], name: l.name) }
            let inside = l.children.map { layer($0) }.joined()
            return inside.isEmpty ? "" : "  <g\(common(l))>\n\(inside)  </g>\n"
        }
        var shadow: StyleShadow?, over: RGB?
        for s in styles {
            switch s {
            case .dropShadow(let d) where shadow == nil && d.spread == 0 && d.noise == 0 && d.contour == .linear && (d.blend == .normal || d.blend == .multiply): shadow = d
            case .colorOverlay(let o) where o.opacity >= 0.9995 && o.blend == .normal: over = o.color
            default: return picture([l.id], name: l.name)
            }
        }
        // Fill lowers the layer without its effects
        if l.fill < 0.9995, !styles.isEmpty { return picture([l.id], name: l.name) }
        let element: String?
        switch l.content {
        case .shape(let s): element = shape(s, over: over, alpha: l.fill)
        case .fill(let f):
            element = paint(f.kind, over: over, box: doc.canvasRect, transform: nil).map {
                cover(doc.canvasRect)
                return "<rect width=\"\(doc.canvas.width)\" height=\"\(doc.canvas.height)\" \($0)\(alpha(l.fill))/>"
            }
        case .text(let t): element = text(t, l, over: over)
        default: element = nil
        }
        guard let element else { return picture([l.id], name: l.name) }
        var filter = ""
        if let d = shadow {
            let id = name("shadow"), o = LayerWebCode.shadowOffset(d, doc)
            // room for it, in canvas px, whatever the element's own size
            if let b = renderer.visibleBounds(of: l, in: doc) {
                let r = b.union(b.offsetBy(dx: o.x, dy: o.y).insetBy(dx: -CGFloat(d.size * 1.5), dy: -CGFloat(d.size * 1.5))).insetBy(dx: -2, dy: -2)
                cover(r)
                defs += "    <filter id=\"\(id)\" filterUnits=\"userSpaceOnUse\" x=\"\(n(r.minX))\" y=\"\(n(r.minY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\" color-interpolation-filters=\"sRGB\">\n"
                defs += "      <feDropShadow dx=\"\(n(o.x))\" dy=\"\(n(o.y))\" stdDeviation=\"\(n(d.size / 2))\" flood-color=\"\(LayerWebCode.hex(d.color))\" flood-opacity=\"\(n(d.opacity))\"/>\n    </filter>\n"
                filter = " filter=\"url(#\(id))\""
            }
        }
        return "  <g\(common(l))\(filter)>\(element)</g>\n"
    }

    private func alpha(_ a: Double) -> String { a < 0.9995 ? " fill-opacity=\"\(n(a))\"" : "" }
    private func matrix(_ m: CGAffineTransform) -> String { "matrix(\([m.a, m.b, m.c, m.d, m.tx, m.ty].map { n5($0) }.joined(separator: " ")))" }
    private func n5(_ v: CGFloat) -> String { abs(v - v.rounded()) < 1e-6 ? String(Int(Double(v.rounded()).within(1e9))) : String(format: "%.5f", Double(v)) }

    /// `fill="…"`, with the gradient it needs. `box` is what a gradient spans; `transform` takes it to the canvas.
    private mutating func paint(_ k: FillContent.Kind, over: RGB?, box: CGRect, transform: CGAffineTransform?) -> String? {
        if let over { return "fill=\"\(LayerWebCode.hex(over))\"" }
        switch k {
        case .solid(let c): return "fill=\"\(LayerWebCode.hex(c))\""
        case .pattern: return nil
        case .gradient(let g):
            guard g.style != .angle, g.style != .diamond else { return nil }                  // SVG has neither
            let a = g.angle * .pi / 180
            let half = max((abs(box.width * cos(a)) + abs(box.height * sin(a))) / 2 * CGFloat(g.scale / 100), 1e-3)
            let id = name("gradient"), s = LayerWebCode.stops(g), at = transform.map { " gradientTransform=\"\(matrix($0))\"" } ?? ""
            let list = (g.style == .reflected ? LayerWebCode.mirrored(s) : s).map {
                "      <stop offset=\"\(n($0.at))\" stop-color=\"\(LayerWebCode.hex($0.color))\"" + ($0.alpha < 0.9995 ? " stop-opacity=\"\(n($0.alpha))\"" : "") + "/>\n"
            }.joined()
            if g.style == .radial {
                defs += "    <radialGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(n(box.midX))\" cy=\"\(n(box.midY))\" r=\"\(n(half))\"\(at)>\n\(list)    </radialGradient>\n"
            } else {
                let dx = cos(a) * half, dy = -sin(a) * half
                defs += "    <linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(n(box.midX - dx))\" y1=\"\(n(box.midY - dy))\" x2=\"\(n(box.midX + dx))\" y2=\"\(n(box.midY + dy))\"\(at)>\n\(list)    </linearGradient>\n"
            }
            return "fill=\"url(#\(id))\""
        }
    }

    // MARK: Shapes

    private func path(_ p: CGPath) -> String {
        var d = ""
        var at = CGPoint.zero
        func put(_ k: String, _ ps: CGPoint...) { d += (d.isEmpty ? "" : " ") + k + ps.map { "\(n($0.x)) \(n($0.y))" }.joined(separator: " "); at = ps.last ?? at }
        p.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: put("M", q[0])
            case .addLineToPoint: put("L", q[0])
            case .addQuadCurveToPoint: put("Q", q[0], q[1])
            case .addCurveToPoint:
                // handles on their anchors make a straight side
                if hypot(q[0].x - at.x, q[0].y - at.y) < 1e-6, hypot(q[1].x - q[2].x, q[1].y - q[2].y) < 1e-6 { put("L", q[2]) } else { put("C", q[0], q[1], q[2]) }
            case .closeSubpath: d += " Z"
            @unknown default: break
            }
        }
        return d
    }

    private mutating func shape(_ s: ShapeContent, over: RGB?, alpha a: Double) -> String? {
        guard s.arrows == nil, !s.path.isEmpty, a >= 0.9995 || s.stroke == nil else { return nil }
        let p = ShapeGeometry.canvasPath(s), line = p.subpaths.count == 1 && !p.evenOdd ? p.cgPath : p.outline
        let d = path(line)
        guard !d.isEmpty else { return nil }
        var fill = "fill=\"none\""
        if let f = s.fill {
            guard !(f.kind.isGradient && s.transform.isDistorted), let v = paint(f.kind, over: over, box: s.path.bounds, transform: ShapeGeometry.toCanvas(s)) else { return nil }
            fill = v
        }
        cover(line.boundingBoxOfPath)
        guard let st = s.stroke, st.width > 0 else { return "<path d=\"\(d)\" \(fill)\(alpha(a))/>" }
        // a line gets the scale its shape has: an uneven one makes an uneven line, which SVG can't say here
        guard abs(abs(s.transform.scaleX) - abs(s.transform.scaleY)) < 1e-6, !s.transform.isDistorted else { return nil }
        let w = st.width * abs(s.transform.scaleX), color = LayerWebCode.hex(over ?? st.color)
        let reach = CGFloat(w * (st.join ?? .miter == .miter ? 4 : 1))
        if st.alignment != .inside { cover(line.boundingBoxOfPath.insetBy(dx: -reach, dy: -reach).intersection(line.copy(strokingWithWidth: CGFloat(w * (st.alignment == .center ? 1 : 2)), lineCap: .square, lineJoin: .miter, miterLimit: 10).boundingBoxOfPath)) }
        var look = "stroke=\"\(color)\" stroke-width=\"\(n(st.alignment == .center ? w : w * 2))\""
        if let c = st.cap, c != .butt { look += " stroke-linecap=\"\(c.rawValue)\"" }
        look += (st.join ?? .miter) == .miter ? " stroke-miterlimit=\"10\"" : " stroke-linejoin=\"\(st.join!.rawValue)\""
        if !st.dash.isEmpty { look += " stroke-dasharray=\"\(st.dash.map { n($0 * w) }.joined(separator: " "))\"" }
        switch st.alignment {
        case .center: return "<path d=\"\(d)\" \(fill) \(look)/>"
        case .inside:
            let id = name("inside")
            defs += "    <clipPath id=\"\(id)\"><path d=\"\(d)\"/></clipPath>\n"
            return "<path d=\"\(d)\" \(fill)/><path d=\"\(d)\" fill=\"none\" \(look) clip-path=\"url(#\(id))\"/>"
        case .outside:
            let id = name("outside"), r = line.boundingBoxOfPath.insetBy(dx: -reach - 2, dy: -reach - 2)
            let area = "x=\"\(n(r.minX))\" y=\"\(n(r.minY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\""
            defs += "    <mask id=\"\(id)\" maskUnits=\"userSpaceOnUse\" \(area)><rect \(area) fill=\"#fff\"/><path d=\"\(d)\" fill=\"#000\"/></mask>\n"
            return "<path d=\"\(d)\" \(fill)/><path d=\"\(d)\" fill=\"none\" \(look) mask=\"url(#\(id))\"/>"
        }
    }

    // MARK: Type

    /// Plain type stays text; type that's bent, vertical, justified or stretched is drawn as outlines
    /// when it has one colour.
    private mutating func text(_ t: TextContent, _ l: DocLayer, over: RGB?) -> String? {
        let runs = t.runs.filter { !$0.text.isEmpty }
        guard !runs.isEmpty, t.warp == nil, !t.transform.isDistorted, t.transform.warp == nil else { return nil }
        let lay = TypeLayout.cached(t, ppi: doc.canvas.ppi), place = t.transform.affine(content: lay.size), k = doc.canvas.ppi / 72
        cover(lay.rasterRect.applying(place))
        let plain = !lay.vertical && !t.isOnPath && !t.isInShape && t.paragraphStyles.allSatisfy { [.left, .center, .right].contains($0.alignment) }
            && runs.allSatisfy { $0.horizontalScale == 100 && $0.verticalScale == 100 && !$0.fauxItalic && !$0.fauxBold && $0.alternate == nil && $0.axes?.isEmpty != false && $0.baselineShift == 0 }
        guard plain else {
            guard Set(runs.map { LayerWebCode.hex($0.color) }).count == 1 || over != nil, runs.allSatisfy({ !$0.underline && !$0.strikethrough && !$0.fauxBold }) else { return nil }
            return "<path d=\"\(path(lay.outline().applying(place).cgPath))\" fill=\"\(LayerWebCode.hex(over ?? runs[0].color))\"\(alpha(l.fill))/>"
        }
        let source = t.plainText as NSString
        var spans = ""
        for line in lay.lines where line.visible {
            var first = true
            for i in line.pieces {
                let piece = lay.pieces[i]
                var start = 0
                for r in t.runs {
                    let len = (r.text as NSString).length, part = NSIntersectionRange(NSRange(location: start, length: len), piece.range)
                    start += len
                    guard part.length > 0 else { continue }
                    let f = LayerWebCode.font(r)
                    var s = source.substring(with: part).replacingOccurrences(of: "\u{2028}", with: "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                    if r.allCaps { s = s.uppercased() }
                    guard !s.isEmpty else { continue }
                    spans += "<tspan" + (first ? " x=\"\(n(piece.origin.x))\" y=\"\(n(piece.origin.y))\"" : "")
                    spans += " font-family=\"\(LayerWebCode.escaped(f.family))\" font-size=\"\(n(r.size * k))\" fill=\"\(LayerWebCode.hex(over ?? r.color))\""
                    if f.weight != 400 { spans += " font-weight=\"\(f.weight)\"" }
                    if f.italic { spans += " font-style=\"italic\"" }
                    if r.smallCaps { spans += " font-variant=\"small-caps\"" }
                    if r.tracking != 0 { spans += " letter-spacing=\"\(n(r.tracking / 1000 * r.size * k))\"" }
                    let deco = [r.underline ? "underline" : nil, r.strikethrough ? "line-through" : nil].compactMap { $0 }
                    if !deco.isEmpty { spans += " text-decoration=\"\(deco.joined(separator: " "))\"" }
                    spans += ">\(LayerWebCode.escaped(s))</tspan>"
                    first = false
                }
            }
        }
        return spans.isEmpty ? nil : "<text xml:space=\"preserve\" transform=\"\(matrix(place))\"\(alpha(l.fill))>\(spans)</text>"
    }

    // MARK: Pictures

    /// The layers as they look together, on transparency, cut to what shows.
    mutating func picture(_ ids: [UUID], name title: String) -> String {
        let img = renderer.render(doc, layers: Set(ids), scale: 1).cropped(to: doc.canvasRect)
        guard let cg = renderer.cgImage(img, colorSpace: .sRGB), let r = LayerRaster.visibleRect(cg)?.integral, let cut = cg.cropping(to: r) else { return "" }
        cover(r)
        var s = "  <image id=\"\(LayerWebCode.escaped(title.replacingOccurrences(of: " ", with: "_")))\" x=\"\(n(r.minX))\" y=\"\(n(r.minY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\""
        if ids.count == 1, let l = doc.layer(ids[0]), let b = LayerWebCode.blend(l.blend) { s += " style=\"mix-blend-mode:\(b)\"" }
        return s + " href=\"data:image/png;base64,\(CloudEngine.png(cut).base64EncodedString())\"/>\n"
    }
}
