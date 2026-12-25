import AppKit
import PhotonCore
import SwiftUI

// Owner: transform agent. Move tool, Free Transform (⌘T) with Skew / Distort / Perspective,
// Edit ▸ Transform's modes and Transform Again (⇧⌘T), nudges, align/distribute.
// The session model is in Transform/FreeTransformSession.swift.

/// The Move tool's own settings (the options bar shows them).
@MainActor @Observable final class MoveToolSettings {
    static let shared = MoveToolSettings()
    /// Align To: the canvas instead of the selected layers' own box.
    var alignToCanvas = false
    /// Photoshop's "Show Transform Controls": the selected layers' box with handles; dragging a
    /// handle starts Free Transform.
    static var showTransformControls: Bool {
        get { UserDefaults.standard.object(forKey: "ps.showTransformControls") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ps.showTransformControls") }
    }
}

/// Hit radius for handles, in canvas px (8 view points at the current zoom).
@MainActor func handleRadius(_ doc: DocumentModel) -> Double { 8 / Double(max(doc.viewScale, 0.0001)) }

final class MoveToolHandler: CanvasToolHandler {
    static let shared = MoveToolHandler()

    private var startPoint = CGPoint.zero
    private var startTransforms: [UUID: LayerTransform] = [:]
    /// Selected artboards' rectangles at mouse-down: they move with their layers (Artboards/).
    private var startArtboards: [UUID: CGRect] = [:]
    /// The moved layers' box at mouse-down, for View ▸ Snap (shortcuts agent).
    private var snapBox: CGRect?
    /// The layers that stay where they are, for Smart Guides and Snap To ▸ Layers.
    private var others: [CGRect] = []
    /// ⌥-drag: how far the copy is from the original shows.
    private var copying = false
    /// The drag went to a transform handle: Free Transform handles it.
    private var forwarding = false
    /// The drag moves selected pixels (Pixels/SelectedPixels.swift).
    private var movingPixels = false
    /// The drag moves the selected alpha channels, or a layer mask by itself (Channels/ChannelMove.swift).
    private var movingChannels = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        NudgeBurst.finish(doc)
        forwarding = false
        movingChannels = doc.movesGreys
        // Auto-Select (⌘ flips it) still picks another layer under the pointer
        if let id = doc.movingMask, session.autoSelect != e.modifiers.contains(.command), let hit = doc.layerHit(e.point), hit != id { movingChannels = false }
        if movingChannels { ChannelMove.shared.begin(e.point, duplicate: e.modifiers.contains(.option), doc: doc); return }
        // A handle of the transform controls: switch to Free Transform for this drag.
        if MoveToolSettings.showTransformControls, let q = controlsQuad(doc),
           QuadGesture.handle(at: e.point, in: q, radius: handleRadius(doc)) != nil {
            doc.beginFreeTransform()
            if doc.transformState.isActive {
                forwarding = true
                TransformToolHandler.shared.down(e, doc: doc, session: session)
                return
            }
        }
        // With a selection, a drag inside it moves the active layer's selected pixels (⌥ copies them)
        movingPixels = false
        if SelectedPixels.shared.begin(e.point, duplicate: e.modifiers.contains(.option), doc: doc) {
            movingPixels = true
            startTransforms = [:]
            startArtboards = [:]
            return
        }
        // Auto-Select (⌘ flips it for this drag): pick the layer under the pointer.
        if session.autoSelect != e.modifiers.contains(.command) {
            guard let hit = doc.layerHit(e.point) else { startTransforms = [:]; startArtboards = [:]; return }
            if e.modifiers.contains(.shift) {
                if !doc.selectedLayerIDs.contains(hit) { doc.selectedLayerIDs.append(hit) }
            } else if !doc.selectedLayerIDs.contains(hit) {
                doc.activeLayerID = hit
            }
        }
        copying = e.modifiers.contains(.option)
        if copying { doc.duplicateSelected() }   // ⌥-drag copies, then moves the copies
        startPoint = e.point
        let ids = doc.document.movableLayers(for: doc.selectedLayerIDs)
        startTransforms = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            doc.document.layer(id)?.content.transform.map { (id, $0) }
        })
        startArtboards = Dictionary(uniqueKeysWithValues: doc.document.movableArtboards(for: doc.selectedLayerIDs).compactMap { id in
            doc.document.layer(id)?.artboardRect.map { (id, $0) }
        })
        if !startTransforms.isEmpty || !startArtboards.isEmpty { doc.beginGesture(label: "Move") }
        snapBox = doc.movingBox
        others = doc.smartGuideBoxes(moving: doc.movingLayers)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if forwarding { TransformToolHandler.shared.drag(e, doc: doc, session: session); return }
        if movingChannels { ChannelMove.shared.drag(to: e.point, shift: e.modifiers.contains(.shift), doc: doc); return }
        if movingPixels { SelectedPixels.shared.drag(to: e.point, shift: e.modifiers.contains(.shift), doc: doc); return }
        guard !startTransforms.isEmpty || !startArtboards.isEmpty else { return }
        var d = CGPoint(x: e.point.x - startPoint.x, y: e.point.y - startPoint.y)
        let shift = e.modifiers.contains(.shift)
        if shift { d = constrainTo45(d) }
        d = PSSnap.delta(d, box: snapBox, doc: doc, boxes: others, shift: shift)
        let starts = startTransforms, boards = startArtboards
        if !boards.isEmpty { d = CGPoint(x: d.x.rounded(), y: d.y.rounded()) }        // artboards stay on whole pixels
        doc.live { doc in
            for (id, t) in starts {
                var u = t; u.x += Double(d.x); u.y += Double(d.y)
                doc.update(id) { $0.content.transform = u }
            }
            for (id, r) in boards { doc.update(id) { $0.artboard?.rect = r.offsetBy(dx: d.x, dy: d.y) } }
        }
        let now = snapBox?.offsetBy(dx: d.x, dy: d.y)
        PSSnap.show(now, doc: doc, boxes: others,
                    extra: copying ? snapBox.map { SmartGuides.distances(from: $0, to: $0.offsetBy(dx: d.x, dy: d.y), insides: false) } ?? [] : [])
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if forwarding {
            TransformToolHandler.shared.up(e, doc: doc, session: session)
            forwarding = false
            return
        }
        if movingChannels { movingChannels = false; ChannelMove.shared.end(doc); return }
        if movingPixels { movingPixels = false; SelectedPixels.shared.end(doc: doc); return }
        guard !startTransforms.isEmpty || !startArtboards.isEmpty else { return }
        if !startArtboards.isEmpty { doc.growCanvasForArtboards() }      // the canvas grows around moved artboards
        startTransforms = [:]
        startArtboards = [:]
        doc.endGesture(label: "Move")
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let (dx, dy) = arrowDelta(event) else { return false }
        if doc.movesGreys, !doc.transformState.isActive {
            ChannelMove.shared.nudge(dx: dx, dy: dy, duplicate: event.modifierFlags.contains(.option), doc: doc)
            return true
        }
        // with a selection: the selected pixels (⌥ copies them first)
        if SelectedPixels.shared.nudge(dx: dx, dy: dy, duplicate: event.modifierFlags.contains(.option), doc: doc) { return true }
        doc.nudge(dx: dx, dy: dy)
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard MoveToolSettings.showTransformControls, let q = controlsQuad(doc) else { return nil }
        return AnyView(quadOverlay(q, mapping))
    }

    /// ⌘ held over a layer: how far the selected layers are from it, or from the canvas's edges.
    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard let e, e.modifiers.contains(.command), !doc.movesGreys else { PSSnap.hide(doc); return }
        PSSnap.showDistances(from: doc.movingBox, at: e.point, moving: doc.movingLayers, doc: doc)
    }

    var cursor: NSCursor { PSCursors.cursor(.move) }

    /// The arrow with the move cross; ⌥ the double arrow (a drag copies); over a transform
    /// control's handle the resize arrow (dragging it starts Free Transform).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if MoveToolSettings.showTransformControls, let p = c.point, let q = controlsQuad(doc),
           let h = QuadGesture.handle(at: p, in: q, radius: handleRadius(doc)) {
            return PSCursors.cursor(.scale(angle: handleViewAngle(q, h, c.mapping) % 180))
        }
        return c.standard(.move)
    }

    /// The box the transform controls show: one layer's own (turned) box, or the union of several.
    func controlsBox(_ doc: DocumentModel) -> TransformBox? {
        doc.transformBoxForSelection()
    }

    /// The controls' outline: a distorted layer's own quad, else the box's corners.
    func controlsQuad(_ doc: DocumentModel) -> [CGPoint]? {
        if doc.movesGreys { return nil }
        let ids = doc.document.movableLayers(for: doc.selectedLayerIDs)
        if ids.count == 1, let l = doc.document.layer(ids[0]), l.content.transform?.isDistorted == true {
            return doc.document.corners(of: l)
        }
        return controlsBox(doc)?.corners
    }
}

