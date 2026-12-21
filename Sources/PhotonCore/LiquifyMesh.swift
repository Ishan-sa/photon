import Compression
import CoreGraphics
import Foundation

// Filter ▸ Liquify as a smart filter: a displacement mesh over the layer's content.
//
// The mesh is a grid of nodes (at most 256 × 256) spread evenly over the layer's bounds as they
// were when Liquify first ran (`width` × `height`, document px). Each node keeps an offset: the
// pixel shown at the node comes from node + offset in the unliquified content (a backward map,
// document px, y down). Between nodes the offsets are interpolated bilinearly, so the render is
// smooth at any scale; offsets scale with the layer's current bounds and the render scale.
//
// The brush tools compose with what is already there (Forward Warp drags the current picture,
// not the original one), as Photoshop's do. A freeze mask (0…255 per node) protects areas from
// every tool; Restore All ignores it, as in Photoshop.

/// Liquify's tools, in the workspace's tool strip order, with Photoshop's keys.
public enum LiquifyTool: String, CaseIterable, Codable, Sendable {
    case forwardWarp, reconstruct, smooth, twirlClockwise, pucker, bloat, pushLeft, freezeMask, thawMask, face, hand, zoom

    public var label: String {
        switch self {
        case .forwardWarp: "Forward Warp Tool"
        case .reconstruct: "Reconstruct Tool"
        case .smooth: "Smooth Tool"
        case .twirlClockwise: "Twirl Clockwise Tool"
        case .pucker: "Pucker Tool"
        case .bloat: "Bloat Tool"
        case .pushLeft: "Push Left Tool"
        case .freezeMask: "Freeze Mask Tool"
        case .thawMask: "Thaw Mask Tool"
        case .face: "Face Tool"
        case .hand: "Hand Tool"
        case .zoom: "Zoom Tool"
        }
    }

    public var key: Character {
        switch self {
        case .forwardWarp: "w"
        case .reconstruct: "r"
        case .smooth: "e"
        case .twirlClockwise: "c"
        case .pucker: "s"
        case .bloat: "b"
        case .pushLeft: "o"
        case .freezeMask: "f"
        case .thawMask: "d"
        case .face: "a"
        case .hand: "h"
        case .zoom: "z"
        }
    }

    /// Tools that paint with the brush (Face, Hand and Zoom don't).
    public var isBrush: Bool { self != .hand && self != .zoom && self != .face }

    /// Tools that keep working while the pointer is held still (their Rate sets how fast).
    public var isContinuous: Bool {
        switch self {
        case .reconstruct, .smooth, .twirlClockwise, .pucker, .bloat: true
        default: false
        }
    }

    /// By CLI name ("forward-warp", "twirl", "push-left"…), raw value or key letter.
    public static func named(_ s: String) -> LiquifyTool? {
        let k = s.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
        let aliases: [String: LiquifyTool] = [
            "forward": .forwardWarp, "warp": .forwardWarp, "forward-warp": .forwardWarp, "twirl": .twirlClockwise,
            "twirl-clockwise": .twirlClockwise, "push": .pushLeft, "push-left": .pushLeft, "freeze": .freezeMask,
            "thaw": .thawMask, "freeze-mask": .freezeMask, "thaw-mask": .thawMask, "face-tool": .face,
        ]
        if let a = aliases[k] { return a }
        if k.count == 1, let c = k.first { return allCases.first { $0.key == c } }
        return allCases.first { $0.rawValue.lowercased() == k.replacingOccurrences(of: "-", with: "") }
    }
}

/// Brush Tool Options (Photoshop's Properties ▸ Brush Tool Options).
public struct LiquifyBrush: Equatable, Codable, Sendable {
    /// Diameter in document px.
    public var size: Double = 100
    /// 0…100: how much of the brush is at full strength before it feathers to its edge.
    public var density: Double = 50
    /// 1…100: how much one dab moves (Forward Warp, Push Left) or how strong it is.
    public var pressure: Double = 100
    /// 1…100: how fast the tools that keep working while held still act.
    public var rate: Double = 80
    /// Keep the layer's edges in place.
    public var pinEdges = false
    /// Stylus Pressure: a tablet pen's pressure scales Pressure (Photoshop's checkbox).
    public var stylusPressure = false

