import Foundation
import PhotonCore

/// Short text forms for layer masks, so an agent can write `subject` or `linear:0,0,0,0.6`.
///
///     subject                      Select Subject (Apple Vision, the BiRefNet model or a cloud service: subject_engine)
///     linear:x1,y1,x2,y2           on at (x1,y1), fading to off at (x2,y2)
///     radial:cx,cy,rx,ry[,feather] ellipse (radii as fractions of width / height), feather 0…1
///     luminance:lo,hi[,feather]    brightness between lo and hi (0…1)
///     color:r,g,b[,range]          colours near r,g,b (0…1 each), range 0…1
///     sky                          the sky (AI)
///     background                   everything but the subject (AI)
///     people[:i,j][:part+part]     people (all, or by index from detect_people), whole body
///                                  or parts: body, face, skin, hair, eyebrows, eyes, lips, teeth, clothes
///     object:x,y,w,h               the main object inside that box (AI)
///     brush:x1,y1,…;size[;hardness] a brush stroke, its diameter a fraction of the width, hardness 0…1 (1)
///
/// Coordinates are fractions (0…1) of the photo before crop, top-left origin. A leading `-`
/// subtracts the shape instead of adding it, `&` keeps only what's in it too (Lightroom's Intersect
/// Mask With), and `!` takes everything but the shape (`!sky`, `-!sky`). Several specs combine in order;
/// `&brush` specs that follow each other are one brush.
public enum MaskSpec {
    public static let help = "subject | sky | background | people[:i,j][:face+hair…] | object:x,y,w,h | linear:x1,y1,x2,y2 | radial:cx,cy,rx,ry[,feather] | luminance:lo,hi[,feather] | color:r,g,b[,range] | brush:x1,y1,x2,y2,…;size[;hardness] (painted; size as a fraction of the width, hardness 0–1); prefix - to subtract, & to intersect (keep only what's in it too), ! for everything but it"

    /// `people`, `people:0,2`, `people:face+hair`, `people:1:face+eyes`.
    static func people(_ raw: String, _ rest: String) throws -> PeopleSelection {
        var sel = PeopleSelection()
        for piece in rest.split(separator: ":").map({ $0.trimmingCharacters(in: .whitespaces) }) where !piece.isEmpty {
            let ints = piece.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            if ints.allSatisfy({ $0 != nil }) {
                let idx = ints.compactMap { $0 }
                guard idx.allSatisfy({ $0 >= 0 }) else { throw AgentError.badArgument("Mask “\(raw)”: person numbers start at 0.") }
                sel.people = idx
            } else {
                sel.parts = try piece.split(separator: "+").map { p in
                    guard let part = PersonPart(rawValue: p.trimmingCharacters(in: .whitespaces).lowercased()) else {
                        throw AgentError.badArgument("Mask “\(raw)”: no person part “\(p)” (use \(PersonPart.allCases.map(\.rawValue).joined(separator: ", "))).")
                    }
                    return part
                }
            }
        }
        return sel
    }