/// Arrow keys → px (⇧ = 10).
func arrowDelta(_ event: NSEvent) -> (Double, Double)? {
    let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
    switch event.keyCode {
    case 123: return (-step, 0)
    case 124: return (step, 0)
    case 125: return (0, step)
    case 126: return (0, -step)
    default: return nil
    }
}

final class TransformToolHandler: CanvasToolHandler {
    static let shared = TransformToolHandler()
    /// The layers that stay where they are, for Smart Guides and Snap To ▸ Layers.
    private var others: [CGRect] = []

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard var s = doc.transformState.session else { return }
        if e.clickCount >= 2, s.contains(e.point) { doc.commitTransform(); return }   // double-click inside commits
        if s.mode == .warp {                                                          // Warp mode: WarpTool.swift
            WarpGesture.down(e, doc: doc, session: &s, radius: handleRadius(doc))
            doc.transformState.session = s
            return
        }
        let cmd = e.modifiers.contains(.command), shift = e.modifiers.contains(.shift), opt = e.modifiers.contains(.option)
        let r = handleRadius(doc)
        let ref = s.referencePoint
        if hypot(Double(e.point.x - ref.x), Double(e.point.y - ref.y)) <= r * 0.8, s.handle(at: e.point, radius: r) == nil {
            s.drag = .reference(from: e.point, start: s.reference)       // the reference point moves
        } else if let h = s.handle(at: e.point, radius: r) {
            let corner = QuadGesture.corners(of: h)
            switch (h.isCorner, s.mode) {
            case (true, .perspective), (true, _) where cmd && opt && shift:
                s.drag = .perspective(corner: corner[0], from: e.point, local: s.local)
            case (true, .distort), (true, .skew), (true, _) where cmd:
                s.drag = .distort(h, from: e.point, local: s.local)
            case (false, .skew), (false, _) where cmd && shift:
                s.drag = .skew(h, from: e.point, local: s.local)
            case (false, .distort), (false, .perspective), (false, _) where cmd:
                s.drag = .distort(h, from: e.point, local: s.local)
            case (_, .rotate):
                s.drag = .rotate(from: e.point, box: s.box, pivot: ref)
            default:
                s.drag = .scale(h, from: e.point, box: s.box)
            }
        } else if s.contains(e.point) {
            s.drag = .move(from: e.point, box: s.box)
        } else if s.mode == .free || s.mode == .rotate {
            s.drag = .rotate(from: e.point, box: s.box, pivot: ref)
        }
        others = doc.smartGuideBoxes(moving: doc.movingLayers.union(s.layerIDs))
        doc.transformState.session = s
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard var s = doc.transformState.session, let drag = s.drag else { return }
        if WarpGesture.drag(e, doc: doc, session: &s) {
            doc.transformState.session = s
            doc.applyTransformBox()
            return
        }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        switch drag {
        case .move(let from, let box):
            var d = CGPoint(x: e.point.x - from.x, y: e.point.y - from.y)
            if shift { d = constrainTo45(d) }
            let r = s.isDistorted ? CGRect.around(s.local.map(box.point)) : box.outerRect
            d = PSSnap.delta(d, box: r, doc: doc, boxes: others, shift: shift)
            s.box = box.moved(by: d)
            PSSnap.show(r.offsetBy(dx: d.x, dy: d.y), doc: doc, boxes: others)
        case .scale(let h, let from, let box):
            // Photoshop 2019+: proportional by default, ⇧ frees it; ⌥ about the reference point.
            // The pointer moves the handle by as much as it moved (the quad's handle may sit off the box).
            let at = box.position(of: h)
            var p = CGPoint(x: at.x + e.point.x - from.x, y: at.y + e.point.y - from.y)
            let about = option ? s.reference : nil
            if !s.isDistorted { p = PSSnap.handle(h, p, box: box, proportional: !shift, about: about, doc: doc, boxes: others) }
            s.box = box.resized(h, to: p, proportional: !shift, about: about)
            if !s.isDistorted, box.rotation == 0 { PSSnap.show(s.box.outerRect, doc: doc, boxes: others, spacing: false) } else { PSSnap.hide(doc) }
        case .rotate(let from, let box, let pivot):
            s.box = box.rotated(from: from, to: e.point, pivot: pivot, snap: shift)
        case .distort(let h, let from, let local):
            let d = s.localDelta(from: from, to: e.point)
            if let q = QuadGesture.distort(local, corners: QuadGesture.corners(of: h), by: d) { s.local = q }
        case .skew(let h, let from, let local):
            let d = s.localDelta(from: from, to: e.point)
            if let q = QuadGesture.skew(local, side: h, by: d) { s.local = q }
        case .perspective(let i, let from, let local):
            let d = s.localDelta(from: from, to: e.point)
            if let q = QuadGesture.perspective(local, corner: i, by: d, aspect: s.aspect) { s.local = q }
        case .reference(let from, let start):
            let d = s.localDelta(from: from, to: e.point)
            s.reference = CGPoint(x: start.x + d.x, y: start.y + d.y)
        case .warpPoint, .warpSurface, .warpBend:
            break
        }
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.transformState.session?.drag = nil
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        switch event.keyCode {
        case 36, 76: doc.commitTransform(); return true        // Return, Enter
        case 53: doc.cancelTransform(); return true            // Esc
        default:
            guard let (dx, dy) = arrowDelta(event) else { return false }
            doc.nudge(dx: dx, dy: dy)
            return true
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let s = doc.transformState.session else { return nil }
        if s.mode == .warp { return WarpGesture.overlay(doc: doc, session: s, mapping: mapping) }
        let outlines = s.layerIDs.count > 1 ? s.layerIDs.compactMap { id in doc.document.layer(id).flatMap { doc.document.corners(of: $0) } } : []
        var label: String?
        switch s.drag {
        case .rotate: label = String(format: "%.1f°", s.box.rotation)
        case .scale:
            label = String(format: "W: %.1f%%  H: %.1f%%", s.box.width / s.startBox.width * 100, s.box.height / s.startBox.height * 100)
        case .skew:
            let a = QuadGesture.skewAngles(s.local, aspect: s.aspect)
            label = String(format: "H: %.1f°  V: %.1f°", a.horizontal, a.vertical)
        default: break
        }
        return AnyView(quadOverlay(s.quad, mapping, reference: s.referencePoint, outlines: outlines, label: label))
    }