    public init(size: Double = 100, density: Double = 50, pressure: Double = 100, rate: Double = 80, pinEdges: Bool = false,
                stylusPressure: Bool = false) {
        self.size = size; self.density = density; self.pressure = pressure; self.rate = rate; self.pinEdges = pinEdges
        self.stylusPressure = stylusPressure
    }

    /// Brush Tool Options' ranges (Photoshop's): Size 1…15000 px, Density 0…100, Pressure 1…100, Rate 0…100.
    public static let sizeRange: ClosedRange<Double> = 1...15000
    public static let pressureRange: ClosedRange<Double> = 1...100

    /// The brush for one dab with a pen at `pen` (0…1) pressure: Pressure scaled when Stylus
    /// Pressure is on (a mouse reports 1).
    public func withPen(_ pen: Double?) -> LiquifyBrush {
        guard stylusPressure, let pen, pen.isFinite else { return self }
        var b = self
        b.pressure = max(1, pressure * min(max(pen, 0), 1))
        return b
    }

    /// 0…1 at `t` = distance / radius: full strength inside the dense core, then a smooth falloff.
    public func falloff(_ t: Double) -> Double {
        guard t < 1 else { return 0 }
        let core = min(max(density / 100, 0), 1) * 0.9
        guard t > core else { return 1 }
        let x = (t - core) / (1 - core)
        return 1 - x * x * (3 - 2 * x)
    }
}

public struct LiquifyMesh: Equatable, Hashable, Sendable {
    /// Nodes across and down (2…256).
    public private(set) var cols: Int
    public private(set) var rows: Int
    /// The area the mesh spans, document px (the layer's bounds when Liquify first ran).
    public private(set) var width: Double
    public private(set) var height: Double
    /// dx, dy per node, row by row from the top (document px, y down).
    public private(set) var offsets: [Float]
    /// 0 (thawed) … 255 (frozen) per node.
    public private(set) var freeze: [UInt8]
    /// Face-Aware Liquify: the faces found in the layer, with their sliders (mesh px).
    public var faces: [LiquifyFace] = [] { didSet { if faces != oldValue { updateFaceField() } } }
    /// The faces' backward map per node (empty when no slider is moved); it sits under the brush
    /// work (`effectiveOffsets`).
    public private(set) var faceField: [Float] = []

    public static let maxNodes = 256

    /// An identity mesh over `width` × `height` document px, nodes at most `spacing` px apart
    /// (finer meshes follow small brushes better), at most 256 per side.
    public init(width: Double, height: Double, spacing: Double? = nil) {
        let w = max(width.isFinite ? width : 1, 1), h = max(height.isFinite ? height : 1, 1)
        let step = max(spacing ?? 0, max(w, h) / Double(Self.maxNodes - 1), 2)
        cols = min(Self.maxNodes, max(2, Int((w / step).rounded(.up)) + 1))
        rows = min(Self.maxNodes, max(2, Int((h / step).rounded(.up)) + 1))
        self.width = w
        self.height = h
        offsets = Array(repeating: 0, count: cols * rows * 2)
        freeze = Array(repeating: 0, count: cols * rows)
    }

    // MARK: Reading

    public var nodeCount: Int { cols * rows }
    /// Document px between nodes.
    public var cellWidth: Double { width / Double(cols - 1) }
    public var cellHeight: Double { height / Double(rows - 1) }

    /// No node moved (by the brushes or the faces' sliders).
    public var isIdentity: Bool { !offsets.contains { $0 != 0 } && !faceField.contains { $0 != 0 } }
    /// The brushes moved no node.
    public var brushIsIdentity: Bool { !offsets.contains { $0 != 0 } }

    /// The offsets the render uses: the brush work on top of the faces' warp, the faces' part held
    /// back by the freeze mask. At node q: brush(q) + face(q + brush(q)) — the brushes move the
    /// face-warped picture, as they move whatever is already there.
    public var effectiveOffsets: [Float] {
        guard !faceField.isEmpty else { return offsets }
        var out = offsets
        let cw = Float(cellWidth), ch = Float(cellHeight)
        for j in 0..<rows {
            for i in 0..<cols {
                let n = j * cols + i, k = n * 2
                let bx = offsets[k], by = offsets[k + 1]
                let f = Self.sample(faceField, cols, rows, Float(i) + bx / cw, Float(j) + by / ch)
                let thaw = 1 - Float(freeze[n]) / 255
                out[k] = bx + f.0 * thaw
                out[k + 1] = by + f.1 * thaw
            }
        }
        return out
    }

