import AppKit
import PhotonCore

// Owner: transform agent. Free Transform's state: an affine box (move, scale, rotate) carrying a
// quad in the box's own space (Skew, Distort, Perspective), a movable reference point, and in
// Warp mode the layer's warp.

/// Edit ▸ Transform's modes: what a plain drag on a handle does (Free Transform uses modifiers).
enum TransformMode: String, CaseIterable {
    case free, scale, rotate, skew, distort, perspective, warp

    var title: String {
        switch self {
        case .free: "Free Transform"
        case .scale: "Scale"
        case .rotate: "Rotate"
        case .skew: "Skew"
        case .distort: "Distort"
        case .perspective: "Perspective"
        case .warp: "Warp"
        }
    }
}

/// Free Transform in progress (the box, handles, the layers being transformed and their start transforms).
struct TransformToolState {
    var session: FreeTransformSession?
    var isActive: Bool { session != nil }
}

struct FreeTransformSession {
    /// The placed layers that follow the box (groups expanded, locked ones left out).
    var layerIDs: [UUID]
    var startTransforms: [UUID: LayerTransform]
    /// Each layer's content size (px), measured once.
    var contentSizes: [UUID: CGSize] = [:]
    /// The box when Free Transform began.
    var startBox: TransformBox
    var box: TransformBox
    /// The quad's corners in the box's local space (top-left, top-right, bottom-right,
    /// bottom-left): the unit square until a corner is distorted.
    var startLocal: [CGPoint] = QuadGesture.square
    var local: [CGPoint] = QuadGesture.square
    /// Photoshop's reference point, box-local (0, 0 = the centre): the pivot for rotating and
    /// for ⌥-scaling, and what X / Y show.
    var reference: CGPoint = .zero
    var mode: TransformMode = .free
    /// Warp (one layer only): the warp being edited, set when Warp mode starts (see WarpTool.swift).
    var warp: LayerWarp?
    /// Warp cut the pixel layer down to its pixels; undone if the layer isn't changed after all.
    var trimmed = false
    /// Split Warp: the options bar's split button that's armed (the next click on the warp splits there).
    var warpSplit: WarpSplitKind?
    /// The document before, for Esc.
    var before: PhotonDocument
    var drag: Drag?

    enum Drag {
        case move(from: CGPoint, box: TransformBox)
        case scale(TransformBox.Handle, from: CGPoint, box: TransformBox)
        case rotate(from: CGPoint, box: TransformBox, pivot: CGPoint)
        case distort(TransformBox.Handle, from: CGPoint, local: [CGPoint])
        case skew(TransformBox.Handle, from: CGPoint, local: [CGPoint])
        case perspective(corner: Int, from: CGPoint, local: [CGPoint])
        case reference(from: CGPoint, start: CGPoint)
        // Warp: a control point (a corner carries its handles), the surface at (u, v), a preset's bend handle
        case warpPoint(Int, from: CGPoint, start: WarpMesh)
        case warpSurface(u: Double, v: Double, from: CGPoint, start: WarpMesh)
        case warpBend(from: CGPoint, start: LayerWarp)
    }

    init(layerIDs: [UUID], startTransforms: [UUID: LayerTransform], startBox: TransformBox, box: TransformBox, before: PhotonDocument) {
        self.layerIDs = layerIDs; self.startTransforms = startTransforms; self.startBox = startBox; self.box = box; self.before = before
    }

    /// The quad on the canvas now / at the start.
    var quad: [CGPoint] { local.map(box.point) }
    var startQuad: [CGPoint] { startLocal.map(startBox.point) }
    var isDistorted: Bool { !QuadGesture.isSquare(local, tolerance: 1e-7) }
    var referencePoint: CGPoint { box.point(reference) }

    /// Start → now on the canvas (projective once distorted).
    var homography: Matrix3? { Matrix3.quad(startQuad, to: quad) }
    /// The affine part (the box's own change).
    var map: CGAffineTransform { box.map(from: startBox) }

    /// Nothing has moved, to a thousandth of a pixel.
    var isWhereItBegan: Bool { zip(quad, startQuad).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-3 } }

    /// Box width / height in px (for comparing drag directions).
    var aspect: Double { abs(box.width) / max(abs(box.height), 1e-9) }

    func handle(at p: CGPoint, radius: Double) -> TransformBox.Handle? {
        QuadGesture.handle(at: p, in: quad, radius: radius)
    }

    func contains(_ p: CGPoint) -> Bool { Quad.contains(quad, p) }

    /// A canvas-px drag delta in the box's local units.
    func localDelta(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let p = box.local(a), q = box.local(b)
        return CGPoint(x: q.x - p.x, y: q.y - p.y)
    }
}

/// Edit ▸ Transform ▸ Again (⇧⌘T): the last committed transform, as a shape change about the
/// box's centre plus a move, so it repeats about the new selection's centre.
@MainActor enum TransformAgain {
    struct Recipe {
        /// Fixes the origin: the change of shape (scale, rotation, skew, perspective) about the centre.
        var shape: Matrix3
        var move: CGPoint
    }
    static var last: Recipe?

    static func record(_ s: FreeTransformSession) {
        guard let H = s.homography else { return }
        let c0 = s.startBox.center
        guard let c1 = H.map(c0) else { return }
        let K = Matrix3.translate(-Double(c1.x), -Double(c1.y)) * H * Matrix3.translate(Double(c0.x), Double(c0.y))
        if K.normalized.isApproximatelyIdentity(1e-9), hypot(c1.x - c0.x, c1.y - c0.y) < 1e-9 { return }
        last = Recipe(shape: K, move: CGPoint(x: c1.x - c0.x, y: c1.y - c0.y))
    }

    /// The canvas map that repeats the recipe on a selection centred at `c`.
    static func map(centre c: CGPoint) -> Matrix3? {
        guard let r = last else { return nil }
        return Matrix3.translate(Double(c.x + r.move.x), Double(c.y + r.move.y)) * r.shape * Matrix3.translate(-Double(c.x), -Double(c.y))
    }
}
