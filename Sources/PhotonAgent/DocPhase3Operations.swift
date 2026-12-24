import CoreGraphics
import CoreText
import Foundation
import PhotonCore

/// Phase 3 agent operations: text and shape layers (doc add-layer --text / --shape, doc set
/// text.* / shape.*), painting on pixel layers (doc paint) and Skew / Distort / Perspective
/// (doc transform). All coordinates are canvas px.
extension DocOperations {

    // MARK: Small parsers

    /// "x,y" or "x,y,w,h" (any count) as numbers.
    static func numberList(_ s: String, _ what: String, count: Int? = nil) throws -> [Double] {
        let n = s.split(whereSeparator: { $0 == "," || $0 == " " }).map { String($0) }
        let v = try n.map { p -> Double in
            guard let d = Double(p), d.isFinite, abs(d) <= 1e9 else { throw AgentError.badArgument("\(what): “\(p)” is not a number.") }
            return d
        }
        if let count, v.count != count { throw AgentError.badArgument("\(what) needs \(count) numbers, got \(v.count).") }
        return v
    }

    /// A PostScript or full font name that this Mac has, as its PostScript name.
    static func fontName(_ s: String) throws -> String {
        let f = CTFontCreateWithName(s as CFString, 12, nil)
        let ps = CTFontCopyPostScriptName(f) as String
        let full = CTFontCopyFullName(f) as String, family = CTFontCopyFamilyName(f) as String
        guard [ps, full, family].contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else {
            throw AgentError.badArgument("No font “\(s)” on this Mac (it would fall back to \(ps)). Use a PostScript name such as HelveticaNeue-Bold, Georgia or Menlo-Regular.")
        }
        return ps
    }

    static let alignmentHelp = "left, center, right, justify (last line left), justifyCenter, justifyRight or justifyAll"