    private mutating func updateFaceField() {
        faceField = LiquifyFaceWarp.field(faces, cols: cols, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight)
        if !faceField.contains(where: { $0 != 0 }) { faceField = [] }
    }

    /// Some face has a slider moved.
    public var hasFaceEdits: Bool { faces.contains { !$0.settings.isNeutral } }
    /// Some node frozen.
    public var hasFreeze: Bool { freeze.contains { $0 != 0 } }

    /// The largest offset, document px.
    public var maxOffset: Double {
        var m: Float = 0
        var i = 0
        let offsets = effectiveOffsets
        while i < offsets.count {
            let d = offsets[i] * offsets[i] + offsets[i + 1] * offsets[i + 1]
            if d > m { m = d }
            i += 2
        }
        return Double(m.squareRoot())
    }

    /// Node (i, j)'s position, document px within the mesh.
    public func node(_ i: Int, _ j: Int) -> CGPoint { CGPoint(x: Double(i) * cellWidth, y: Double(j) * cellHeight) }

    /// Node (i, j)'s offset (brushes and faces together).
    public func offset(_ i: Int, _ j: Int) -> CGVector {
        let k = (j * cols + i) * 2
        let n = (j * cols + i)
        guard !faceField.isEmpty else { return CGVector(dx: Double(offsets[k]), dy: Double(offsets[k + 1])) }
        let bx = offsets[k], by = offsets[k + 1]
        let f = Self.sample(faceField, cols, rows, Float(i) + bx / Float(cellWidth), Float(j) + by / Float(cellHeight))
        let thaw = 1 - Float(freeze[n]) / 255
        return CGVector(dx: Double(bx + f.0 * thaw), dy: Double(by + f.1 * thaw))
    }

    public func frozen(_ i: Int, _ j: Int) -> Double { Double(freeze[j * cols + i]) / 255 }

    /// The offset at `p` (document px within the mesh), interpolated; the edge's beyond the mesh.
    public func displacement(at p: CGPoint) -> CGVector {
        let b = Self.sample(offsets, cols, rows, Float(p.x / cellWidth), Float(p.y / cellHeight))
        guard !faceField.isEmpty else { return CGVector(dx: Double(b.0), dy: Double(b.1)) }
        let s = CGPoint(x: p.x + Double(b.0), y: p.y + Double(b.1))
        let f = Self.sample(faceField, cols, rows, Float(s.x / cellWidth), Float(s.y / cellHeight))
        let thaw = Float(1 - frozen(at: p))
        return CGVector(dx: Double(b.0 + f.0 * thaw), dy: Double(b.1 + f.1 * thaw))
    }

    /// Where the content that was at `p` shows now (mesh px): the inverse of `source(of:)`, solved
    /// by fixed-point iteration (handles and tests; exact enough for gentle distortions).
    public func destination(of p: CGPoint) -> CGPoint {
        var q = p
        for _ in 0..<40 {
            let d = displacement(at: q)
            let n = CGPoint(x: p.x - d.dx, y: p.y - d.dy)
            let e = hypot(n.x - q.x, n.y - q.y)
            q = CGPoint(x: q.x + (n.x - q.x) * 0.7, y: q.y + (n.y - q.y) * 0.7)
            if e < 0.01 { break }
        }
        return q
    }

    /// Where the content shown at `p` comes from (document px within the mesh).
    public func source(of p: CGPoint) -> CGPoint {
        let d = displacement(at: p)
        return CGPoint(x: p.x + d.dx, y: p.y + d.dy)
    }

