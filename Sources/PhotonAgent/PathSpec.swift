import CoreGraphics
import Foundation
import PhotonCore

/// Text forms of paths for agents (vector masks, the Paths panel, masks from shapes), in canvas
/// px unless `fractions` (0–1 of the canvas):
///
///     rect:x,y,w,h[,radius]        a rectangle (rounded with radius)
///     ellipse:x,y,w,h              the ellipse inside that box
///     polygon:x1,y1,x2,y2,…        straight sides, closed (3 points or more)
///     svg:<d>                      SVG path data: M L H V C S Q Z, absolute and relative
///     path:<name>                  a saved path from the Paths panel (work = the Work Path)
///     x1,y1 x2,y2 …                a closed polygon (points separated by spaces)
///     M 10 10 L …                  SVG path data without the svg: prefix
public enum PathSpec {
    public static let help = "rect:x,y,w,h[,radius] | ellipse:x,y,w,h | polygon:x1,y1,x2,y2,… | svg:<path data> | path:<saved path name>"

    /// A path from one spec. `doc` resolves `path:<name>`.
    static func parse(_ spec: String, canvas: DocCanvas, fractions: Bool, doc: PhotonDocument? = nil) throws -> VectorPath {
        let raw = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.count > 1 ? parts[0].lowercased() : ""
        let W = Double(canvas.width), H = Double(canvas.height)
        let toPx = fractions ? CGAffineTransform(scaleX: W, y: H) : .identity
        switch name {
        case "rect", "rectangle", "ellipse", "polygon":
            return try shape(name, parts[1], spec: raw, canvas: canvas, fractions: fractions)
        case "svg":
            return try svg(parts[1]).applying(toPx)
        case "path":
            guard let doc else { throw AgentError.badArgument("path:<name> needs a document.") }
            return try saved(parts[1], in: doc)
        default:
            guard !raw.isEmpty else { throw AgentError.badArgument("Empty path.") }
            if raw.rangeOfCharacter(from: CharacterSet(charactersIn: "MmLlHhVvCcSsQqZz")) != nil {
                return try svg(raw).applying(toPx)
            }
            // "x1,y1 x2,y2 …"
            let pts = try raw.split(whereSeparator: { $0 == " " || $0 == ";" }).map { p -> CGPoint in
                let xy = p.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard xy.count == 2 else {
                    throw AgentError.badArgument("Unknown path “\(raw)”. Use \(help), or points like 10,10 90,10 50,80.")
                }
                return CGPoint(x: xy[0], y: xy[1]).applying(toPx)
            }
            guard pts.count >= 3 else { throw AgentError.badArgument("A polygon needs 3 points or more.") }
            return .polygon(pts)
        }
    }

    static func shape(_ name: String, _ args: String, spec: String, canvas: DocCanvas, fractions: Bool) throws -> VectorPath {
        let n: [Double] = try args.split(separator: ",").map { p in
            guard let v = Double(p.trimmingCharacters(in: .whitespaces)) else { throw AgentError.badArgument("Path “\(spec)”: “\(p)” is not a number.") }
            return v
        }
        let W = Double(canvas.width), H = Double(canvas.height)
        func x(_ v: Double) -> Double { fractions ? v * W : v }
        func y(_ v: Double) -> Double { fractions ? v * H : v }
        switch name {
        case "rect", "rectangle", "ellipse":
            guard n.count == 4 || (name != "ellipse" && n.count == 5) else {
                throw AgentError.badArgument("Path “\(spec)” is \(name):x,y,w,h\(name == "ellipse" ? "" : "[,radius]").")
            }
            let r = CGRect(x: x(n[0]), y: y(n[1]), width: x(n[2]), height: y(n[3]))
            guard r.width > 0, r.height > 0 else { throw AgentError.badArgument("Path “\(spec)”: width and height must be above 0.") }
            if name == "ellipse" { return .ellipse(in: r) }
            let radius = n.count == 5 ? (fractions ? n[4] * min(W, H) : n[4]) : 0
            return .rectangle(r, radii: Array(repeating: radius, count: 4))
        default:
            guard n.count >= 6, n.count % 2 == 0 else { throw AgentError.badArgument("Path “\(spec)” is polygon:x1,y1,x2,y2,x3,y3,… (3 points or more).") }
            return .polygon(stride(from: 0, to: n.count, by: 2).map { CGPoint(x: x(n[$0]), y: y(n[$0 + 1])) })
        }
    }

