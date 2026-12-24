import CoreGraphics
import CoreImage
import Foundation
import PhotonCore

/// Text forms of selections for agents, the way Compose's selection tools and Select menu make
/// them. Several combine in order; the first starts the selection:
///
///     rect:10,10,300,200   -ellipse:40,40,50,50        a rectangle with an ellipse taken out
///     subject              &rect:0,0,500,900           the part of the subject inside a box
///     saved:Sky  wand:20,30,40  color:#ff0000,#aa0000
enum SelectionSpec {
    static let help = """
    all | rect:x,y,w,h | ellipse:x,y,w,h | polygon:x1,y1,x2,y2,… | svg:<path data> | path:<saved path> | row:y | column:x | saved:<saved selection> | channel:<red, green, blue, gray or an alpha channel> \
    | layer:<layer> (its pixels; ⌘-click) | mask:<layer> | vector-mask:<layer> | subject | sky | background | object:x,y,w,h | wand:x,y[,tolerance] (Magic Wand) \
    | quick:x1,y1,x2,y2,…[;brush size] (Quick Selection stroke) | brush:x1,y1,x2,y2,…;size[;hardness] (painted, as in Quick Mask) | color:#rrggbb[,#rrggbb…][;fuzziness] (Color Range) \
    | focus[:range[,noise]] (Focus Area: what's sharp; range 0…7.5, higher takes in more blur, noise 0…0.1; both automatic when left out) | highlights | midtones | shadows | skin-tones. Prefix - subtracts, & intersects, none adds
    """

    /// A `selection` argument. The whole list of specs is only in photon_doc_selection's (`full`):
    /// a dozen tools take one, and every copy is read by every agent.
    static func prop(_ what: String, full: Bool = false) -> JSON {
        let short = "rect:x,y,w,h, ellipse:x,y,w,h, polygon:…, saved:<name>, layer:<layer>, subject, wand:x,y… (photon_doc_selection's `selection` has them all)"
        return ["type": ["array", "string"], "items": ["type": "string"],
                "description": .string("\(what) Specs combined in order, canvas px: \(full ? help : short).")]
    }

    /// Where the smart specs look, and how (the options bars' settings and defaults).
    struct Options {
        /// Sample this layer alone; nil: the composite (Sample All Layers).
        var layer: UUID?
        var contiguous = true
        var antiAlias = true
        var subject: SubjectEngineChoice = .auto
        var fractions = false
    }

    /// A selection and what to say about it.
    struct Made { var mask: Mask; var notes: [String] = [] }

    /// One spec's sign and body.
    static func split(_ raw: String) -> (op: SelectionOp, body: String) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        var op = SelectionOp.add
        if s.hasPrefix("-") { op = .subtract; s.removeFirst() } else if s.hasPrefix("&") { op = .intersect; s.removeFirst() }
        else if s.hasPrefix("+") { s.removeFirst() }
        for p in ["selection:", "select:", "sel:"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        return (op, s)
    }