    /// The frozen amount (0…1) at `p`.
    public func frozen(at p: CGPoint) -> Double {
        let fx = min(max(p.x / cellWidth, 0), Double(cols - 1)), fy = min(max(p.y / cellHeight, 0), Double(rows - 1))
        let i = min(Int(fx), cols - 2), j = min(Int(fy), rows - 2)
        let tx = fx - Double(i), ty = fy - Double(j)
        let a = frozen(i, j) * (1 - tx) + frozen(i + 1, j) * tx
        let b = frozen(i, j + 1) * (1 - tx) + frozen(i + 1, j + 1) * tx
        return a * (1 - ty) + b * ty
    }

    /// Bilinear lookup in node units (clamped to the mesh).
    @inline(__always)
    static func sample(_ o: [Float], _ cols: Int, _ rows: Int, _ x: Float, _ y: Float) -> (Float, Float) {
        let fx = min(max(x, 0), Float(cols - 1)), fy = min(max(y, 0), Float(rows - 1))
        let i = min(Int(fx), cols - 2), j = min(Int(fy), rows - 2)
        let tx = fx - Float(i), ty = fy - Float(j)
        let k00 = (j * cols + i) * 2, k10 = k00 + 2, k01 = k00 + cols * 2, k11 = k01 + 2
        let ax = o[k00] + (o[k10] - o[k00]) * tx, ay = o[k00 + 1] + (o[k10 + 1] - o[k00 + 1]) * tx
        let bx = o[k01] + (o[k11] - o[k01]) * tx, by = o[k01 + 1] + (o[k11 + 1] - o[k01 + 1]) * tx
        return (ax + (bx - ax) * ty, ay + (by - ay) * ty)
    }

    /// "120×80 nodes, up to 34 px" for lists and the CLI.
    public var summary: String {
        let m = maxOffset
        let moved = isIdentity ? "no distortion" : "up to \(m < 10 ? String(format: "%.1f", m) : String(Int(m.rounded()))) px"
        let faceEdits = faces.filter { !$0.settings.isNeutral }.count
        return "\(cols)×\(rows) mesh, \(moved)" + (hasFreeze ? ", frozen areas" : "")
            + (faceEdits > 0 ? ", \(faceEdits) face\(faceEdits == 1 ? "" : "s") reshaped" : "")
    }

    // MARK: Brush tools