    var cursor: NSCursor { .arrow }

    /// Photoshop's Free Transform cursors: the resize arrow on a handle (turned with the box),
    /// the curved arrow outside it (rotate), the black arrowhead inside (move), the white
    /// arrowhead for ⌘ distort / perspective, and the skew arrow for ⇧⌘ on a side.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let s = doc.transformState.session, let p = c.point else { return PSCursors.cursor(.blackArrow) }
        if s.mode == .warp { return PSCursors.cursor(.blackArrow) }
        let f = c.modifiers
        let cmd = f.contains(.command), shift = f.contains(.shift), opt = f.contains(.option)
        let r = handleRadius(doc)
        let ref = s.referencePoint
        let q = s.quad
        if hypot(Double(p.x - ref.x), Double(p.y - ref.y)) <= r * 0.8, s.handle(at: p, radius: r) == nil {
            return PSCursors.cursor(.target)                              // the reference point moves
        }
        if let h = s.handle(at: p, radius: r) {
            let angle = handleViewAngle(q, h, c.mapping)
            // the same choice as `down`
            switch (h.isCorner, s.mode) {
            case (true, .perspective), (true, _) where cmd && opt && shift: return PSCursors.cursor(.whiteArrow)
            case (true, .distort), (true, .skew), (true, _) where cmd: return PSCursors.cursor(.whiteArrow)
            case (false, .skew), (false, _) where cmd && shift:
                let k = QuadGesture.corners(of: h)
                let a = c.mapping.toView(q[k[0]]), b = c.mapping.toView(q[k[1]])
                return PSCursors.cursor(.skew(angle: PSCursorLogic.handleAngle(from: a, to: b) % 180))
            case (false, .distort), (false, .perspective), (false, _) where cmd: return PSCursors.cursor(.whiteArrow)
            case (_, .rotate): return PSCursors.cursor(.rotate(angle: angle))
            default: return PSCursors.cursor(.scale(angle: angle % 180))
            }
        }
        if s.contains(p) { return PSCursors.cursor(.blackArrow) }
        if s.mode == .free || s.mode == .rotate {
            let mid = c.mapping.toView(CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4))
            return PSCursors.cursor(.rotate(angle: PSCursorLogic.handleAngle(from: mid, to: c.viewPoint ?? mid)))
        }
        return PSCursors.cursor(.blackArrow)
    }
}

/// The on-screen direction (degrees, multiple of 15) from a quad's centre to one of its handles.
@MainActor func handleViewAngle(_ q: [CGPoint], _ h: TransformBox.Handle, _ m: CanvasMapping) -> Int {
    let mid = CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4)
    return PSCursorLogic.handleAngle(from: m.toView(mid), to: m.toView(QuadGesture.position(of: h, in: q)))
}

/// The transform controls for a quad (corners top-left, top-right, bottom-right, bottom-left):
/// the outline, 8 handles at the corners and side midpoints, and the reference point.
@MainActor func quadOverlay(_ q: [CGPoint], _ mapping: CanvasMapping, reference: CGPoint? = nil,
                            outlines: [[CGPoint]] = [], label: String? = nil) -> BoxOverlayView {
    BoxOverlayView(corners: q.map(mapping.toView),
                   handles: TransformBox.Handle.allCases.map { mapping.toView(QuadGesture.position(of: $0, in: q)) },
                   reference: reference.map(mapping.toView),
                   outlines: outlines.map { $0.map(mapping.toView) }, label: label)
}

