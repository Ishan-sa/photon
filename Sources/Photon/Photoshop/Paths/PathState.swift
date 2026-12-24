import AppKit
import Observation
import PhotonCore
import SwiftUI

// Owner: paths agent. Which path the Pen tools edit, the per-document path selection, and the
// path tools' options.

/// The path the Pen tools and the Paths panel act on.
enum PathTarget: Equatable {
    /// The Work Path (where the Pen draws until it is saved).
    case work
    /// A saved path in the Paths panel.
    case saved(UUID)
    /// The active layer's vector mask (Photoshop edits it in place when it's targeted).
    case vectorMask(UUID)
    /// A shape layer's path (shapes agent): the target while the shape layer is active.
    case shape(UUID)
    /// A text layer's own path: what its type runs along or fills (Type/TypeOnPath.swift).
    case type(UUID)

    /// Paths that live on a layer: drags edit the document live so the layer re-renders.
    var isLayerPath: Bool {
        switch self {
        case .vectorMask, .shape, .type: true
        default: false
        }
    }
}

/// Per-document state of the path tools (not part of the document file).
@MainActor @Observable
final class PathToolState {
    private static var byDocument: [UUID: PathToolState] = [:]
    static func of(_ doc: DocumentModel) -> PathToolState {
        if let s = byDocument[doc.id] { return s }
        let s = PathToolState()
        byDocument[doc.id] = s
        return s
    }

    /// The active layer's vector mask is targeted (Paths panel row, or Layers' vector mask thumbnail).
    var vectorMaskTargeted = false
    /// Paths panel: no path selected, so nothing is outlined and the Pen starts a new Work Path.
    var deselected = false
    /// Path Selection: whole subpaths selected.
    var selectedSubpaths: Set<Int> = []
    /// Direct Selection / Pen: selected anchors.
    var selectedAnchors: Set<PathAnchorRef> = []
    /// The open subpath the Pen is adding to (nil = the next click starts a new one).
    var drawing: Int?
    /// The path as it is while a drag is under way (canvas px); drawn instead of the stored one.
    var preview: VectorPath?
    /// Pointer over the canvas (canvas px), for the Pen's rubber band.
    var hover: CGPoint?
    /// What the pointer is over, for the cursor and the hover highlight.
    var hoverHit: PathHit?
    /// Path/Direct Selection marquee, view points.
    var marquee: CGRect?
    /// Freeform Pen's points so far (canvas px).
    var freeform: [CGPoint] = []

    func clearSelection() { selectedSubpaths = []; selectedAnchors = [] }

    /// Drops selections that no longer exist (after undo, or another path became the target).
    func validate(_ p: VectorPath) {
        selectedSubpaths = selectedSubpaths.filter { p.subpaths.indices.contains($0) }
        selectedAnchors = selectedAnchors.filter { PathEditing.isValid($0, in: p) }
        if let d = drawing, !(p.subpaths.indices.contains(d) && !p.subpaths[d].closed) { drawing = nil }
    }
}

/// The path tools' options bar settings (shared by every document, like Photoshop's).
@MainActor @Observable
final class PathOptions {
    static let shared = PathOptions()
    /// How the next component combines with the path (Photoshop's Path Operations).
    var operation: PathOperation = .combine
    /// Pen: hovering a segment adds an anchor, an anchor deletes it.
    var autoAddDelete = true
    /// Pen: preview the next segment as the pointer moves.
    var rubberBand = true
    /// Freeform Pen's Curve Fit, screen px.
    var curveFit: Double = 2
}

extension PathOperation {
    var label: String {
        switch self {
        case .combine: "Combine Shapes"
        case .subtract: "Subtract Front Shape"
        case .intersect: "Intersect Shape Areas"
        case .exclude: "Exclude Overlapping Shapes"
        }
    }
    var symbol: String {
        switch self {
        case .combine: "plus.square.on.square"
        case .subtract: "minus.square"
        case .intersect: "square.on.square.intersection.dashed"
        case .exclude: "square.on.square.dashed"
        }
    }
}

// MARK: - The target path

extension DocumentModel {
    var pathState: PathToolState { PathToolState.of(self) }

    /// True while the active layer's vector mask is what the path tools edit. The Layers panel's
    /// vector mask thumbnail sets this.
    var targetsVectorMask: Bool {
        get { pathState.vectorMaskTargeted && activeLayer?.vectorMask != nil }
        set {
            pathState.vectorMaskTargeted = newValue
            if newValue { pathState.deselected = false; pathState.clearSelection(); pathState.drawing = nil }
        }
    }

    var pathTarget: PathTarget {
        if pathState.vectorMaskTargeted, let l = activeLayer, l.vectorMask != nil { return .vectorMask(l.id) }
        if let l = activeLayer, case .shape = l.content, shapeState.pathDeselected != l.id { return .shape(l.id) }
        if let l = activeLayer, case .text(let t) = l.content, t.path != nil, shapeState.pathDeselected != l.id { return .type(l.id) }
        if let id = activePathID, document.paths.contains(where: { $0.id == id }) { return .saved(id) }
        return .work
    }