    /// One dab of `tool` at `p` (document px within the mesh). `delta` is how far the pointer
    /// moved since the last dab (Forward Warp, Push Left); the other tools act by the brush's
    /// Rate, once per dab or tick. `alt`: Twirl counter-clockwise, Push right.
    public mutating func dab(_ tool: LiquifyTool, at p: CGPoint, delta: CGVector = .zero, brush: LiquifyBrush, alt: Bool = false) {
        let R = max(brush.size / 2, 0.5)
        let pressure = min(max(brush.pressure, 0), 100) / 100
        let rate = min(max(brush.rate, 0), 100) / 100
        switch tool {
        case .forwardWarp:
            guard delta.dx != 0 || delta.dy != 0 else { return }
            compose(at: p, radius: R, brush: brush) { q, w in
                CGPoint(x: q.x - delta.dx * w * pressure, y: q.y - delta.dy * w * pressure)
            }
        case .pushLeft:
            guard delta.dx != 0 || delta.dy != 0 else { return }
            // pixels move to the left of the stroke (dragging up pushes left); ⌥ pushes right
            let s = (alt ? -1.0 : 1.0) * pressure
            let side = CGVector(dx: delta.dy * s, dy: -delta.dx * s)
            compose(at: p, radius: R, brush: brush) { q, w in
                CGPoint(x: q.x - side.dx * w, y: q.y - side.dy * w)
            }
        case .twirlClockwise:
            let a = (alt ? -1.0 : 1.0) * 0.08 * rate * pressure
            compose(at: p, radius: R, brush: brush) { q, w in
                let t = -a * w
                let dx = q.x - p.x, dy = q.y - p.y
                return CGPoint(x: p.x + dx * cos(t) - dy * sin(t), y: p.y + dx * sin(t) + dy * cos(t))
            }
        case .pucker, .bloat:
            let k = (tool == .pucker ? 1.0 : -1.0) * 0.06 * rate * pressure * (alt ? -1 : 1)
            compose(at: p, radius: R, brush: brush) { q, w in
                let f = 1 + k * w
                return CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f)
            }
        case .reconstruct:
            let k = 0.25 * rate * pressure
            for (idx, w, _) in under(p, radius: R, brush: brush) {
                let f = Float(max(0, 1 - k * w))
                offsets[idx] *= f; offsets[idx + 1] *= f
            }
        case .smooth:
            let old = offsets
            let k = 0.5 * rate * pressure
            for (idx, w, ij) in under(p, radius: R, brush: brush) {
                var sx: Float = 0, sy: Float = 0, n: Float = 0
                for jj in max(ij.1 - 1, 0)...min(ij.1 + 1, rows - 1) {
                    for ii in max(ij.0 - 1, 0)...min(ij.0 + 1, cols - 1) {
                        let m = (jj * cols + ii) * 2
                        sx += old[m]; sy += old[m + 1]; n += 1
                    }
                }
                let t = Float(min(k * w, 1))
                offsets[idx] += (sx / n - old[idx]) * t
                offsets[idx + 1] += (sy / n - old[idx + 1]) * t
            }
        case .freezeMask, .thawMask:
            let target: Double = tool == .freezeMask ? 255 : 0
            let R2 = R * R
            let (i0, i1, j0, j1) = range(p, R)
            guard i0 <= i1, j0 <= j1 else { return }
            for j in j0...j1 {
                for i in i0...i1 {
                    let q = node(i, j)
                    let d2 = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
                    guard d2 < R2 else { continue }
                    let w = brush.falloff(d2.squareRoot() / R) * pressure
                    let k = j * cols + i
                    let v = Double(freeze[k])
                    freeze[k] = UInt8(min(max((v + (target - v) * w).rounded(), 0), 255))
                }
            }
            return
        case .face, .hand, .zoom:
            return
        }
        if brush.pinEdges { pinEdges() }
    }

    /// A stroke from `a` to `b`: dabs no more than a quarter of the brush apart, so a fast drag
    /// moves as smoothly as a slow one.
    public mutating func stroke(_ tool: LiquifyTool, from a: CGPoint, to b: CGPoint, brush: LiquifyBrush, alt: Bool = false) {
        let d = hypot(b.x - a.x, b.y - a.y)
        let n = max(1, Int((d / max(brush.size * 0.25, 1)).rounded(.up)))
        var last = a
        for s in 1...n {
            let t = Double(s) / Double(n)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            // Forward Warp and Push dab where the pointer was (they drag what's under it)
            let at = tool == .forwardWarp || tool == .pushLeft ? last : p
            dab(tool, at: at, delta: CGVector(dx: p.x - last.x, dy: p.y - last.y), brush: brush, alt: alt)
            last = p
        }
    }

    /// The nodes within `radius` of `p` as index ranges.
    private func range(_ p: CGPoint, _ R: Double) -> (Int, Int, Int, Int) {
        let i0 = max(0, Int(((p.x - R) / cellWidth).rounded(.down))), i1 = min(cols - 1, Int(((p.x + R) / cellWidth).rounded(.up)))
        let j0 = max(0, Int(((p.y - R) / cellHeight).rounded(.down))), j1 = min(rows - 1, Int(((p.y + R) / cellHeight).rounded(.up)))
        return (i0, i1, j0, j1)
    }

    /// The nodes under the brush: (offset index, weight, (i, j)), the weight already reduced by
    /// the freeze mask.
    private func under(_ p: CGPoint, radius R: Double, brush: LiquifyBrush) -> [(Int, Double, (Int, Int))] {
        let (i0, i1, j0, j1) = range(p, R)
        guard i0 <= i1, j0 <= j1 else { return [] }
        var out: [(Int, Double, (Int, Int))] = []
        let R2 = R * R
        for j in j0...j1 {
            for i in i0...i1 {
                let q = node(i, j)
                let d2 = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
                guard d2 < R2 else { continue }
                let w = brush.falloff(d2.squareRoot() / R) * (1 - Double(freeze[j * cols + i]) / 255)
                guard w > 0 else { continue }
                out.append(((j * cols + i) * 2, w, (i, j)))
            }
        }
        return out
    }

    /// The new picture at node q shows what the old one showed at `map(q, weight)`: the offset
    /// becomes map(q) − q + old offset there (composition of the brush with the mesh).
    private mutating func compose(at p: CGPoint, radius R: Double, brush: LiquifyBrush, _ map: (CGPoint, Double) -> CGPoint) {
        let old = offsets
        let cw = Float(cellWidth), ch = Float(cellHeight)
        for (idx, w, ij) in under(p, radius: R, brush: brush) {
            let q = node(ij.0, ij.1)
            let m = map(q, w)
            let o = Self.sample(old, cols, rows, Float(m.x) / cw, Float(m.y) / ch)
            offsets[idx] = Float(m.x - q.x) + o.0
            offsets[idx + 1] = Float(m.y - q.y) + o.1
        }
    }

    // MARK: Whole-mesh commands

    /// Properties ▸ Reconstruct: back toward the original by `amount` (0…100 %), frozen areas kept.
    public mutating func reconstruct(amount: Double) {
        let a = min(max(amount, 0), 100) / 100
        for k in 0..<nodeCount {
            let f = Float(1 - a * (1 - Double(freeze[k]) / 255))
            offsets[k * 2] *= f; offsets[k * 2 + 1] *= f
        }
    }

    /// Restore All: every distortion gone, frozen areas too (as in Photoshop), the faces' sliders
    /// back to 0.
    public mutating func restoreAll() {
        offsets = Array(repeating: 0, count: offsets.count)
        for i in faces.indices { faces[i].settings.reset() }
    }

    /// Pin Edges: the border nodes back in place.
    public mutating func pinEdges() {
        for i in 0..<cols {
            for j in [0, rows - 1] { let k = (j * cols + i) * 2; offsets[k] = 0; offsets[k + 1] = 0 }
        }
        for j in 0..<rows {
            for i in [0, cols - 1] { let k = (j * cols + i) * 2; offsets[k] = 0; offsets[k + 1] = 0 }
        }
    }

    /// Mask Options: None (thaw all), Mask All (freeze all), Invert.
    public mutating func freezeAll() { freeze = Array(repeating: 255, count: nodeCount) }
    public mutating func thawAll() { freeze = Array(repeating: 0, count: nodeCount) }
    public mutating func invertFreeze() { freeze = freeze.map { 255 - $0 } }

    /// Mask Options with a source (a selection, the layer's transparency or its layer mask) as a
    /// value per node (0…255): Replace Selection, Add to Selection, Subtract from Selection,
    /// Intersect with Selection, Invert Selection (inverts the frozen mask where the source is).
    public mutating func combineFreeze(_ source: [UInt8], _ op: LiquifyMaskOp) {
        guard source.count == freeze.count else { return }
        for k in freeze.indices {
            let f = Int(freeze[k]), s = Int(source[k])
            let v: Int
            switch op {
            case .replace: v = s
            case .add: v = max(f, s)
            case .subtract: v = f * (255 - s) / 255
            case .intersect: v = min(f, s)
            case .invert: v = (f * (255 - s) + (255 - f) * s) / 255
            }
            freeze[k] = UInt8(min(max(v, 0), 255))
        }
    }

    /// Replaces the freeze mask outright (Reset, tests).
    public mutating func setFreeze(_ values: [UInt8]) { if values.count == freeze.count { freeze = values } }

    /// The distortion with the faces' sliders baked into the brush offsets (Save Mesh, Load Last
    /// Mesh): the faces stay, their sliders back to 0.
    public func baked() -> LiquifyMesh {
        var m = self
        m.offsets = effectiveOffsets
        for i in m.faces.indices { m.faces[i].settings.reset() }
        return m
    }

    /// `other`'s distortion laid onto this mesh's grid and size (Load Mesh: a mesh saved from
    /// another image is stretched to this layer, as Photoshop does): this mesh's freeze mask and
    /// faces stay, their sliders back to 0.
    public func loading(_ other: LiquifyMesh) -> LiquifyMesh {
        var m = self
        let src = other.effectiveOffsets
        let sx = Float(other.width / width), sy = Float(other.height / height)
        let fx = Float(other.cols - 1) / Float(cols - 1), fy = Float(other.rows - 1) / Float(rows - 1)
        for j in 0..<rows {
            for i in 0..<cols {
                let v = Self.sample(src, other.cols, other.rows, Float(i) * fx, Float(j) * fy)
                let k = (j * cols + i) * 2
                m.offsets[k] = v.0 / sx; m.offsets[k + 1] = v.1 / sy
            }
        }
        for i in m.faces.indices { m.faces[i].settings.reset() }
        return m
    }

    /// Sets one node's offset (tests, the CLI's raw edits).
    public mutating func setOffset(_ i: Int, _ j: Int, _ v: CGVector) {
        let k = (j * cols + i) * 2
        offsets[k] = Float(v.dx); offsets[k + 1] = Float(v.dy)
    }
}