/// Arrow-key nudges within ~0.6 s of each other make one History step.
@MainActor enum NudgeBurst {
    private static var tokens: [UUID: Int] = [:]

    static func nudge(_ doc: DocumentModel) {
        if tokens[doc.id] == nil { doc.beginGesture(label: "Nudge") }
        let token = (tokens[doc.id] ?? 0) &+ 1
        tokens[doc.id] = token
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if tokens[doc.id] == token { finish(doc) }
        }
    }

    /// Ends a burst now (before another edit starts).
    static func finish(_ doc: DocumentModel) {
        guard tokens.removeValue(forKey: doc.id) != nil else { return }
        doc.endGesture(label: "Nudge")
    }
}

extension DocumentModel {
    /// ⌘T on the selected layers; Edit ▸ Transform ▸ Scale, Rotate, Skew, Distort, Perspective
    /// start it in that mode (or switch the running one).
    func beginFreeTransform(mode: TransformMode = .free) {
        if var s = transformState.session {
            s.mode = mode
            transformState.session = s
            if mode == .warp { beginWarp() }
            return
        }
        NudgeBurst.finish(self)
        if movesGreys { ChannelMove.shared.beginTransform(self, mode: mode); return }
        if mixesChannels, channelsBlock("Free Transform", moves: true) { return }
        // with a selection on a pixel layer: only the selected pixels (Pixels/SelectedPixels.swift),
        // and with some colour channels selected only those
        if SelectedPixels.shared.beginTransform(self, mode: mode) {
            if mode == .warp { beginWarp() }
            return
        }
        if partialColors != nil { return }                               // it said why
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard !ids.isEmpty, let box = transformBox(for: ids, whole: mode == .warp) else { NSSound.beep(); return }
        let starts = Dictionary(uniqueKeysWithValues: ids.compactMap { id in document.layer(id)?.content.transform.map { (id, $0) } })
        var s = FreeTransformSession(layerIDs: ids, startTransforms: starts, startBox: box, box: box, before: document)
        s.mode = mode
        for id in ids { if let l = document.layer(id) { s.contentSizes[id] = DocumentRenderer.contentSize(of: l, in: document) } }
        // one distorted layer: the box is its undistorted frame, the quad its corners
        if ids.count == 1, let l = document.layer(ids[0]), l.content.transform?.isDistorted == true, let q = document.corners(of: l) {
            s.startLocal = q.map(box.local)
            s.local = s.startLocal
        }
        transformState.session = s
        beginGesture(label: mode == .free ? "Free Transform" : mode.title)
        if mode == .warp { beginWarp() }   // one layer, starting from its own warp
    }

    func commitTransform() {
        guard let s = transformState.session else { return }
        transformState.session = nil
        if s.trimmed, s.warp?.isIdentity ?? true, s.isWhereItBegan { live { $0 = s.before } }   // Warp, and nothing done
        TransformAgain.record(s)
        SelectedPixels.shared.commitTransform(self, session: s)      // selected pixels drop into their layer
        ChannelMove.shared.commit(self, session: s)
        endGesture(label: historyLabel(s))
        SelectionTransform.commit(self, session: s)                  // Select ▸ Transform Selection
    }

    /// The History step: the mode's name (Photoshop's "Skew", "Perspective"…) or Free Transform.
    private func historyLabel(_ s: FreeTransformSession) -> String {
        s.mode == .free ? "Free Transform" : s.mode.title
    }

    /// Edit ▸ Transform ▸ Again (⇧⌘T): the last transform once more on the selected layers,
    /// about their centre.
    func transformAgain() {
        if transformState.isActive { commitTransform() }
        if movesGreys { ChannelMove.shared.apply("Transform Again", self) { TransformAgain.map(centre: $0) }; return }
        if mixesChannels, channelsBlock("Transform Again", moves: true) { return }
        if SelectedPixels.shared.apply("Transform Again", self, { TransformAgain.map(centre: $0) }) { return }
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard !ids.isEmpty, let box = transformBox(for: ids), let H = TransformAgain.map(centre: box.center) else { NSSound.beep(); return }
        NudgeBurst.finish(self)
        change(label: "Transform Again") { $0.transformLayers(ids, by: H) }
    }

    var canTransformAgain: Bool { TransformAgain.last != nil }

    func cancelTransform() {
        guard let s = transformState.session else { return }
        transformState.session = nil
        SelectedPixels.shared.cancelTransform(self)
        ChannelMove.shared.cancel(self)
        SelectionTransform.cancel(self)
        live { $0 = s.before }
        endGesture()
    }

    /// Re-places the transformed layers from the box and its quad (during Free Transform).
    func applyTransformBox() {
        guard let s = transformState.session, let H = s.homography else { return }
        let sizes = s.contentSizes, m = s.map
        live { d in
            for (id, t) in s.startTransforms {
                guard let l = d.layer(id) else { continue }
                let size = sizes[id] ?? DocumentRenderer.contentSize(of: l, in: d)
                // centre, scale and angle follow the box; the corners land exactly where the quad says
                let target = t.corners(content: size).compactMap { H.map($0) }
                let u = target.count == 4 ? t.applying(m).settingCorners(target, content: size) : nil
                d.update(id) { $0.content.transform = u ?? t.applying(H, content: size) }
                // Warp: the session's warp (on the text for Warp Text, else on the transform)
                if let w = s.warp, s.layerIDs.count == 1 { d.update(id) { $0.content.setWarp(w) } }
            }
        }
        SelectionTransform.follow(self)       // Transform Selection: the outline follows the box
        ChannelMove.shared.follow(self)
    }