    /// A saved path by name (case-insensitive), or the Work Path (`work`, `Work Path`).
    static func saved(_ name: String, in doc: PhotonDocument) throws -> VectorPath {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let p = doc.paths.first(where: { $0.name == n }) ?? doc.paths.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            return p.path
        }
        if ["work", "work path", "workpath"].contains(n.lowercased()) {
            guard let w = doc.workPath, !w.isEmpty else { throw AgentError.notFound("The document has no Work Path.") }
            return w
        }
        let names = doc.paths.map(\.name)
        throw AgentError.notFound("No path “\(n)”.\(names.isEmpty ? " The document has no saved paths (add one with doc path add)." : " Saved paths: \(names.joined(separator: ", ")).")")
    }

    // MARK: SVG path data

    /// Parses SVG path data (M L H V C S Q Z, absolute and relative) into anchors with handles.
    public static func svg(_ d: String) throws -> VectorPath {
        var tokens = try tokenize(d)
        var subpaths: [VectorPath.Subpath] = []
        var nodes: [PathNode] = []
        var closed = false
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint?          // reflected for S
        var cmd: Character?

        func finish() {
            if !nodes.isEmpty { subpaths.append(.init(nodes: nodes, closed: closed)) }
            nodes = []; closed = false
        }
        func ensureStarted() {
            if nodes.isEmpty { nodes = [PathNode(cur)]; start = cur }
        }
        func number() throws -> CGFloat {
            guard case .number(let v)? = tokens.first else { throw AgentError.badArgument("SVG path “\(d)”: \(cmd.map { "\($0)" } ?? "a command") needs more numbers.") }
            tokens.removeFirst()
            return CGFloat(v)
        }
        func point(_ rel: Bool) throws -> CGPoint {
            let x = try number(), y = try number()
            return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
        }
        func cubic(_ c1: CGPoint, _ c2: CGPoint, _ p: CGPoint) {
            ensureStarted()
            nodes[nodes.count - 1].outHandle = c1
            nodes.append(PathNode(p, in: c2))
            cur = p
            lastCubic = c2
        }

        guard case .command(let first)? = tokens.first, first == "M" || first == "m" else {
            throw AgentError.badArgument("SVG path “\(d)” must start with M.")
        }
        while !tokens.isEmpty {
            if case .command(let c) = tokens.first! {
                tokens.removeFirst()
                cmd = c
            } else if cmd == nil {
                throw AgentError.badArgument("SVG path “\(d)” must start with M.")
            } else if cmd == "M" { cmd = "L" } else if cmd == "m" { cmd = "l" }   // numbers after M continue as lines
            guard let c = cmd else { break }
            let rel = c.isLowercase
            switch c.uppercased() {
            case "M":
                let p = try point(rel)
                finish()
                cur = p; start = p
                nodes = [PathNode(p)]
                lastCubic = nil
            case "L":
                let p = try point(rel)
                ensureStarted(); nodes.append(PathNode(p)); cur = p; lastCubic = nil
            case "H":
                let x = try number()
                let p = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                ensureStarted(); nodes.append(PathNode(p)); cur = p; lastCubic = nil
            case "V":
                let y = try number()
                let p = CGPoint(x: cur.x, y: rel ? cur.y + y : y)
                ensureStarted(); nodes.append(PathNode(p)); cur = p; lastCubic = nil
            case "C":
                let c1 = try point(rel), c2 = try point(rel), p = try point(rel)
                cubic(c1, c2, p)
            case "S":
                let c1 = lastCubic.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2 = try point(rel), p = try point(rel)
                cubic(c1, c2, p)
            case "Q":
                let q = try point(rel), p = try point(rel)
                let c1 = CGPoint(x: cur.x + 2 / 3 * (q.x - cur.x), y: cur.y + 2 / 3 * (q.y - cur.y))
                let c2 = CGPoint(x: p.x + 2 / 3 * (q.x - p.x), y: p.y + 2 / 3 * (q.y - p.y))
                cubic(c1, c2, p)
                lastCubic = nil
            case "Z":
                if nodes.count > 1, let last = nodes.last, hypot(last.anchor.x - start.x, last.anchor.y - start.y) < 1e-6 {
                    // the closing point repeats the first: its incoming handle belongs to the first node
                    nodes[0].inHandle = last.inHandle
                    nodes.removeLast()
                }
                closed = true
                finish()
                cur = start
                lastCubic = nil
                cmd = nil
            default:
                throw AgentError.badArgument("SVG path “\(d)”: “\(c)” isn't supported (use M, L, H, V, C, S, Q and Z).")
            }
        }
        finish()
        let out = VectorPath(subpaths: subpaths.map { s in
            var s = s
            s.nodes = s.nodes.map(smoothed)
            return s
        })
        guard !out.isEmpty else { throw AgentError.badArgument("SVG path “\(d)” draws nothing.") }
        return out
    }

    /// Marks a node smooth when its handles point in opposite directions (the Pen's smooth point).
    static func smoothed(_ n: PathNode) -> PathNode {
        var n = n
        let a = CGPoint(x: n.inHandle.x - n.anchor.x, y: n.inHandle.y - n.anchor.y)
        let b = CGPoint(x: n.outHandle.x - n.anchor.x, y: n.outHandle.y - n.anchor.y)
        let la = hypot(a.x, a.y), lb = hypot(b.x, b.y)
        if la > 1e-6, lb > 1e-6, (a.x * b.x + a.y * b.y) / (la * lb) < -0.9999 { n.kind = .smooth }
        return n
    }

    enum Token: Equatable { case command(Character), number(Double) }

    static func tokenize(_ d: String) throws -> [Token] {
        var out: [Token] = []
        let chars = Array(d)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace || c == "," { i += 1; continue }
            if "MmLlHhVvCcSsQqZzTtAa".contains(c) {
                if "TtAa".contains(c) { throw AgentError.badArgument("SVG path: “\(c)” isn't supported (use M, L, H, V, C, S, Q and Z).") }
                out.append(.command(c)); i += 1; continue
            }
            // a number: sign, digits, one dot, exponent
            var j = i
            if chars[j] == "+" || chars[j] == "-" { j += 1 }
            var dot = false, digits = false
            while j < chars.count, chars[j].isNumber || (chars[j] == "." && !dot) {
                if chars[j] == "." { dot = true } else { digits = true }
                j += 1
            }
            if digits, j < chars.count, chars[j] == "e" || chars[j] == "E" {
                var k = j + 1
                if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
                if k < chars.count, chars[k].isNumber {
                    while k < chars.count, chars[k].isNumber { k += 1 }
                    j = k
                }
            }
            guard digits, let v = Double(String(chars[i..<j])) else {
                throw AgentError.badArgument("SVG path: unexpected “\(c)” in “\(d)”.")
            }
            out.append(.number(v))
            i = j
        }
        return out
    }

    /// SVG path data for a path (absolute; straight segments as L, curves as C).
    public static func svgData(_ v: VectorPath) -> String {
        func f(_ x: CGFloat) -> String {
            let r = (Double(x) * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(r)
        }
        func p(_ q: CGPoint) -> String { "\(f(q.x)) \(f(q.y))" }
        var parts: [String] = []
        for s in v.subpaths where !s.nodes.isEmpty {
            parts.append("M \(p(s.nodes[0].anchor))")
            func segment(_ a: PathNode, _ b: PathNode) {
                if a.outHandle == a.anchor && b.inHandle == b.anchor { parts.append("L \(p(b.anchor))") }
                else { parts.append("C \(p(a.outHandle)) \(p(b.inHandle)) \(p(b.anchor))") }
            }
            for i in 1..<max(1, s.nodes.count) where i < s.nodes.count { segment(s.nodes[i - 1], s.nodes[i]) }
            if s.closed, s.nodes.count > 1 {
                let a = s.nodes[s.nodes.count - 1], b = s.nodes[0]
                if !(a.outHandle == a.anchor && b.inHandle == b.anchor) { segment(a, b) }
                parts.append("Z")
            }
        }
        return parts.joined(separator: " ")
    }
}