/// Mask Options' five combine buttons.
public enum LiquifyMaskOp: String, CaseIterable, Sendable {
    case replace, add, subtract, intersect, invert
    public var label: String {
        switch self {
        case .replace: "Replace Selection"
        case .add: "Add to Selection"
        case .subtract: "Subtract from Selection"
        case .intersect: "Intersect with Selection"
        case .invert: "Invert Selection"
        }
    }
    public static func named(_ s: String) -> LiquifyMaskOp? {
        let k = s.lowercased()
        return allCases.first { $0.rawValue == k || $0.label.lowercased() == k } ?? (k == "new" ? .replace : nil)
    }
}

/// What Mask Options take a mask from (each button's menu).
public enum LiquifyMaskSource: String, CaseIterable, Sendable {
    case selection, transparency, layerMask
    public var label: String {
        switch self {
        case .selection: "Selection"
        case .transparency: "Transparency"
        case .layerMask: "Layer Mask"
        }
    }
    public static func named(_ s: String) -> LiquifyMaskSource? {
        let k = s.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        return allCases.first { $0.rawValue.lowercased() == k } ?? (k == "alpha" ? .transparency : k == "mask" ? .layerMask : nil)
    }
}

// MARK: - Coding: compact (zlib-compressed floats, base64) and lenient