    /// One layer: its own turned box; several: the box around them all. Pixel layers go by their
    /// pixels (nil when there are none); `whole`: by all of their content, as Warp does.
    func transformBox(for ids: [UUID], whole: Bool = false) -> TransformBox? {
        if ids.count == 1, let l = document.layer(ids[0]), let t = l.content.transform {
            return whole ? TransformBox(layer: t, content: DocumentRenderer.contentSize(of: l, in: document)) : renderer.transformBox(of: l, in: document)
        }
        return renderer.visibleBounds(of: ids, in: document).map { TransformBox(rect: $0) }
    }

    /// The transform controls' box for what's selected (nil if nothing placed is selected).
    func transformBoxForSelection() -> TransformBox? {
        transformBox(for: document.movableLayers(for: selectedLayerIDs))
    }

    /// Arrow keys with Move (⇧ = 10 px). During Free Transform the box moves.
    func nudge(dx: Double, dy: Double) {
        if var s = transformState.session {
            s.box = s.box.moved(by: CGPoint(x: dx, y: dy))
            transformState.session = s
            applyTransformBox()
            return
        }
        if movesGreys { ChannelMove.shared.nudge(dx: dx, dy: dy, duplicate: false, doc: self); return }
        if mixesChannels, channelsBlock("the move tool", moves: true) { return }
        if partialColors != nil { _ = SelectedPixels.shared.nudge(dx: dx, dy: dy, duplicate: false, doc: self); return }
        let ids = document.movableLayers(for: selectedLayerIDs)
        let boards = document.movableArtboards(for: selectedLayerIDs)
        guard !ids.isEmpty || !boards.isEmpty else { return }
        NudgeBurst.nudge(self)
        live { $0.transformLayers(ids, by: CGAffineTransform(translationX: dx, y: dy)); $0.translateArtboards(boards, dx: dx, dy: dy) }
        if !boards.isEmpty { growCanvasForArtboards() }
    }

    /// The selected layers (or groups) with bounds, for align/distribute.
    private var arrangeItems: [(id: UUID, bounds: CGRect)] {
        selectedLayerIDs.compactMap { id in
            guard let l = document.layer(id), l.locks.canMove, !l.isBackground, let b = renderer.visibleBounds(of: l, in: document) else { return nil }
            return (id, b)
        }
    }

    private func move(_ offsets: [UUID: CGPoint], label: String) {
        guard offsets.values.contains(where: { $0 != .zero }) else { return }
        NudgeBurst.finish(self)
        change(label: label) { d in
            for (id, o) in offsets where o != .zero {
                d.transformLayers(d.movableLayers(for: [id]), by: CGAffineTransform(translationX: o.x, y: o.y))
            }
        }
    }

    /// Align edges of the selected layers (one layer: to the canvas).
    func align(_ edge: AlignEdge) {
        move(LayerArrange.align(arrangeItems, to: edge, canvas: document.canvasRect, toCanvas: MoveToolSettings.shared.alignToCanvas), label: "Align")
    }

    /// Distribute 3 or more layers.
    func distribute(_ edge: AlignEdge) {
        move(LayerArrange.distribute(arrangeItems, by: edge), label: "Distribute")
    }

    /// Distribute ▸ Horizontally and Vertically: the same space between neighbours.
    func distributeSpacing(horizontal: Bool) {
        move(LayerArrange.distributeSpacing(arrangeItems, horizontal: horizontal), label: "Distribute")
    }

    /// Asked by the menus after every change, so it goes by what the layers hold; `arrangeItems`
    /// draws pixel layers at full size to measure them.
    private var arrangeableCount: Int {
        selectedLayerIDs.filter { id in
            document.layer(id).map { $0.locks.canMove && !$0.isBackground && DocumentRenderer.mayHaveBounds($0, in: document) } ?? false
        }.count
    }
    var canAlign: Bool { arrangeableCount > 0 }
    var canDistribute: Bool { arrangeableCount >= 3 }

    /// Edit ▸ Transform ▸ Flip / Rotate 90° on the selected layers (about their combined centre).
    /// During Free Transform these act on the box.
    func flipSelected(horizontal: Bool) {
        transformSelected(label: horizontal ? "Flip Horizontal" : "Flip Vertical",
                          CGAffineTransform(scaleX: horizontal ? -1 : 1, y: horizontal ? 1 : -1))
    }

    func rotateSelected90(clockwise: Bool) {
        transformSelected(label: clockwise ? "Rotate 90° Clockwise" : "Rotate 90° Counter Clockwise",
                          CGAffineTransform(a: 0, b: clockwise ? 1 : -1, c: clockwise ? -1 : 1, d: 0, tx: 0, ty: 0))
    }

    func rotateSelected180() {
        transformSelected(label: "Rotate 180°", CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
    }

    /// `linear` about the centre of the selection (or of the Free Transform box).
    private func transformSelected(label: String, _ linear: CGAffineTransform) {
        func about(_ c: CGPoint) -> Matrix3 {
            Matrix3.translate(Double(c.x), Double(c.y)) * Matrix3([linear.a, linear.c, 0, linear.b, linear.d, 0, 0, 0, 1].map(Double.init)) * Matrix3.translate(-Double(c.x), -Double(c.y))
        }
        if movesGreys, !transformState.isActive {
            ChannelMove.shared.apply(label, self, about)
            return
        }
        if !movesGreys, mixesChannels, channelsBlock(label, moves: true) { return }
        // with a selection, or some colour channels selected: only those pixels
        if !transformState.isActive, SelectedPixels.shared.apply(label, self, about) { return }
        if var s = transformState.session {
            let c = s.box.center
            let m = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(linear).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            // the box itself follows (its own frame turns/flips with it)
            let t = LayerTransform(x: c.x, y: c.y, scaleX: s.box.width, scaleY: s.box.height, rotation: s.box.rotation).applying(m)
            s.box = TransformBox(center: CGPoint(x: t.x, y: t.y), width: t.scaleX, height: t.scaleY, rotation: t.rotation)
            transformState.session = s
            applyTransformBox()
            return
        }
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard let b = renderer.visibleBounds(of: ids, in: document) else { return }
        NudgeBurst.finish(self)
        let m = CGAffineTransform(translationX: -b.midX, y: -b.midY).concatenating(linear)
            .concatenating(CGAffineTransform(translationX: b.midX, y: b.midY))
        change(label: label) { $0.transformLayers(ids, by: m) }
    }
}

// MARK: - Options bar pieces (the chrome agent embeds these)

/// Move tool options: Auto-Select, Show Transform Controls, align and distribute.
struct MoveOptionsView: View {
    @Bindable var session: DocumentSession
    @State private var showControls = MoveToolSettings.showTransformControls

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Auto-Select", isOn: $session.autoSelect).toggleStyle(.checkbox)
            Toggle("Show Transform Controls", isOn: $showControls).toggleStyle(.checkbox)
                .onChange(of: showControls) { _, v in MoveToolSettings.showTransformControls = v }
            Divider().frame(height: 16)
            if let doc = session.active {
                AlignButtons(doc: doc)
            }
        }
        .controlSize(.small)
    }
}