    /// Photoshop's paragraph alignments by name.
    static func alignment(_ s: String) throws -> TextAlignment {
        switch s.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") {
        case "left": return .left
        case "center", "centre": return .center
        case "right": return .right
        case "justify", "justified", "justifyleft", "justifylast": return .justify
        case "justifycenter", "justifycentre": return .justifyCenter
        case "justifyright": return .justifyRight
        case "justifyall": return .justifyAll
        default: throw AgentError.badArgument("align is \(alignmentHelp).")
        }
    }

    static let paragraphKeysHelp = "align, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter (pt) and hyphenate"

    /// One Paragraph panel setting by key; false if `key` isn't one.
    static func setParagraph(_ p: inout ParagraphStyle, key: String, value v: JSON, rawKey: String) throws -> Bool {
        func num() throws -> Double {
            guard let n = v.number ?? v.string.flatMap(Double.init), n.isFinite, abs(n) <= 1296 else {
                throw AgentError.badArgument("\(rawKey) must be a number of points (−1296…1296).")
            }
            return n
        }
        switch key {
        case "align", "alignment":
            guard let s = v.string else { throw AgentError.badArgument("\(rawKey) is \(alignmentHelp).") }
            p.alignment = try alignment(s)
        case "indentLeft": p.indentLeft = try num()
        case "indentRight": p.indentRight = try num()
        case "indentFirst": p.indentFirst = try num()
        case "spaceBefore": p.spaceBefore = try num()
        case "spaceAfter": p.spaceAfter = try num()
        case "hyphenate":
            guard let b = v.bool ?? v.string.flatMap({ ["true": true, "false": false, "1": true, "0": false][$0.lowercased()] }) else {
                throw AgentError.badArgument("\(rawKey) is true or false.")
            }
            p.hyphenate = b
        default: return false
        }
        return true
    }

    /// doc info's view of a paragraph's settings.
    static func describe(_ p: ParagraphStyle, text: String) -> JSON {
        ["text": .string(text), "align": .string(p.alignment.rawValue), "indentLeft": r2(p.indentLeft), "indentRight": r2(p.indentRight),
         "indentFirst": r2(p.indentFirst), "spaceBefore": r2(p.spaceBefore), "spaceAfter": r2(p.spaceAfter), "hyphenate": .bool(p.hyphenate)]
    }

    /// "#rrggbb,width[,inside|center|outside]" or none.
    static func stroke(_ s: String) throws -> ShapeStroke? {
        if ["none", "off", "false"].contains(s.lowercased()) { return nil }
        let p = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = p.first else { throw AgentError.badArgument("stroke is #rrggbb,width[,inside|center|outside] or none.") }
        var k = ShapeStroke()
        k.color = try color(first)
        if p.count > 1 {
            guard let w = Double(p[1]), w >= 0, w.isFinite else { throw AgentError.badArgument("stroke width “\(p[1])” must be a number of px.") }
            k.width = w
        }
        if p.count > 2 {
            switch p[2].lowercased() {
            case "inside": k.alignment = .inside
            case "center", "centre": k.alignment = .center
            case "outside": k.alignment = .outside
            default: throw AgentError.badArgument("stroke alignment is inside, center or outside.")
            }
        }
        return k
    }

    /// "#rrggbb" or none.
    static func shapeFill(_ s: String) throws -> FillContent? {
        ["none", "off", "false", "transparent"].contains(s.lowercased()) ? nil : FillContent(.solid(try color(s)))
    }

    // MARK: Text layers

    static func textLayer(_ a: Arguments, in doc: PhotonDocument) throws -> DocLayer {
        let content = try a.string("text")
        guard !content.isEmpty else { throw AgentError.badArgument("text needs some characters.") }
        var run = TextRun(content)
        if let f = try a.optString("font") { run.font = try fontName(f) }
        if let s = try a.optDouble("size") {
            guard s > 0, s <= 5000 else { throw AgentError.badArgument("size is in points, above 0.") }
            run.size = s
        }
        if let c = try a.optString("color") { run.color = try color(c) }
        var t = TextContent(runs: [run], transform: .centred(in: doc.canvas))
        if let al = try a.optString("align") {
            // one alignment for all, or one per paragraph (the last repeats)
            let each = try al.split(separator: ",").map { try alignment($0.trimmingCharacters(in: .whitespaces)) }
            guard !each.isEmpty else { throw AgentError.badArgument("align is \(alignmentHelp), or one per paragraph: left,center,right.") }
            t = t.paragraphsStyled { _ in }
            for i in t.paragraphs.indices { t.paragraphs[i].alignment = each[min(i, each.count - 1)] }
        }
        if let box = try a.optString("box") {
            let n = try numberList(box, "box", count: 4)
            guard n[2] > 0, n[3] > 0 else { throw AgentError.badArgument("box width and height must be above 0.") }
            t.boxWidth = n[2]; t.boxHeight = n[3]
            t.transform = LayerTransform(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2)
            if a.has("at") { throw AgentError.badArgument("Give at (point text) or box (paragraph text), not both.") }
        }
        var l = DocLayer(.text(t))
        l.name = doc.uniqueName(l.content.defaultName)
        if let at = try a.optString("at") {
            let n = try numberList(at, "at", count: 2)
            // the text's top-left corner
            let size = DocumentRenderer.contentSize(of: l, in: doc)
            t.transform = LayerTransform(x: n[0] + Double(size.width) / 2, y: n[1] + Double(size.height) / 2)
            l.content = .text(t)
        }
        return l
    }

    /// doc set text.content / size / font / color / tracking / leading / align. Point text keeps
    /// its aligned edge where it was (left text grows to the right…).
    static func setText(_ l: inout DocLayer, key: String, value v: JSON, rawKey: String, in doc: PhotonDocument) throws {
        guard case .text(var t) = l.content else { throw AgentError.badArgument("text.* is for text layers; “\(l.name)” is a \(l.kindLabel).") }
        let oldName = l.content.defaultName
        let before = DocumentRenderer.contentSize(of: l, in: doc)
        let oldContent = t
        func str() -> String { v.string ?? (v.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? v.serialized()) }
        func num() throws -> Double {
            guard let n = v.number ?? v.string.flatMap(Double.init), n.isFinite else { throw AgentError.badArgument("\(rawKey) must be a number.") }
            return n
        }
        func eachRun(_ f: (inout TextRun) throws -> Void) rethrows { for i in t.runs.indices { try f(&t.runs[i]) } }
        switch key {
        case "content", "text":
            let s = str()
            guard !s.isEmpty else { throw AgentError.badArgument("text.content can't be empty (delete the layer instead).") }
            var run = t.runs.first ?? TextRun(s)
            run.text = s
            t.runs = [run]
        case "size":
            let n = try num()
            guard n > 0, n <= 5000 else { throw AgentError.badArgument("text.size is in points, above 0.") }
            eachRun { $0.size = n }
        case "font":
            let f = try fontName(str())
            eachRun { $0.font = f }
        case "color", "colour":
            let c = try color(str())
            eachRun { $0.color = c }
        case "tracking":
            let n = try num()
            eachRun { $0.tracking = n }
        case "leading":
            if ["auto", "none"].contains(str().lowercased()) { eachRun { $0.leading = nil } } else {
                let n = try num()
                eachRun { $0.leading = n }
            }
        case "align", "alignment", "indentLeft", "indentRight", "indentFirst", "spaceBefore", "spaceAfter", "hyphenate":
            // every paragraph (checked once, then applied to each)
            var p = t.paragraphStyle(0)
            _ = try setParagraph(&p, key: key, value: v, rawKey: rawKey)
            t = t.paragraphsStyled { _ = try? setParagraph(&$0, key: key, value: v, rawKey: rawKey) }
        case let k where k.hasPrefix("paragraph.") || k.hasPrefix("paragraphs."):
            // text.paragraph.<n>.<key>: one paragraph, 1 = the first
            let p = k.split(separator: ".").map(String.init)
            let count = t.paragraphCount
            guard p.count == 3, let n = Int(p[1]) else {
                throw AgentError.badArgument("Write text.paragraph.<n>.<key>=…, n from 1 (the first paragraph) to \(count); keys: \(paragraphKeysHelp).")
            }
            guard (1...count).contains(n) else {
                throw AgentError.badArgument("\(rawKey): the text has \(count) paragraph\(count == 1 ? "" : "s") (a return starts a new one).")
            }
            var st = t.paragraphStyle(n - 1)
            guard try setParagraph(&st, key: p[2], value: v, rawKey: rawKey) else {
                throw AgentError.badArgument("Unknown paragraph key “\(p[2])”: \(paragraphKeysHelp).")
            }
            t = t.paragraphsStyled((n - 1)...(n - 1)) { $0 = st }
        case "warp":   // Warp Text (DocWarpTools)
            do { t.warp = try DocWarpTools.parse(str()) } catch let e as DocWarpTools.BadWarp { throw AgentError.badArgument(e.description) }
        default:
            if try DocTypeTools.set(&t, key: key, value: v, rawKey: rawKey) { break }
            throw AgentError.badArgument("Text keys are text.content, the character settings (\(DocTypeTools.characterHelp)), text.orientation, text.antiAlias, text.warp (arc,50 · none), the paragraph settings for every paragraph (text.\(paragraphKeysHelp.replacingOccurrences(of: ", ", with: ", text.").replacingOccurrences(of: " and ", with: " and text."))) and text.paragraph.<n>.<key> for one paragraph (n from 1).")
        }
        l.content = .text(t)
        if l.name == oldName { l.name = l.content.defaultName }   // Photoshop names text layers after their text
        // point text: keep its anchor (where its paragraphs line up: the left edge of left text…)
        // and its top in place as it grows or shrinks
        if t.boxWidth == nil {
            let after = DocumentRenderer.contentSize(of: l, in: doc)
            func fromCentre(_ c: TextContent, _ w: CGFloat) -> Double {
                let lay = TypeLayout.cached(c, ppi: doc.canvas.ppi)
                return Double((lay.anchor.x / max(lay.size.width, 1) - 0.5) * w)
            }
            let dx = fromCentre(oldContent, before.width) - fromCentre(t, after.width), dy = Double(after.height - before.height) / 2
            let d = CGPoint(x: dx, y: dy).applying(t.transform.linear)
            t.transform.x += Double(d.x); t.transform.y += Double(d.y)
            l.content = .text(t)
        }
    }

    // MARK: Shape layers

    /// A live shape from "rect|ellipse|polygon|line:x,y,w,h" (canvas px).
    static func shapeLayer(_ a: Arguments, in doc: PhotonDocument) throws -> DocLayer {
        let spec = try a.string("shape")
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw AgentError.badArgument("shape is rect|ellipse|triangle|polygon|line:x,y,w,h (canvas px).") }
        let n = try numberList(parts[1], "shape", count: 4)
        let r = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        let radius = try a.optDouble("radius") ?? 0
        var fill: FillContent? = FillContent(.solid(.black))
        if let f = try a.optString("fill") { fill = try shapeFill(f) }
        let stroke = try a.optString("stroke").map { try Self.stroke($0) } ?? nil
        var canvasPath: VectorPath
        var live: LiveShape
        var rotation = 0.0
        switch parts[0].lowercased() {
        case "rect", "rectangle":
            guard r.width > 0, r.height > 0 else { throw AgentError.badArgument("A rectangle needs a width and height above 0.") }
            canvasPath = .rectangle(r, radii: Array(repeating: radius, count: 4))
            live = .rectangle(width: n[2], height: n[3], radii: Array(repeating: radius, count: 4))
        case "ellipse", "circle":
            guard r.width > 0, r.height > 0 else { throw AgentError.badArgument("An ellipse needs a width and height above 0.") }
            canvasPath = .ellipse(in: r)
            live = .ellipse(width: n[2], height: n[3])
        case "polygon":
            guard r.width > 0, r.height > 0 else { throw AgentError.badArgument("A polygon needs a width and height above 0.") }
            let sides = try a.optInt("sides") ?? 5
            guard (3...100).contains(sides) else { throw AgentError.badArgument("sides is 3 to 100.") }
            // a regular polygon in the box, a point at the top (Photoshop's), stretched to fill it
            let pts = (0..<sides).map { i -> CGPoint in
                let ang = -Double.pi / 2 + Double(i) * 2 * .pi / Double(sides)
                return CGPoint(x: r.midX + r.width / 2 * cos(ang), y: r.midY + r.height / 2 * sin(ang))
            }
            canvasPath = .polygon(pts)
            live = .polygon(radius: Double(min(r.width, r.height)) / 2, sides: sides, starRatio: 1, cornerRadius: radius)
        case "line":
            // from (x, y) to (x + w, y + h); weight from --weight (default 2 px)
            let len = hypot(n[2], n[3])
            guard len > 0 else { throw AgentError.badArgument("A line needs a length.") }
            let weight = try a.optDouble("weight") ?? 2
            guard weight > 0 else { throw AgentError.badArgument("weight must be above 0.") }
            rotation = atan2(n[3], n[2]) * 180 / .pi
            let c = CGPoint(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2)
            canvasPath = .rectangle(CGRect(x: Double(c.x) - len / 2, y: Double(c.y) - weight / 2, width: len, height: weight))
            live = .line(length: len, weight: weight)
        case "triangle":                                                    // track 3: Photoshop 2021's Triangle
            guard r.width > 0, r.height > 0 else { throw AgentError.badArgument("A triangle needs a width and height above 0.") }
            live = .triangle(width: n[2], height: n[3], cornerRadius: radius)
            canvasPath = ShapeGeometry.rawPath(live).applying(CGAffineTransform(translationX: r.midX, y: r.midY))
        default:
            throw AgentError.badArgument("Unknown shape “\(parts[0])”: use rect, ellipse, triangle, polygon or line (doc custom-shape for custom shapes).")
        }
        if a.has("sides"), !parts[0].lowercased().hasPrefix("polygon") { throw AgentError.badArgument("sides goes with polygon.") }
        if fill == nil && stroke == nil { throw AgentError.badArgument("A shape with no fill and no stroke can't be seen; give --fill or --stroke.") }
        // content px: the path's own bounds at (0, 0), placed by its centre (and turned, for a line)
        let b = canvasPath.bounds
        let path = canvasPath.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
        // (a line was laid out unturned about its centre; the placement turns it)
        let t = LayerTransform(x: Double(b.midX), y: Double(b.midY), rotation: rotation)
        var l = DocLayer(.shape(ShapeContent(path: path, live: live, fill: fill, stroke: stroke, transform: t)))
        l.name = doc.uniqueName(parts[0].lowercased() == "line" ? "Line" : parts[0].lowercased().hasPrefix("ell") || parts[0] == "circle" ? "Ellipse"
                                : parts[0].lowercased() == "polygon" ? "Polygon" : parts[0].lowercased() == "triangle" ? "Triangle" : "Rectangle")
        return l
    }

    /// doc set shape.fill / shape.stroke / shape.radius.
    static func setShape(_ l: inout DocLayer, key: String, value v: JSON, rawKey: String) throws {
        guard case .shape(var sh) = l.content else { throw AgentError.badArgument("shape.* is for shape layers; “\(l.name)” is a \(l.kindLabel).") }
        let s = v.string ?? v.serialized()
        switch key {
        case "fill": sh.fill = try shapeFill(s)
        case "stroke": sh.stroke = try stroke(s)
        case "radius":
            guard let r = v.number ?? Double(s), r >= 0 else { throw AgentError.badArgument("shape.radius is px, 0 or more.") }
            guard case .rectangle(let w, let h, _) = sh.live else { throw AgentError.badArgument("shape.radius is for live rectangles.") }
            sh.live = .rectangle(width: w, height: h, radii: Array(repeating: r, count: 4))
            sh.path = .rectangle(CGRect(x: 0, y: 0, width: w, height: h), radii: Array(repeating: r, count: 4))
        default:
            throw AgentError.badArgument("Shape keys are shape.fill (#rrggbb or none), shape.stroke (#rrggbb,width[,inside|center|outside] or none) and shape.radius (rectangles).")
        }
        if sh.fill == nil && sh.stroke == nil { throw AgentError.badArgument("That would leave the shape with no fill and no stroke.") }
        l.content = .shape(sh)
    }

    // MARK: doc paint

    static func paint(_ a: Arguments) async throws -> ToolOutput {
        var d = try open(a)
        let alpha = try DocChannelTools.target(try a.string("layer"), in: &d), channels = try DocChannelTools.colors(a, in: d)
        if alpha != nil, channels != nil { throw AgentError.badArgument("“channels” is for a layer's colour channels, not an alpha channel.") }
        var l = try alpha == nil ? resolve(d.doc, try a.string("layer")) : DocChannelTools.standIn(in: d.doc)
        if l.isPlainBackground {                                     // a new document's Background is pixels, as in Photoshop
            DocumentLayerOps.paintableBackground(l.id, in: &d.doc)
            l = d.doc.layer(l.id) ?? l
        }
        guard case .paint = l.content else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel); paint goes on a pixel layer (doc add-layer <doc> --paint).")
        }
        if let why = PaintOps.refusal(l, tool: "paint") { throw AgentError.badArgument(why) }
        let locked = l.locks.transparency
        let action = try a.string("action").lowercased()
        let words = try a.strings("data")
        func shade(_ c: RGB) -> RGB { channels?.paintColor(c, in: d.doc.canvas.colorSpace) ?? c }                    // one channel takes a colour's grey
        let c = shade(try a.optString("color").map(color) ?? .black)
        let bg = shade(try a.optString("background").map(color) ?? .white)
        let space = DocumentMaskSpace(layer: l, in: d.doc, linked: true)
        if let s = try a.optDouble("spacing") { try Operations.checkRange("spacing", s, 0.01...1000) }
        var o: [String: JSON] = [:]
        var notes: [String] = []
        func unit(_ k: String, _ def: Double) throws -> Double {
            var v = try a.optDouble(k) ?? def
            if v > 1 { v /= 100 }
            try Operations.checkRange(k, v, 0...1)
            return v
        }
        var item: PaintItem
        switch action {
        case "stroke", "brush", "line", "erase":
            let n = try numberList(words.joined(separator: ","), "stroke points")
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("stroke takes x,y pairs in canvas px: x1,y1,x2,y2,…") }
            let pts = stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
            var eraserMode: PaintOps.EraserMode?
            if let m = try a.optString("eraser_mode") {
                guard let e = PaintOps.EraserMode(rawValue: m.lowercased()) else {
                    throw AgentError.badArgument("eraser_mode is brush, pencil or block.")
                }
                eraserMode = e
            }
            let eraseFlag = try a.bool("erase"), pencilFlag = try a.bool("pencil")
            let erase = action == "erase" || eraseFlag || eraserMode != nil
            let block = erase && eraserMode == .block
            let pencil = pencilFlag || (erase && eraserMode == .pencil)
            let held = try BrushTools.held(a, size: 20)
            if block, held != nil { throw AgentError.badArgument("The Block eraser is a square: it takes no brush.") }
            let size = try held?.tip.diameter ?? a.optDouble("size") ?? (block ? PaintOps.EraserMode.blockScreenSize : 20)
            guard size > 0, size <= 5000 else { throw AgentError.badArgument("size is the brush diameter in px, above 0.") }
            let hard = try held?.tip.hardness ?? unit("hardness", 1), opacity = try unit("opacity", 1), flow = try unit("flow", 1)
            var mode = BlendMode.normal, behind = false
            if let m = try a.optString("mode") {
                if m.lowercased() == "behind" { behind = true } else {
                    guard let b = BlendMode.parse(m) else {
                        throw AgentError.badArgument("Unknown brush mode “\(m)”. Use behind or a blend mode (doc blend-modes lists them).")
                    }
                    mode = try DocOperations.has(b, in: d.doc)
                }
            }
            if behind, alpha != nil || channels != nil { throw AgentError.badArgument("Behind isn't available on a channel: it has no transparent pixels.") }
            if behind, locked {
                throw AgentError.badArgument("Behind isn't available: “\(l.name)” has its transparent pixels locked (doc set \(l.name) locks.transparency=false).")
            }
            // pen pressure: one value per point, or two for a ramp from the first point to the last
            var pressures: [Double]?
            if let ps = try a.optString("pressure") {
                var v = try numberList(ps, "pressure")
                if v.count == 2, pts.count != 2 {
                    let (p0, p1) = (v[0], v[1])
                    v = pts.indices.map { i in p0 + (p1 - p0) * Double(i) / Double(max(pts.count - 1, 1)) }
                }
                guard v.count == pts.count, v.allSatisfy({ (0...1).contains($0) }) else {
                    throw AgentError.badArgument("pressure is 0–1 per point (\(pts.count) values) or start,end for a ramp.")
                }
                pressures = v
            }
            var controls = PenPressure.size
            if let pc = try a.optString("pressure_controls") {
                guard let p = PenPressure(parsing: pc) else { throw AgentError.badArgument("pressure_controls is any of size, opacity, flow (comma-separated), or none.") }
                controls = p
            }
            if block, pressures != nil { notes.append("The Block eraser has no pressure; pressure was ignored.") }
            var s = PaintOps.stroke(pts, pressures: block ? nil : pressures, layer: l, in: d.doc, color: erase ? bg : c,
                                    diameter: size, hardness: hard, opacity: opacity, flow: pencil ? 1 : flow,
                                    spacing: try held?.tip.spacing ?? a.optDouble("spacing").map { $0 > 10 ? $0 / 100 : $0 }, aliased: pencil, erase: erase,
                                    clip: nil, mode: mode, behind: behind, preserveAlpha: erase && channels != nil ? true : nil, square: block, pressure: controls)
            if let mark = try BrushTools.mark(held, pencil ? .pencil : erase ? .tone : .brush, a, background: bg, in: d) {
                BrushTools.dress(&s.stroke, mark, try BrushTools.pen(a, points: pts.count))
                o["brush"] = .string(BrushWords.describe(mark.settings))
            }
            if erase, locked { notes.append("“\(l.name)” has its transparent pixels locked: the eraser painted the background colour \(hex(bg)) where the layer has pixels, as Photoshop does.") }
            if erase { o["eraserMode"] = .string((eraserMode ?? .brush).rawValue) }
            if let pr = s.pressures { o["pressure"] = ["points": .number(Double(pr.count)), "controls": .array(s.pressureControls.names.map { .string($0) })] }
            item = .stroke(s)
        case "gradient":
            let n = try numberList(words.joined(separator: ","), "gradient")
            guard n.count == 4 else { throw AgentError.badArgument("gradient takes x1,y1,x2,y2 (canvas px): from color to background.") }
            var style = GradientStyle.linear
            if let st = try a.optString("style") {
                guard let v = GradientStyle(rawValue: st.lowercased()) else {
                    throw AgentError.badArgument("style is \(GradientStyle.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                style = v
            }
            var choice = GradientChoice.foregroundToBackground
            if let n = try a.optString("preset") {
                guard let p = GradientChoice.named(n) else { throw AgentError.badArgument("There's no gradient “\(n)” (doc library gradient list names them).") }
                choice = p
                o["preset"] = .string(p.name)
                if case .fixed = p, a.has("color") || a.has("background") { notes.append("“\(p.name)” has its own colors; color and background were ignored.") }
            }
            var g = choice.painted(foreground: c, background: bg, style: style, reverse: try a.bool("reverse"),
                                   transparency: try a.has("transparency") ? a.bool("transparency") : true, in: d.doc.canvas.colorSpace)
            if let channels { g = channels.paintGradient(g, in: d.doc.canvas.colorSpace) }
            var drag = PaintOps.gradient(g, from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), layer: l, in: d.doc,
                                         opacity: try unit("opacity", 1), area: nil)
            drag.how = try DocAreaTools.fillMode(a, layer: l, channel: alpha != nil || channels != nil, in: d.doc)
            if drag.how == .clear { throw AgentError.badArgument("A gradient has no Clear mode; fill has.") }
            item = .gradient(drag)
        case "fill", "bucket":
            guard !words.isEmpty else { throw AgentError.badArgument("fill takes an area: all, selection:<path> (canvas px) or mask specs (\(MaskSpec.help)).") }
            let units = try a.optString("units") ?? "px"
            var items: [MaskItem] = [], plain: [String] = []
            var all = false
            func flushPlain() throws {
                guard !plain.isEmpty else { return }
                items += try MaskSpec.parse(plain).items
                plain = []
            }
            for w in words {
                if ["all", "everything", "canvas"].contains(w.lowercased()) { all = true; continue }
                var body = w, op = MaskOp.add
                let within = body.hasPrefix("&")
                if body.hasPrefix("-") { op = .subtract; body.removeFirst() } else if within { body.removeFirst() }
                let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2, ["selection", "select", "sel"].contains(parts[0].lowercased()) {
                    try flushPlain()
                    let made = try await selectionItems(parts[1], op, units: units, space: space, in: d)
                    items += within ? try intersecting(made, space: space, in: d) : made
                } else if ["rect", "ellipse", "polygon", "svg", "path"].contains(where: { body.lowercased().hasPrefix($0 + ":") }) {
                    let path = try PathSpec.parse(body, canvas: d.doc.canvas, fractions: units.hasPrefix("fraction"), doc: d.doc)
                    try flushPlain()
                    items.append(MaskItem(within ? .subtract : op, space.shape(canvasPath: path), inverted: within))
                } else {
                    plain.append(w)
                }
            }
            try flushPlain()
            let area = all ? Mask(base: 1, items: items.filter { $0.op == .subtract }) : Mask(items)
            let keep = try a.bool("preserve_transparency")
            item = .fill(PaintFill(color: c, area: area, opacity: try unit("opacity", 1), preserveAlpha: locked || keep,
                                   how: try DocAreaTools.fillMode(a, layer: l, channel: alpha != nil || channels != nil, in: d.doc)))
        default:
            throw AgentError.badArgument("paint does stroke x1,y1,x2,y2,…, erase x1,y1,…, gradient x1,y1,x2,y2 or fill <area>.")
        }
        if let alpha {
            do { try DocumentChannels.paint([item], on: alpha.id, in: &d.doc, package: d.package) } catch { throw AgentError.badArgument(error.localizedDescription) }
            try save(d)
            o["done"] = .string(action)
            o["channel"] = d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null
            if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
            return DocChannelTools.answer(o, d)
        }
        item.channels = channels
        PaintOps.append(item, to: l.id, in: &d.doc)
        guard case .paint(let p) = d.doc.layer(l.id)?.content else { throw AgentError.badArgument("“\(l.name)” is no longer a pixel layer.") }
        o["strokes"] = .number(Double(p.strokes.count))
        o["fills"] = .number(Double(p.fills.count))
        let preserved: Bool = switch item {
        case .stroke(let s): s.preserveAlpha == true
        case .fill(let f): f.preserveAlpha == true
        case .gradient(let g): g.preserveAlpha == true
        }
        o["preserveTransparency"] = .bool(preserved)
        if locked {
            o["transparencyLocked"] = true
            if !notes.contains(where: { $0.contains("locked") }) {
                notes.append("“\(l.name)” has its transparent pixels locked: only its existing pixels changed, their transparency kept.")
            }
        }
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        try save(d)
        return try result(d, o, layer: l.id)
    }

    // MARK: doc transform

    static func transform(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        let l = try resolve(d.doc, try a.string("layer"))
        guard let t = l.content.transform else {
            throw AgentError.badArgument("“\(l.name)” has no transform (\(l.kindLabel)s cover the whole canvas).")
        }
        if l.isBackground { throw AgentError.badArgument("The Background layer can't be transformed; make it a normal layer first.") }
        let size = DocumentRenderer.contentSize(of: l, in: d.doc)
        let action = try a.string("action").lowercased()
        let data = try a.strings("values").joined(separator: ",")
        var notes: [String] = []
        if !l.locks.canMove { notes.append("“\(l.name)” has its position locked in the app; the agent transformed it anyway.") }
        // the layer's own (undistorted) frame, for skew and perspective
        // (a pixel layer's: round its pixels, as Free Transform's box)
        let seen = DocumentRenderer(package: d.package), whole = TransformBox(layer: t, content: size)
        let box = seen.transformBox(of: l, in: d.doc) ?? whole
        let local = box == whole ? t.corners(content: size).map(box.local) : QuadGesture.square
        var corners: [CGPoint]?
        func fold() -> AgentError { .badArgument("That would fold the layer over itself; Photoshop allows only convex shapes.") }
        switch action {
        case "distort", "corners":
            let n = try numberList(data, "distort", count: 8)
            corners = stride(from: 0, to: 8, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        case "skew":
            let n = try numberList(data, "skew")
            guard n.count == 1 || n.count == 2, n.allSatisfy({ abs($0) < 89 }) else {
                throw AgentError.badArgument("skew takes h[,v]: degrees, between -89 and 89.")
            }
            let q = QuadGesture.skewed(horizontal: n[0], vertical: n.count > 1 ? n[1] : 0, aspect: abs(box.width) / max(abs(box.height), 1e-9))
            corners = q.map(box.point)
        case "perspective":
            let parts = data.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 8 {
                let n = try numberList(data, "perspective", count: 8)
                corners = stride(from: 0, to: 8, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
            } else {
                guard parts.count == 2, let px = Double(parts[1]) else {
                    throw AgentError.badArgument("perspective takes side,px (top, bottom, left or right; positive px narrows that side at each end) or 8 corner numbers.")
                }
                let w = max(abs(box.width), 1e-9), h = max(abs(box.height), 1e-9)
                let (corner, delta): (Int, CGPoint)
                switch parts[0].lowercased() {
                case "top": (corner, delta) = (0, CGPoint(x: px / w, y: 0))
                case "bottom": (corner, delta) = (3, CGPoint(x: px / w, y: 0))
                case "left": (corner, delta) = (0, CGPoint(x: 0, y: px / h))
                case "right": (corner, delta) = (1, CGPoint(x: 0, y: px / h))
                default: throw AgentError.badArgument("perspective's side is top, bottom, left or right.")
                }
                guard let q = QuadGesture.perspective(local, corner: corner, by: delta, aspect: w / h) else { throw fold() }
                corners = q.map(box.point)
            }
        case "none", "reset", "clear":
            d.doc.update(l.id) { $0.content.transform = t.undistorted }
        case "rotate-180", "rotate180", "180", "rotate-cw", "cw", "rotate-ccw", "ccw", "flip-h", "flip-horizontal", "flip-v", "flip-vertical":
            // Edit ▸ Transform ▸ Rotate 180° / 90° CW / 90° CCW / Flip, about the layer's centre
            let linear: CGAffineTransform = switch action {
            case "rotate-cw", "cw": CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
            case "rotate-ccw", "ccw": CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
            case "flip-h", "flip-horizontal": CGAffineTransform(scaleX: -1, y: 1)
            case "flip-v", "flip-vertical": CGAffineTransform(scaleX: 1, y: -1)
            default: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
            }
            guard let b = seen.visibleBounds(of: l, in: d.doc) ?? d.doc.bounds(of: l) else { throw AgentError.badArgument("“\(l.name)” has no bounds to turn about.") }
            let m = CGAffineTransform(translationX: -b.midX, y: -b.midY).concatenating(linear).concatenating(CGAffineTransform(translationX: b.midX, y: b.midY))
            d.doc.transformLayers(d.doc.withLinked([l.id]), by: m)   // linked layers turn with it (LayerLinks.swift)
        default:
            throw AgentError.badArgument("transform does distort x1,y1,…,x4,y4 (top-left, top-right, bottom-right, bottom-left, canvas px), skew h[,v] (degrees), perspective side,px, rotate-180, rotate-cw, rotate-ccw, flip-h, flip-v or none.")
        }
        if let corners {
            // the whole layer goes where its box went
            let to = box == whole ? corners : Matrix3.quad(box.corners, to: corners).map { H in t.corners(content: size).compactMap { H.map($0) } } ?? []
            guard to.count == 4, let u = t.settingCorners(to, content: size) else { throw fold() }
            d.doc.update(l.id) { $0.content.transform = u }
        }
        try save(d)
        var o: [String: JSON] = [:]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try result(d, o, layer: l.id)
    }

    /// doc info's extra fields for phase 3 kinds and distorted placements.
    static func describePhase3(_ l: DocLayer, _ doc: PhotonDocument, into o: inout [String: JSON]) {
        if let t = l.content.transform, t.isDistorted, let q = doc.corners(of: l) {
            o["corners"] = .array(q.map { [r2(Double($0.x)), r2(Double($0.y))] })
        }
        switch l.content {
        case .text(let t):
            let run = t.runs.first ?? TextRun("")
            let ps = t.paragraphStyles
            let aligns = Set(ps.map(\.alignment))
            var x: [String: JSON] = ["content": .string(t.plainText), "font": .string(run.font), "size": r2(run.size),
                                     "color": .string(hex(run.color)), "align": .string(aligns.count == 1 ? t.alignment.rawValue : "mixed")]
            let ns = t.plainText as NSString
            x["paragraphs"] = .array(zip(t.paragraphRanges, ps).map { describe($1, text: ns.substring(with: $0)) })
            if let w = t.boxWidth, let h = t.boxHeight { x["box"] = [r2(w), r2(h)] }
            if t.runs.count > 1 { x["runs"] = .number(Double(t.runs.count)) }
            if let p = DocTypeStyleTools.pathJSON(t, ppi: doc.canvas.ppi) { x["path"] = p }
            let st = doc.styles, cs = t.runs.compactMap { st.character($0.characterStyle)?.name }, pss = ps.compactMap { st.paragraph($0.style)?.name }
            if !cs.isEmpty { x["characterStyles"] = .array(Set(cs).sorted().map { .string($0) }) }
            if !pss.isEmpty { x["paragraphStyles"] = .array(Set(pss).sorted().map { .string($0) }) }
            o["textStyle"] = .object(x)
        case .shape(let s):
            var x: [String: JSON] = [:]
            switch s.live {
            case .rectangle(let w, let h, let radii)?: x["live"] = ["kind": "rectangle", "width": r2(w), "height": r2(h), "radius": r2(radii.first ?? 0)]
            case .ellipse(let w, let h)?: x["live"] = ["kind": "ellipse", "width": r2(w), "height": r2(h)]
            case .polygon(let r, let n, _, _)?: x["live"] = ["kind": "polygon", "radius": r2(r), "sides": .number(Double(n))]
            case .line(let len, let weight)?: x["live"] = ["kind": "line", "length": r2(len), "weight": r2(weight)]
            case .triangle(let w, let h, let c)?: x["live"] = ["kind": "triangle", "width": r2(w), "height": r2(h), "radius": r2(c)]
            case nil: break
            }
            switch s.fill?.kind {
            case .solid(let c)?: x["fill"] = .string(hex(c))
            case .gradient?: x["fill"] = "gradient"
            case .pattern(let p)?: x["fill"] = .string("pattern:" + p.name)
            case nil: x["fill"] = "none"
            }
            if let k = s.stroke { x["stroke"] = ["color": .string(hex(k.color)), "width": r2(k.width), "align": .string(k.alignment.rawValue)] }
            o["shapeStyle"] = .object(x)
        default: break
        }
    }
}