    /// The targeted path in canvas px (empty when there is none yet).
    var targetPath: VectorPath { Self.path(pathTarget, in: document) ?? VectorPath() }

    /// The path shown on the canvas: the drag in progress, else the target (nothing once deselected).
    var displayedPath: VectorPath? {
        if let p = pathState.preview { return p }
        if pathState.deselected, pathTarget == .work { return nil }
        return Self.path(pathTarget, in: document)
    }

    /// Name for the Paths panel and menus.
    func pathName(_ t: PathTarget) -> String {
        switch t {
        case .work: "Work Path"
        case .saved(let id): document.paths.first { $0.id == id }?.name ?? "Path"
        case .vectorMask(let id): "\(document.layer(id)?.name ?? "Layer") Vector Mask"
        case .shape(let id): "\(document.layer(id)?.name ?? "Shape") Shape Path"
        case .type(let id): "\(document.layer(id)?.name ?? "Type") Type Path"
        }
    }

    static func path(_ t: PathTarget, in d: PhotonDocument) -> VectorPath? {
        switch t {
        case .work: d.workPath
        case .saved(let id): d.paths.first { $0.id == id }?.path
        case .vectorMask(let id): d.layer(id).flatMap { PathEditing.canvasPath(ofVectorMaskOf: $0, in: d) }
        case .shape(let id): if case .shape(let s)? = d.layer(id)?.content { ShapeGeometry.canvasPath(s) } else { nil }
        case .type(let id): if case .text(let x)? = d.layer(id)?.content { x.canvasPath } else { nil }
        }
    }

    /// Stores `p` (canvas px) as the target path.
    static func setPath(_ p: VectorPath, _ t: PathTarget, in d: inout PhotonDocument) {
        switch t {
        case .work:
            d.workPath = p
        case .saved(let id):
            if let i = d.paths.firstIndex(where: { $0.id == id }) { d.paths[i].path = p }
        case .vectorMask(let id):
            guard let l = d.layer(id) else { return }
            var vm = PathEditing.vectorMask(canvasPath: p, for: l, in: d)
            // Reveal All is an empty path shown inverted; the first component drawn into it
            // reveals inside it (a Subtract one hides inside it instead).
            if let old = l.vectorMask, old.path.isEmpty, old.invert, let first = p.subpaths.first, !first.nodes.isEmpty {
                vm.invert = first.operation == .subtract
                for i in vm.path.subpaths.indices { vm.path.subpaths[i].operation = i == 0 ? .combine : vm.path.subpaths[i].operation }
            }
            d.update(id) { $0.vectorMask = vm }
        case .shape(let id):
            ShapeGeometry.update(id, in: &d) { ShapeGeometry.setCanvasPath(p, on: &$0) }
        case .type(let id):
            // the text follows its path
            guard TextPath.usable(p), case .text(var x)? = d.layer(id)?.content else { return }
            x.setCanvasPath(p)
            d.update(id) { $0.content = .text(x) }
        }
    }

    /// One History step changing the target path.
    func editTargetPath(label: String, _ body: (inout VectorPath) -> Void) {
        let t = pathTarget
        var p = targetPath
        body(&p)
        guard shapeEditAllowed(p, t) else { return }          // shapes agent: live shape → path asks first
        change(label: label) { d in Self.setPath(p, t, in: &d) }
        pathState.deselected = false
        pathState.validate(targetPath)
    }

    // Drags: the path follows the pointer in `preview` (vector masks also live on the canvas) and
    // lands as one History step when the drag ends.

    func beginPathDrag(label: String) {
        pathState.preview = targetPath
        beginShapePathDrag()
        if pathTarget.isLayerPath { beginGesture(label: label) }
    }

    func updatePathDrag(_ p: VectorPath) {
        pathState.preview = p
        if pathTarget.isLayerPath { let t = pathTarget; live { d in Self.setPath(p, t, in: &d) } }
    }

    func endPathDrag(label: String) {
        guard let p = pathState.preview else { return }
        pathState.preview = nil
        if pathTarget.isLayerPath {
            let t = pathTarget
            if finishShapePathDrag(p) { live { d in Self.setPath(p, t, in: &d) } }
            endGesture(label: label)
        } else {
            let t = pathTarget
            change(label: label) { d in Self.setPath(p, t, in: &d) }
        }
        pathState.deselected = false
        pathState.validate(targetPath)
    }

    func cancelPathDrag() {
        pathState.preview = nil
        if pathTarget.isLayerPath { endGesture(label: "Edit Path") }
    }
}

// MARK: - View mapping

extension CanvasMapping {
    /// Canvas px → view points as an affine transform (paths drawn crisp at any zoom).
    var viewTransform: CGAffineTransform {
        CGAffineTransform(translationX: -canvasSize.width / 2, y: -canvasSize.height / 2)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: rotation))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
    }
}