struct AlignButtons: View {
    @Bindable var doc: DocumentModel
    @Bindable var settings = MoveToolSettings.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AlignEdge.allCases, id: \.self) { edge in
                Button { doc.align(edge) } label: { Image(systemName: edge.alignSymbol) }
                    .help("Align \(edge.title)")
                    .disabled(!doc.canAlign)
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            ForEach(AlignEdge.allCases, id: \.self) { edge in
                Button { doc.distribute(edge) } label: { Image(systemName: edge.distributeSymbol) }
                    .help("Distribute \(edge.title)")
                    .disabled(!doc.canDistribute)
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            Button { doc.distributeSpacing(horizontal: true) } label: { Image(systemName: "distribute.horizontal") }
                .help("Distribute Horizontally: the same space between them").disabled(!doc.canDistribute)
            Button { doc.distributeSpacing(horizontal: false) } label: { Image(systemName: "distribute.vertical") }
                .help("Distribute Vertically: the same space between them").disabled(!doc.canDistribute)
            Picker("Align To:", selection: $settings.alignToCanvas) {
                Text("Selection").tag(false)
                Text("Canvas").tag(true)
            }
            .fixedSize().padding(.leading, 6)
            .help("What Align lines the layers up with. One layer on its own always goes by the canvas.")
        }
        .buttonStyle(.borderless)
    }
}

extension AlignEdge {
    var title: String {
        switch self {
        case .left: "Left Edges"
        case .horizontalCenter: "Horizontal Centers"
        case .right: "Right Edges"
        case .top: "Top Edges"
        case .verticalCenter: "Vertical Centers"
        case .bottom: "Bottom Edges"
        }
    }
    var alignSymbol: String {
        switch self {
        case .left: "align.horizontal.left"
        case .horizontalCenter: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .verticalCenter: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
    var distributeSymbol: String {
        switch self {
        case .left: "distribute.horizontal.left"
        case .horizontalCenter: "distribute.horizontal.center"
        case .right: "distribute.horizontal.right"
        case .top: "distribute.vertical.top"
        case .verticalCenter: "distribute.vertical.center"
        case .bottom: "distribute.vertical.bottom"
        }
    }
}

/// Free Transform options: the reference point locator, X/Y (reference point), W/H %, angle,
/// H/V skew, the warp switch, then cancel / commit.
struct TransformOptionsView: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        if let s = doc.transformState.session, s.mode == .warp {
            WarpOptionsView(doc: doc)
        } else if let s = doc.transformState.session {
            let skew = QuadGesture.skewAngles(s.local, aspect: s.aspect)
            HStack(spacing: 10) {
                ReferenceLocator(reference: s.reference) { r in edit { $0.reference = r } }
                field("X:", s.referencePoint.x, unit: "px") { v in edit { $0.box = $0.box.moved(by: CGPoint(x: v - $0.referencePoint.x, y: 0)) } }
                field("Y:", s.referencePoint.y, unit: "px") { v in edit { $0.box = $0.box.moved(by: CGPoint(x: 0, y: v - $0.referencePoint.y)) } }
                Divider().frame(height: 16)
                field("W:", s.box.width / s.startBox.width * 100, unit: "%") { v in edit { scale(&$0, w: s.startBox.width * v / 100, h: nil) } }
                field("H:", s.box.height / s.startBox.height * 100, unit: "%") { v in edit { scale(&$0, w: nil, h: s.startBox.height * v / 100) } }
                Divider().frame(height: 16)
                field("∠", s.box.rotation, unit: "°") { v in
                    edit { st in
                        let p = st.referencePoint
                        let delta = (v - st.box.rotation) * .pi / 180
                        let from = CGPoint(x: p.x + 100, y: p.y)
                        st.box = st.box.rotated(from: from, to: CGPoint(x: p.x + 100 * cos(delta), y: p.y + 100 * sin(delta)), pivot: p, snap: false)
                    }
                }
                field("H:", skew.horizontal, unit: "°", help: "Horizontal skew") { v in
                    edit { $0.local = QuadGesture.skewed(horizontal: v, vertical: QuadGesture.skewAngles($0.local, aspect: $0.aspect).vertical, aspect: $0.aspect) }
                }
                field("V:", skew.vertical, unit: "°", help: "Vertical skew") { v in
                    edit { $0.local = QuadGesture.skewed(horizontal: QuadGesture.skewAngles($0.local, aspect: $0.aspect).horizontal, vertical: v, aspect: $0.aspect) }
                }
                Divider().frame(height: 16)
                Toggle(isOn: Binding(get: { false }, set: { if $0 { doc.beginWarp() } })) { Image(systemName: "square.grid.3x3") }
                    .toggleStyle(.button)
                    .disabled(!doc.canWarp)
                    .help(doc.canWarp ? "Switch between Free Transform and Warp modes" : "Warp works on one layer at a time")
                Spacer().frame(width: 8)
                Button { doc.cancelTransform() } label: { Image(systemName: "nosign") }.help("Cancel transform (Esc)")
                Button { doc.commitTransform() } label: { Image(systemName: "checkmark") }.help("Commit transform (Return)")
            }
            .controlSize(.small)
        }
    }

    /// W / H fields scale about the reference point.
    private func scale(_ s: inout FreeTransformSession, w: Double?, h: Double?) {
        let fx = w.map { $0 / s.box.width } ?? 1, fy = h.map { $0 / s.box.height } ?? 1
        guard fx.isFinite, fy.isFinite, fx != 0, fy != 0 else { return }
        let a = s.reference
        var b = s.box
        b.width *= fx; b.height *= fy
        b.center = s.box.point(CGPoint(x: a.x * (1 - fx), y: a.y * (1 - fy)))
        s.box = b
    }