    public static func parse(_ specs: [String], invert: Bool = false) throws -> Mask {
        var items: [MaskItem] = []
        for raw in specs {
            var s = raw.trimmingCharacters(in: .whitespaces)
            var item = MaskItem(.add, .subject)
            if s.hasPrefix("-") { item.join = .subtract; s.removeFirst() }
            else if s.hasPrefix("&") { item.join = .intersect; s.removeFirst() }
            else if s.hasPrefix("+") { s.removeFirst() }
            if s.hasPrefix("!") { item.inverted.toggle(); s.removeFirst() }
            let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
            let name = parts.first?.lowercased() ?? ""
            if name == "people" || name == "person" {
                items.append(item.with(.people(try people(raw, parts.count > 1 ? parts[1] : ""))))
                continue
            }
            if name == "brush" {
                let p = (parts.count > 1 ? parts[1] : "").split(separator: ";").map(String.init)
                func list(_ i: Int) throws -> [Double] {
                    try p.indices.contains(i) ? p[i].split(separator: ",").map { x in
                        guard let v = Double(x.trimmingCharacters(in: .whitespaces)), v.isFinite, abs(v) <= 100 else { throw AgentError.badArgument("Mask “\(raw)”: “\(x)” is not a number.") }
                        return v
                    } : []
                }
                let pts = try list(0), size = try list(1), hard = try list(2)
                guard pts.count >= 2, pts.count % 2 == 0, size.count == 1, (0.0005...2).contains(size[0]), hard.count <= 1, (0...1).contains(hard.first ?? 1) else {
                    throw AgentError.badArgument("Mask “\(raw)”: write brush:x1,y1,x2,y2,…;size[;hardness], everything as fractions (size 0.05 is 5% of the width).")
                }
                let line = stride(from: 0, to: pts.count, by: 2).map { CurvePoint(pts[$0], pts[$0 + 1]) }
                items.append(item.with(.stroke(BrushStroke(points: line, size: size[0], hardness: hard.first ?? 1))))
                continue
            }
            let n: [Double] = try parts.count > 1 ? parts[1].split(separator: ",").map { p in
                guard let v = Double(p.trimmingCharacters(in: .whitespaces)) else { throw AgentError.badArgument("Mask “\(raw)”: “\(p)” is not a number.") }
                return v
            } : []
            func need(_ lo: Int, _ hi: Int) throws {
                guard (lo...hi).contains(n.count) else { throw AgentError.badArgument("Mask “\(raw)” needs \(lo == hi ? "\(lo)" : "\(lo) to \(hi)") numbers.") }
            }
            let shape: MaskShape
            switch name {
            case "subject": try need(0, 0); shape = .subject
            case "linear": try need(4, 4); shape = .linear(x1: n[0], y1: n[1], x2: n[2], y2: n[3])
            case "radial": try need(4, 5); shape = .radial(cx: n[0], cy: n[1], rx: n[2], ry: n[3], feather: n.count > 4 ? n[4] : 0.5)
            case "luminance": try need(2, 3); shape = .luminance(lo: n[0], hi: n[1], feather: n.count > 2 ? n[2] : 0.1)
            case "color", "colour": try need(3, 4); shape = .colorRange(color: RGB(n[0], n[1], n[2]), range: n.count > 3 ? n[3] : 0.3)
            case "sky": try need(0, 0); shape = .sky
            case "background": try need(0, 0); shape = .background
            case "object":
                try need(4, 4)
                guard n.allSatisfy({ (0...1).contains($0) }), n[2] > 0, n[3] > 0, n[0] + n[2] <= 1.0001, n[1] + n[3] <= 1.0001 else {
                    throw AgentError.badArgument("Mask “\(raw)”: the box is x,y,w,h as fractions (0…1) of the photo before crop.")
                }
                shape = .object(x: n[0], y: n[1], w: n[2], h: n[3])
            default: throw AgentError.badArgument("Unknown mask “\(raw)”. Use \(help).")
            }
            items.append(item.with(shape))
        }
        var m = Mask(items)
        m.invert = invert
        return m
    }

    /// A mask from tool arguments: a list of specs (or one) or a full Mask object.
    static func from(_ v: JSON, invert: Bool) throws -> Mask {
        if let s = v.string { return try parse([s], invert: invert) }
        if let a = v.array {
            return try parse(a.map { j in
                guard let s = j.string else { throw AgentError.badArgument("“mask” must be specs like “subject” or a mask object.") }
                return s
            }, invert: invert)
        }
        do {
            var m = try v.decode(Mask.self)
            if invert { m.invert.toggle() }
            return m
        } catch {
            throw AgentError.badArgument("“mask” object couldn't be read: \(error.localizedDescription)")
        }
    }

    /// A one-line description of a mask for listings.
    /// `recipes`: a document mask's frozen items and what made them (shown as `subject (frozen)`).
    public static func describe(_ m: Mask, recipes: [String: MaskShape] = [:]) -> String {
        let parts = m.items.map { i -> String in
            let sign = i.intersects ? (i.erases ? "& erasing " : "&") : (i.op == .add ? "" : "-") + (i.inverted ? "!" : "")
            if case .raster(let id) = i.shape, let r = recipes[id] {
                return describe(Mask(base: 0, items: [i.with(r)])) + " (frozen)"
            }
            func f(_ v: Double) -> String { String(format: "%g", (v * 1000).rounded() / 1000) }
            switch i.shape {
            case .subject: return sign + "subject"
            case .stroke: return sign + "stroke"
            case .linear(let a, let b, let c, let d): return sign + "linear:\([a, b, c, d].map(f).joined(separator: ","))"
            case .radial(let a, let b, let c, let d, let e): return sign + "radial:\([a, b, c, d, e].map(f).joined(separator: ","))"
            case .luminance(let a, let b, let c): return sign + "luminance:\([a, b, c].map(f).joined(separator: ","))"
            case .colorRange(let c, let r): return sign + "color:\([c.r, c.g, c.b, r].map(f).joined(separator: ","))"
            case .sky: return sign + "sky"
            case .background: return sign + "background"
            case .people(let p):
                return sign + "people" + (p.people.map { ":" + $0.map(String.init).joined(separator: ",") } ?? "")
                    + (p.parts == [.body] ? "" : ":" + p.parts.map(\.rawValue).joined(separator: "+"))
            case .object(let a, let b, let c, let d): return sign + "object:\([a, b, c, d].map(f).joined(separator: ","))"
            case .path(let v): return sign + "path:\(v.subpaths.map(\.nodes.count).reduce(0, +)) points"
            case .raster(let id): return sign + "raster:\(id)"
            }
        }
        var s = parts.isEmpty ? (m.base >= 1 ? "all" : "none") : parts.joined(separator: " ")
        if m.invert { s += " (inverted)" }
        if m.density < 1 { s += String(format: " density %.2f", m.density) }
        return s
    }
}