extension LiquifyMesh: Codable {
    private enum Keys: String, CodingKey { case cols, rows, width, height, offsets, freeze, faces }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let w = (try? c.decodeIfPresent(Double.self, forKey: .width)) ?? 1
        let h = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 1
        self.init(width: w, height: h)
        let cs = (try? c.decodeIfPresent(Int.self, forKey: .cols)) ?? cols
        let rs = (try? c.decodeIfPresent(Int.self, forKey: .rows)) ?? rows
        guard (2...Self.maxNodes).contains(cs), (2...Self.maxNodes).contains(rs) else { return }   // bad grid: identity
        cols = cs; rows = rs
        offsets = Array(repeating: 0, count: cs * rs * 2)
        freeze = Array(repeating: 0, count: cs * rs)
        if let s = try? c.decodeIfPresent(String.self, forKey: .offsets), let d = Self.unpack(s, count: offsets.count * 4) {
            let v = d.withUnsafeBytes { raw in (0..<offsets.count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
            offsets = v.map { $0.isFinite ? $0 : 0 }
        }
        if let s = try? c.decodeIfPresent(String.self, forKey: .freeze), let d = Self.unpack(s, count: freeze.count) {
            freeze = [UInt8](d)
        }
        faces = (try? c.decodeIfPresent([LiquifyFace].self, forKey: .faces)) ?? []
        updateFaceField()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(cols, forKey: .cols)
        try c.encode(rows, forKey: .rows)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        if !isIdentity {
            var d = Data(capacity: offsets.count * 4)
            for v in offsets { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
            try c.encode(Self.pack(d), forKey: .offsets)
        }
        if hasFreeze { try c.encode(Self.pack(Data(freeze)), forKey: .freeze) }
        if !faces.isEmpty { try c.encode(faces, forKey: .faces) }
    }

    static func pack(_ d: Data) -> String {
        ((try? (d as NSData).compressed(using: .zlib)) as Data? ?? d).base64EncodedString()
    }

    /// The `count` bytes packed in `s`; nil when it holds any other number (a small file can unpack to gigabytes).
    static func unpack(_ s: String, count: Int) -> Data? {
        guard let d = Data(base64Encoded: s), !d.isEmpty, count > 0 else { return nil }
        var out = Data(count: count + 1)
        let n = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, count + 1,
                                                          $0.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB) }
        }
        return n == count ? out.prefix(count) : nil
    }
}