    static func make(_ specs: [String], in d: DocOperations.Doc, options o: Options = Options()) async throws -> Made {
        guard !specs.isEmpty else { throw AgentError.badArgument("Give a selection: \(help).") }
        var out: Mask?, notes: [String] = []
        for (i, raw) in specs.enumerated() {
            let (op, body) = split(raw)
            let one = try await single(body, raw: raw, in: d, options: o, notes: &notes)
            if i == 0, op == .add { out = one; continue }
            // a first spec that subtracts or intersects works on everything
            let start = i == 0 ? DocumentSelection.all : out
            do { out = try DocumentSelection.combined(start, one, op: op, canvas: d.doc.size, package: d.package) } catch { throw AgentError.badArgument(error.localizedDescription) }
        }
        // a channel's greys can all be faint: loaded as they are, as in the Channels panel
        let faint = specs.contains { split($0).body.lowercased().hasPrefix("channel:") }
        guard let m = out, !DocumentSelection.isEmpty(m, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package), threshold: faint ? 1 : 128) else {
            throw AgentError.badArgument("\(specs.joined(separator: " ")) selects nothing\(faint ? "" : " (no pixel is more than 50% selected)").")
        }
        return Made(mask: m, notes: notes)
    }

    /// The selection from a tool's argument; nil when it isn't given.
    static func from(_ a: Arguments, _ key: String = "selection", in d: DocOperations.Doc, options: Options = Options()) async throws -> Made? {
        guard a.has(key) else { return nil }
        return try await make(try a.strings(key), in: d, options: options)
    }

    private static func single(_ body: String, raw: String, in d: DocOperations.Doc, options o: Options, notes: inout [String]) async throws -> Mask {
        let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
        let name = (parts.first ?? "").lowercased().replacingOccurrences(of: "_", with: "-"), rest = parts.count > 1 ? parts[1] : ""
        let size = d.doc.size, r = DocumentRenderer(package: d.package)
        let W = o.fractions ? Double(size.width) : 1, H = o.fractions ? Double(size.height) : 1

        func numbers(_ s: String, _ what: String) throws -> [Double] { try DocOperations.numberList(s, "“\(raw)”: \(what)") }
        func points(_ s: String) throws -> [CGPoint] {
            let n = try numbers(s, "points")
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("“\(raw)” takes x,y pairs.") }
            return stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0] * W, y: n[$0 + 1] * H) }
        }
        func source(_ edge: CGFloat) -> RGBABitmap { SmartSelectionEngine.source(doc: d.doc, renderer: r, layer: o.layer, maxEdge: edge) }
        func frozen(_ m: SelectionMatte?) throws -> Mask {
            guard let m else { throw AgentError.badArgument("“\(raw)” is off the canvas (\(Int(size.width)) × \(Int(size.height)) px).") }
            return SmartSelectionEngine.mask(try SmartSelectionEngine.freeze(m, into: d.package))
        }
        func ai(_ shape: MaskShape) async throws -> Mask {
            let (m, note) = await SmartSelectionEngine.ai(shape, doc: d.doc, renderer: r, subject: o.subject)
            if let note { notes.append(note) }
            guard !m.isEmpty else { throw AgentError.badArgument("“\(raw)”: nothing was found to select.") }
            return try frozen(m)
        }
        func layerPart(_ part: SmartSelectionEngine.LayerPart, _ what: String) throws -> Mask {
            let l = try DocOperations.resolve(d.doc, rest)
            if part == .mask, l.mask == nil { throw AgentError.badArgument("“\(l.name)” has no layer mask.") }
            if part == .vectorMask, l.vectorMask == nil { throw AgentError.badArgument("“\(l.name)” has no vector mask.") }
            guard let img = SmartSelectionEngine.layer(l.id, part: part, doc: d.doc, renderer: r) else { throw AgentError.badArgument("“\(l.name)” has no \(what) to load.") }
            return try DocumentSelection.frozenSelection(img, into: d.package)
        }
        func colorRange(_ mode: ColorRangeSelect.Mode, _ colors: [RGB] = [], fuzziness: Double = 40) throws -> Mask {
            try Operations.checkRange("fuzziness", fuzziness, 0...200)
            return try frozen(SmartSelectionEngine.colorRange(source(SmartSelectionEngine.wandEdge), mode: mode, add: colors, subtract: [], fuzziness: fuzziness, invert: false))
        }

        switch name {
        case "all", "everything", "canvas": return DocumentSelection.all
        case "saved", "alpha":
            guard let s = named(rest, in: d.doc) else {
                let names = d.doc.savedSelections.map(\.name)
                throw AgentError.notFound("No saved selection “\(rest)”." + (names.isEmpty ? " The document has none: doc selection save makes one." : " There are: \(names.joined(separator: ", "))."))
            }
            return s.mask
        case "channel":
            let c = try DocChannelTools.readable(rest, in: d)
            do { return try DocumentChannels.selection(c, in: d.doc, renderer: r) } catch { throw AgentError.badArgument(error.localizedDescription) }
        case "row", "column":
            let n = try numbers(rest, "takes one number")
            guard n.count == 1 else { throw AgentError.badArgument("“\(raw)” takes one number: the pixel \(name).") }
            let v = floor(n[0] * (name == "row" ? H : W))
            return DocumentSelection.rect(name == "row" ? CGRect(x: 0, y: v, width: size.width, height: 1) : CGRect(x: v, y: 0, width: 1, height: size.height), canvas: size)
        case "layer", "pixels": return try layerPart(.pixels, "pixels")
        case "mask": return try layerPart(.mask, "layer mask")
        case "vector-mask", "vectormask": return try layerPart(.vectorMask, "vector mask")
        case "subject": return try await ai(.subject)
        case "sky": return try await ai(.sky)
        case "background": return try await ai(.background)
        case "object":
            let n = try numbers(rest, "takes x,y,w,h")
            guard n.count == 4, n[2] > 0, n[3] > 0 else { throw AgentError.badArgument("“\(raw)” takes the box around the object: x,y,w,h.") }
            let box = CGRect(x: n[0] * W, y: n[1] * H, width: n[2] * W, height: n[3] * H).intersection(d.doc.canvasRect)
            guard !box.isEmpty else { throw AgentError.badArgument("“\(raw)” is off the canvas (\(Int(size.width)) × \(Int(size.height)) px).") }
            return try await ai(.object(x: box.minX / size.width, y: box.minY / size.height, w: box.width / size.width, h: box.height / size.height))
        case "wand":
            var n = try numbers(rest, "takes x,y[,tolerance]")
            guard n.count == 2 || n.count == 3 else { throw AgentError.badArgument("“\(raw)” takes x,y[,tolerance].") }
            let tolerance = n.count == 3 ? n.removeLast() : 32
            try Operations.checkRange("tolerance", tolerance, 0...255)
            return try frozen(SmartSelectionEngine.wand(source(SmartSelectionEngine.wandEdge), at: CGPoint(x: n[0] * W, y: n[1] * H), canvas: d.doc.canvas,
                                                        tolerance: tolerance, contiguous: o.contiguous, antiAlias: o.antiAlias))
        case "quick":
            let p = rest.split(separator: ";").map(String.init)
            let brush = p.count > 1 ? try numbers(p[1], "brush size").first ?? 60 : 60
            guard brush > 0, brush <= 5000 else { throw AgentError.badArgument("“\(raw)”: the brush size is 1…5000 px.") }
            return try frozen(SmartSelectionEngine.quick(source(SmartSelectionEngine.quickEdge), points: try points(p.first ?? ""), radius: max(1, brush / 2), canvas: d.doc.canvas))
        case "brush", "paint":
            let p = rest.split(separator: ";").map(String.init)
            let size = p.count > 1 ? try numbers(p[1], "brush size").first ?? 60 : 60, hard = p.count > 2 ? try numbers(p[2], "hardness").first ?? 50 : 50
            try Operations.checkRange("brush size", size, 1...5000)
            try Operations.checkRange("hardness", hard, 0...100)
            let stroke = DocumentMaskSpace(canvas: d.doc.canvas).stroke(try points(p.first ?? ""), diameter: size, hardness: hard / 100)
            return Mask(base: 0, items: [MaskItem(.add, .stroke(stroke))])
        case "color", "colour":
            let p = rest.split(separator: ";").map(String.init)
            let colors = try (p.first ?? "").split(separator: ",").map { try DocOperations.color(String($0)) }
            guard !colors.isEmpty else { throw AgentError.badArgument("“\(raw)” takes colours: color:#rrggbb[,#rrggbb…][;fuzziness].") }
            return try colorRange(.sampled, colors, fuzziness: p.count > 1 ? try numbers(p[1], "fuzziness").first ?? 40 : 40)
        case "focus", "focus-area":
            let n = rest.isEmpty ? [] : try numbers(rest, "takes [range[,noise]]")
            guard n.count <= 2 else { throw AgentError.badArgument("“\(raw)” takes focus[:range[,noise]].") }
            if let v = n.first { try Operations.checkRange("range", v, FocusAreaSettings.ranges) }
            if n.count > 1 { try Operations.checkRange("noise", n[1], FocusAreaSettings.noises) }
            let m = SmartSelectionEngine.focusArea(doc: d.doc, renderer: r, layer: o.layer, settings: FocusAreaSettings(range: n.first, noise: n.count > 1 ? n[1] : nil, softenEdge: o.antiAlias))
            guard !m.isEmpty else { throw AgentError.badArgument("“\(raw)”: nothing is in focus at this range. Give a higher one, e.g. focus:4.") }
            return try frozen(m)
        case "highlights": return try colorRange(.highlights)
        case "midtones": return try colorRange(.midtones)
        case "shadows": return try colorRange(.shadows)
        case "skin-tones", "skintones", "skin": return try colorRange(.skinTones)
        case "rect", "rectangle", "ellipse", "polygon", "svg", "path":
            return DocumentSelection.path(try PathSpec.parse(body, canvas: d.doc.canvas, fractions: o.fractions, doc: d.doc), canvas: size)
        default:
            // points or bare SVG data, as doc path takes them
            if let c = body.first, c.isNumber || "Mm".contains(c), let p = try? PathSpec.parse(body, canvas: d.doc.canvas, fractions: o.fractions, doc: d.doc) {
                return DocumentSelection.path(p, canvas: size)
            }
            throw AgentError.badArgument("“\(raw)” isn't a selection. Use \(help).")
        }
    }

    static func named(_ name: String, in doc: PhotonDocument) -> NamedSelection? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return doc.savedSelections.last { $0.name == n } ?? doc.savedSelections.last { $0.name.caseInsensitiveCompare(n) == .orderedSame }
            ?? doc.savedSelections.first { $0.id.uuidString.caseInsensitiveCompare(n) == .orderedSame }
    }

    static func fractions(_ a: Arguments) throws -> Bool {
        let u = try a.optString("units") ?? "px"
        guard ["px", "pixels", "fraction", "fractions"].contains(u) else { throw AgentError.badArgument("“units” is px (default) or fraction.") }
        return u.hasPrefix("fraction")
    }

    /// Bounds and how much of the canvas is selected, for results.
    static func describe(_ m: Mask, in d: DocOperations.Doc) -> [String: JSON] {
        let rasters = DocumentSelection.rasters(d.package)
        let k = min(1, 512 / max(d.doc.size.width, d.doc.size.height))
        let bmp = DocumentSelection.bitmap(m, width: max(1, Int((d.doc.size.width * k).rounded())), height: max(1, Int((d.doc.size.height * k).rounded())), rasters: rasters)
        let sum = bmp.pixels.reduce(0.0) { $0 + Double($1) }
        var o: [String: JSON] = ["percentOfCanvas": DocOperations.r2(sum / 255 / Double(max(1, bmp.pixels.count)) * 100)]
        if let b = DocumentSelection.bounds(m, canvas: d.doc.size, rasters: rasters) { o["bounds"] = DocOperations.rect(b) }
        return o
    }
}