    private func edit(_ f: (inout FreeTransformSession) -> Void) {
        guard var s = doc.transformState.session else { return }
        let was = s
        f(&s)
        guard Quad.isConvex(s.local) else { doc.transformState.session = was; return }
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    private func field(_ label: String, _ value: Double, unit: String, help: String? = nil, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            TextField("", value: Binding(get: { (value * 10).rounded() / 10 }, set: set), format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
            Text(unit).foregroundStyle(.secondary)
        }
        .help(help ?? "")
    }
}

/// Photoshop's reference point locator: 9 squares for the box's corners, sides and centre.
struct ReferenceLocator: View {
    var reference: CGPoint
    var set: (CGPoint) -> Void

    var body: some View {
        Grid(horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach([-0.5, 0.0, 0.5], id: \.self) { y in
                GridRow {
                    ForEach([-0.5, 0.0, 0.5], id: \.self) { x in
                        let on = abs(Double(reference.x) - x) < 1e-6 && abs(Double(reference.y) - y) < 1e-6
                        Rectangle()
                            .fill(on ? Color.accentColor : Color.secondary.opacity(0.35))
                            .frame(width: 5, height: 5)
                            .padding(1)
                            .contentShape(Rectangle())
                            .onTapGesture { set(CGPoint(x: x, y: y)) }
                    }
                }
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.secondary.opacity(0.4), lineWidth: 0.5))
        .help("Reference point")
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-test-doc: a document with a white Background and two image layers, without files.
    /// --ps-transform x,y,scale,rotation (active layer) · --ps-free-transform · --ps-canvas-size WxH[:anchor]
    /// --ps-image-size WxH · --ps-rotate-canvas 90|180|270|flipH|flipV · --ps-crop x,y,w,h[,angle]
    /// --ps-reveal-all · --ps-trim · --ps-align left|horizontalCenter|… · --ps-transform-png out.png
    /// --ps-tx-tool <tool> · --ps-crop-box x,y,w,h[,angle] · --ps-tx-drag x1,y1,x2,y2[,shift,option,command] · --ps-tx-key return|esc|[shift-]left…
    /// Phase 3: --ps-transform-mode scale|rotate|skew|distort|perspective · --ps-reference x,y (box-local, −0.5…0.5)
    /// --ps-distort x1,y1,…,x4,y4 (corners, canvas px) or corner,dx,dy · --ps-perspective corner,dx,dy · --ps-skew side,dx,dy or h,v (degrees)
    /// (each runs in Free Transform and commits unless --ps-tx-keep) · --ps-transform-again
    static func transform(_ a: [String], session: DocumentSession) async {
        if a.contains("--ps-test-doc") { makeTestDocument(session) }
        guard let doc = session.active else { return }
        if let v = value(a, "--ps-transform") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 2, let id = doc.activeLayerID {
                doc.change(label: "Free Transform") { d in
                    d.update(id) { l in
                        guard var t = l.content.transform else { return }
                        t.x = n[0]; t.y = n[1]
                        if n.count > 2 { t.scaleX = n[2] * (t.scaleX < 0 ? -1 : 1); t.scaleY = n[2] * (t.scaleY < 0 ? -1 : 1) }
                        if n.count > 3 { t.rotation = n[3] }
                        l.content.transform = t
                    }
                }
            }
        }
        if let v = value(a, "--ps-image-size"), let (w, h) = size(v) { doc.resizeImage(width: w, height: h) }
        if let v = value(a, "--ps-canvas-size") {
            let parts = v.split(separator: ":")
            if let (w, h) = size(String(parts[0])) {
                doc.resizeCanvas(width: w, height: h, anchor: parts.count > 1 ? CanvasAnchor(rawValue: String(parts[1])) ?? .center : .center)
            }
        }
        for v in values(a, "--ps-rotate-canvas") {
            switch v {
            case "flipH": doc.flipCanvas(horizontal: true)
            case "flipV": doc.flipCanvas(horizontal: false)
            default: if let deg = Int(v) { doc.rotateCanvas(quarterTurns: deg / 90) }
            }
        }
        if let v = value(a, "--ps-crop") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 4 { doc.crop(to: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), angle: n.count > 4 ? n[4] : 0) }
        }
        if a.contains("--ps-reveal-all") { doc.revealAll() }
        if a.contains("--ps-trim") { doc.trim() }
        for v in values(a, "--ps-align") { if let e = AlignEdge(rawValue: v) { doc.align(e) } }
        if a.contains("--ps-free-transform") { doc.beginFreeTransform() }
        if let v = value(a, "--ps-transform-mode"), let m = TransformMode(rawValue: v) { doc.beginFreeTransform(mode: m) }
        if let v = value(a, "--ps-reference") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count == 2, doc.transformState.isActive { doc.transformState.session?.reference = CGPoint(x: n[0], y: n[1]) }
        }
        let keep = a.contains("--ps-tx-keep")
        for v in values(a, "--ps-distort") { quadGesture("distort", v, doc: doc, keep: keep) }
        for v in values(a, "--ps-perspective") { quadGesture("perspective", v, doc: doc, keep: keep) }
        for v in values(a, "--ps-skew") { quadGesture("skew", v, doc: doc, keep: keep) }
        if let v = value(a, "--ps-tx-tool"), let t = PSTool(rawValue: v) { session.tool = t }
        if let v = value(a, "--ps-crop-box") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 4 {
                doc.cropState.box = TransformBox(center: CGPoint(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2), width: n[2], height: n[3],
                                                 rotation: n.count > 4 ? n[4] : 0)
            }
        }
        // Simulated pointer drags through the current tool, canvas px: x1,y1,x2,y2[,shift|option|command…]
        for v in values(a, "--ps-tx-drag") { simulateDrag(v, doc: doc, session: session) }
        for v in values(a, "--ps-tx-key") { simulateKey(v, doc: doc, session: session) }
        for _ in a.filter({ $0 == "--ps-transform-again" }) { doc.transformAgain() }
        await warp(a, session: session)   // --ps-warp… (WarpTool.swift)
        if let v = value(a, "--ps-sheet-png") { TransformDebugRender.writeSheet(v, doc: doc) }
        if let out = value(a, "--ps-transform-png") { TransformDebugRender.write(doc: doc, session: session, to: URL(fileURLWithPath: out)) }
        print("ps-transform:", "\(doc.document.canvas.width)x\(doc.document.canvas.height)",
              doc.document.allLayers.compactMap { l in
                  doc.document.bounds(of: l).map { b in
                      "\(l.name)@\(Int(b.minX.rounded())),\(Int(b.minY.rounded())) \(Int(b.width.rounded()))x\(Int(b.height.rounded()))"
                        + (l.content.transform.map { String(format: " %.0f°", $0.rotation) } ?? "")
                        + (l.content.effectiveWarp.map { " warp " + $0.summary } ?? "")
                        + (l.content.transform?.isDistorted == true
                           ? " quad " + (doc.document.corners(of: l) ?? []).map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" }.joined(separator: " ") : "")
                  }
              },
              "history:", doc.historyLabels)
    }

    /// Free Transform's Distort / Perspective / Skew from the harness, through the session as the
    /// canvas gestures go. Handles by name (topLeft, top, …), deltas in canvas px.
    private static func quadGesture(_ kind: String, _ v: String, doc: DocumentModel, keep: Bool) {
        let parts = v.split(separator: ",").map(String.init)
        if !doc.transformState.isActive { doc.beginFreeTransform() }
        guard var s = doc.transformState.session else { return }
        let handles: [String: TransformBox.Handle] = ["topLeft": .topLeft, "top": .top, "topRight": .topRight, "right": .right,
                                                      "bottomRight": .bottomRight, "bottom": .bottom, "bottomLeft": .bottomLeft, "left": .left]
        var q: [CGPoint]?
        if let h = parts.first.flatMap({ handles[$0] }) {
            let n = parts.dropFirst().compactMap { Double($0) }
            guard n.count == 2 else { return }
            let from = QuadGesture.position(of: h, in: s.quad)
            let d = s.localDelta(from: from, to: CGPoint(x: from.x + n[0], y: from.y + n[1]))
            switch kind {
            case "perspective": q = h.isCorner ? QuadGesture.perspective(s.local, corner: QuadGesture.corners(of: h)[0], by: d, aspect: s.aspect) : nil
            case "skew": q = QuadGesture.skew(s.local, side: h, by: d)
            default: q = QuadGesture.distort(s.local, corners: QuadGesture.corners(of: h), by: d)
            }
        } else {
            let n = parts.compactMap { Double($0) }
            if kind == "distort", n.count == 8 {
                q = stride(from: 0, to: 8, by: 2).map { s.box.local(CGPoint(x: n[$0], y: n[$0 + 1])) }
            } else if kind == "skew", n.count == 2 {
                q = QuadGesture.skewed(horizontal: n[0], vertical: n[1], aspect: s.aspect)
            }
        }
        guard let q, Quad.isConvex(q) else { print("ps-transform: \(kind) \(v) refused (it would fold)"); return }
        s.local = q
        doc.transformState.session = s
        doc.applyTransformBox()
        if !keep { doc.commitTransform() }
    }

    private static func simulateDrag(_ v: String, doc: DocumentModel, session: DocumentSession) {
        let parts = v.split(separator: ",")
        let n = parts.prefix(4).compactMap { Double($0) }
        guard n.count == 4 else { return }
        var mods: NSEvent.ModifierFlags = []
        for m in parts.dropFirst(4) {
            switch m {
            case "shift": mods.insert(.shift)
            case "option": mods.insert(.option)
            case "command": mods.insert(.command)
            default: break
            }
        }
        if doc.viewScale <= 0 || doc.viewScale == 1 { doc.viewScale = 0.5 }
        let m = doc.mapping                                     // as the drag starts: the view may turn under it (Crop)
        func ev(_ x: Double, _ y: Double) -> CanvasEvent {
            CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: m.toView(CGPoint(x: x, y: y)), modifiers: mods)
        }
        func handler() -> CanvasToolHandler? { CanvasTools.handler(for: session.tool, doc: doc) }
        guard let h = handler() else { return }
        h.down(ev(n[0], n[1]), doc: doc, session: session)
        // the handler can change mid-gesture (Move → Free Transform on a handle), as in the app
        for i in 1...8 {
            let t = Double(i) / 8
            h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session)
        }
        h.up(ev(n[2], n[3]), doc: doc, session: session)
    }

    private static func simulateKey(_ v: String, doc: DocumentModel, session: DocumentSession) {
        let codes: [String: UInt16] = ["return": 36, "enter": 76, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126]
        let shift = v.hasPrefix("shift-")
        guard let code = codes[shift ? String(v.dropFirst(6)) : v],
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code)
        else { return }
        _ = CanvasTools.handler(for: session.tool, doc: doc)?.key(e, doc: doc, session: session)
    }

    private static func size(_ v: String) -> (Int, Int)? {
        let p = v.lowercased().split(separator: "x").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    private static func makeTestDocument(_ session: DocumentSession) {
        guard let pkg = try? DocumentPackage.newUntitled() else { return }
        let canvas = DocCanvas(width: 1600, height: 1000, ppi: 300)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        bg.isBackground = true; bg.locks.all = true
        let a = DocLayer(.image(ImageContent(assetID: "missing-a.jpg", pixelWidth: 600, pixelHeight: 400,
                                             transform: LayerTransform(x: 500, y: 400))), name: "Photo A")
        let b = DocLayer(.image(ImageContent(assetID: "missing-b.jpg", pixelWidth: 400, pixelHeight: 500,
                                             transform: LayerTransform(x: 1100, y: 550, rotation: 15))), name: "Photo B")
        let model = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [bg, a, b]), package: pkg, fileURL: nil)
        model.activeLayerID = b.id
        session.add(model)
    }
}

extension CGRect {
    /// The upright rectangle round `points`.
    static func around(_ points: [CGPoint]) -> CGRect {
        guard let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(), let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max() else { return .null }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
