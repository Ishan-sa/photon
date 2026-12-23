import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Frame tool (K) and what goes with it: the options bar, empty frames on the canvas,
// Properties, and the Layer menu's commands. The model is PhotonCore's LayerFrames.swift.

@MainActor @Observable final class FrameUI {
    static let shared = FrameUI()
    var shape: LayerFrame.Shape = .rectangle
    /// The frame being drawn, canvas px.
    var drawing: CGRect?
}

extension DocumentModel {
    /// One History step of a frame command; what went wrong is said.
    func frameEdit(_ label: String, _ body: (inout PhotonDocument) throws -> Void) {
        var failure: Error?
        change(label: label) { d in
            let was = d
            do { try body(&d) } catch { failure = error; d = was }
        }
        if let failure { DocumentSession.shared.alert = failure.localizedDescription }
    }

    var activeFrame: DocLayer? { activeLayer.flatMap { $0.isFrame ? $0 : nil } }

    /// The frame a placed file goes into: the one it's dropped on, or the selected one.
    func frameTaking(_ point: CGPoint?) -> UUID? {
        if let point { return FrameOps.frame(at: point, in: document).flatMap { $0.locks.all ? nil : $0.id } }
        return activeFrame.flatMap { $0.locks.all ? nil : $0.id }
    }

    /// A frame drawn with the tool: the selected photo under it goes in, else an empty one.
    func drawFrame(_ r: CGRect, _ shape: LayerFrame.Shape) {
        let path = FrameOps.outline(shape, r)
        if selectedLayerIDs.count == 1, let l = activeLayer, FrameOps.takes(l), DocumentRenderer.bounds(of: l, in: document)?.intersects(r) == true {
            frameEdit("New Frame") { try FrameOps.mask(l.id, with: path, shape: shape, in: &$0) }
            return
        }
        var made: UUID?
        let above = activeLayerID
        frameEdit("New Frame") { d in
            let f = try FrameOps.empty(path, shape: shape, in: d)
            d.insert(f, above: above.flatMap { d.layer($0) != nil ? $0 : nil })
            made = f.id
        }
        if let made { select([made]) }
    }
}

// MARK: - The tool

/// Drag to draw (⇧ square or circle, ⌥ from the centre, space moves it). On the selected frame:
/// handles size it, a drag inside moves it, a double-click switches between moving the frame and
/// moving the photo in it (the mask's link).
final class FrameToolHandler: CanvasToolHandler {
    static let shared = FrameToolHandler()

    private enum Drag {
        case draw(from: CGPoint, view: CGPoint)
        case size(UUID, CGRect, dx: Int, dy: Int)
        case move(UUID, LayerTransform, from: CGPoint)
    }
    private var drag: Drag?
    private var moved = false
    private var spaceFrom: CGPoint?

    /// The handle at a view point: which way it pulls (−1, 0, 1).
    static func handle(_ v: CGPoint, _ r: CGRect, _ m: CanvasMapping) -> (dx: Int, dy: Int)? {
        for (dx, dy) in handles where hypot(m.toView(spot(r, dx, dy)).x - v.x, m.toView(spot(r, dx, dy)).y - v.y) <= 7 { return (dx, dy) }
        return nil
    }
    static let handles = [(-1, -1), (1, -1), (1, 1), (-1, 1), (0, -1), (1, 0), (0, 1), (-1, 0)]
    static func spot(_ r: CGRect, _ dx: Int, _ dy: Int) -> CGPoint { CGPoint(x: r.midX + r.width / 2 * CGFloat(dx), y: r.midY + r.height / 2 * CGFloat(dy)) }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        moved = false; spaceFrom = nil; drag = nil
        if let f = doc.activeFrame, let r = FrameOps.rect(of: f, in: doc.document), f.locks.canMove {
            if let h = Self.handle(e.viewPoint, r, doc.mapping) { drag = .size(f.id, r, dx: h.dx, dy: h.dy); return }
        }
        if let f = doc.activeFrame, FrameOps.path(of: f, in: doc.document)?.cgPath.contains(e.point) == true {
            if e.clickCount == 2, !f.isEmptyFrame { doc.toggleMaskLinked(f.id, vector: true); return }
            if f.locks.canMove, let t = f.content.transform { drag = .move(f.id, t, from: e.point) }
            return
        }
        drag = .draw(from: PSSnap.point(e.point, doc: doc), view: e.viewPoint)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        switch drag {
        case .draw(var a, let v):
            if !moved { guard hypot(e.viewPoint.x - v.x, e.viewPoint.y - v.y) >= 3 else { return }; moved = true }
            if session.spaceHand {
                if let s = spaceFrom { a.x += e.point.x - s.x; a.y += e.point.y - s.y; drag = .draw(from: a, view: v) }
                spaceFrom = e.point
            } else { spaceFrom = nil }
            let p = shift || session.spaceHand ? e.point : PSSnap.point(e.point, doc: doc)
            FrameUI.shared.drawing = Self.box(a, p, shift: shift, option: option)
        case .size(let id, let r, let dx, let dy):
            if !moved { moved = true; doc.beginGesture(label: "Resize Frame") }
            let to = Self.sized(r, dx, dy, to: PSSnap.point(e.point, doc: doc, moving: [id]), shift: shift, option: option)
            doc.live { try? FrameOps.setRect(id, to, in: &$0) }
        case .move(let id, let t, let from):
            var dx = e.point.x - from.x, dy = e.point.y - from.y
            if !moved {
                guard hypot(dx, dy) * doc.viewScale >= 3 else { return }
                moved = true
                doc.beginGesture(label: doc.document.layer(id)?.vectorMask?.linked == false ? "Move Frame Contents" : "Move Frame")
            }
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            doc.live { $0.update(id) { $0.content.transform?.x = t.x + dx.rounded(); $0.content.transform?.y = t.y + dy.rounded() } }
        case nil: break
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { drag = nil; moved = false; FrameUI.shared.drawing = nil; PSSnap.hide(doc) }
        switch drag {
        case .draw(let a, _):
            // a click picks the frame under it
            guard moved, let r = FrameUI.shared.drawing else { if let f = FrameOps.frame(at: a, in: doc.document) { doc.select([f.id]) }; return }
            guard r.width >= 1, r.height >= 1 else { return }
            doc.drawFrame(r, FrameUI.shared.shape)
        case .size, .move: if moved { doc.endGesture() }
        case nil: break
        }
    }

    /// Esc while drawing: no frame.
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard event.keyCode == 53, case .draw = drag, moved else { return false }
        drag = nil; moved = false; FrameUI.shared.drawing = nil
        return true
    }

    static func box(_ a: CGPoint, _ b: CGPoint, shift: Bool, option: Bool) -> CGRect {
        var w = b.x - a.x, h = b.y - a.y
        if shift { let s = max(abs(w), abs(h)); w = w < 0 ? -s : s; h = h < 0 ? -s : s }
        let r = option ? CGRect(x: a.x - w, y: a.y - h, width: 2 * w, height: 2 * h) : CGRect(x: a.x, y: a.y, width: w, height: h)
        let s = r.standardized, x = s.minX.rounded(), y = s.minY.rounded()
        return CGRect(x: x, y: y, width: s.maxX.rounded() - x, height: s.maxY.rounded() - y)
    }

    static func sized(_ r: CGRect, _ dx: Int, _ dy: Int, to p: CGPoint, shift: Bool, option: Bool) -> CGRect {
        let about = option ? CGPoint(x: r.midX, y: r.midY) : spot(r, -dx, -dy)
        let from = spot(r, dx, dy)
        var kx = dx == 0 ? 1 : (p.x - about.x) / (from.x - about.x), ky = dy == 0 ? 1 : (p.y - about.y) / (from.y - about.y)
        kx = max(kx, 1 / r.width); ky = max(ky, 1 / r.height)            // stops at a pixel, never turns over
        if shift { let k = dx == 0 ? ky : dy == 0 ? kx : max(kx, ky); kx = k; ky = k }
        let n = CGRect(x: about.x + (r.minX - about.x) * kx, y: about.y + (r.minY - about.y) * ky, width: r.width * kx, height: r.height * ky)
        let x = n.minX.rounded(), y = n.minY.rounded()
        return CGRect(x: x, y: y, width: max(1, n.maxX.rounded() - x), height: max(1, n.maxY.rounded() - y))
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? { nil }      // FramesOverlay
    var cursor: NSCursor { PSCursors.cursor(.crosshair) }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, let f = doc.activeFrame, let r = FrameOps.rect(of: f, in: doc.document) {
            if let h = Self.handle(v, r, c.mapping) {
                let a = c.mapping.toView(CGPoint(x: r.midX, y: r.midY)), b = c.mapping.toView(CGPoint(x: r.midX + CGFloat(h.dx), y: r.midY + CGFloat(h.dy)))
                return PSCursors.cursor(.scale(angle: Int((atan2(b.y - a.y, b.x - a.x) * 180 / .pi).rounded())))
            }
            if FrameOps.path(of: f, in: doc.document)?.cgPath.contains(c.mapping.toCanvas(v)) == true { return PSCursors.cursor(.blackArrow) }
        }
        return c.standard(.frame)
    }
}

// MARK: - On the canvas

/// Empty frames (a crossed box, whatever the tool), and with the Frame tool the selected one's
/// outline and handles.
struct FramesOverlay: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        let _ = doc.followLive()
        let d = doc.document, on = PSViewOptions.shared.extras
        let empty = on ? FrameOps.visible(in: d).filter(\.isEmptyFrame) : []
        let active = session.tool == .frame ? doc.activeFrame : nil
        let drawing = FrameUI.shared.drawing
        if !empty.isEmpty || active != nil || drawing != nil {
            Canvas { ctx, _ in
                for l in empty { if let p = FrameOps.path(of: l, in: d) { cross(p, ctx) } }
                if let active, let p = FrameOps.path(of: active, in: d) {
                    line(p, ctx)
                    for (dx, dy) in FrameToolHandler.handles {
                        let c = mapping.toView(FrameToolHandler.spot(p.bounds, dx, dy)), box = Path(CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
                        ctx.fill(box, with: .color(.white)); ctx.stroke(box, with: .color(PathOverlay.blue), lineWidth: 1)
                    }
                }
                if let drawing { line(FrameOps.outline(FrameUI.shared.shape, drawing), ctx) }
            }
            .allowsHitTesting(false)
        }
    }

    private func path(_ p: VectorPath) -> Path { Path(p.applying(mapping.viewTransform).cgPath) }

    private func line(_ p: VectorPath, _ ctx: GraphicsContext) {
        ctx.stroke(path(p), with: .color(.black.opacity(0.35)), lineWidth: 2.5)
        ctx.stroke(path(p), with: .color(PathOverlay.blue), lineWidth: 1.5)
    }

    private func cross(_ p: VectorPath, _ ctx: GraphicsContext) {
        let shape = path(p), r = p.bounds
        var x = Path()
        for (a, b) in [((-1, -1), (1, 1)), ((1, -1), (-1, 1))] {
            x.move(to: mapping.toView(FrameToolHandler.spot(r, a.0, a.1))); x.addLine(to: mapping.toView(FrameToolHandler.spot(r, b.0, b.1)))
        }
        ctx.fill(shape, with: .color(Color(white: 0.6).opacity(0.35)))
        var inside = ctx
        inside.clip(to: shape)
        inside.stroke(x, with: .color(Color(white: 0.35)), lineWidth: 1)
        ctx.stroke(shape, with: .color(Color(white: 0.35)), lineWidth: 1)
    }
}

// MARK: - Options bar, Properties, menus

struct FrameOptionsView: View {
    @Bindable var doc: DocumentModel
    @Bindable private var ui = FrameUI.shared
    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $ui.shape) {
                Image(systemName: "xmark.rectangle").help("Rectangular frame").tag(LayerFrame.Shape.rectangle)
                Image(systemName: "xmark.circle").help("Elliptical frame").tag(LayerFrame.Shape.ellipse)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 84)
            if let f = doc.activeFrame { FrameButtons(doc: doc, layer: f) }
        }
        .fixedSize()
    }
}

private struct FrameButtons: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    var body: some View {
        let id = layer.id, off = layer.isEmptyFrame || layer.locks.all
        PSBarButton(title: "Fill Frame", help: "Size the photo to fill the frame", disabled: off) { doc.frameEdit("Fill Frame") { try FrameOps.fit(.fill, id, in: &$0) } }
        PSBarButton(title: "Fit in Frame", help: "Size the photo to show whole in the frame", disabled: off) { doc.frameEdit("Fit in Frame") { try FrameOps.fit(.fit, id, in: &$0) } }
        PSBarButton(title: "Clear Frame", help: "Take the photo out, keep the frame", disabled: off) { doc.frameEdit("Clear Frame") { try FrameOps.clear(id, in: &$0) } }
    }
}

/// Properties for a frame: its box, what's in it, and what a move moves.
struct FrameProperties: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    var body: some View {
        if let r = FrameOps.rect(of: layer, in: doc.document) {
            VStack(alignment: .leading, spacing: 6) {
                Text("FRAME").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                HStack(spacing: 20) {
                    field("W:", r.width, 1) { CGRect(x: r.minX, y: r.minY, width: $0, height: r.height) }
                    field("H:", r.height, 1) { CGRect(x: r.minX, y: r.minY, width: r.width, height: $0) }
                }
                HStack(spacing: 20) {
                    field("X:", r.minX, -100_000) { CGRect(x: $0, y: r.minY, width: r.width, height: r.height) }
                    field("Y:", r.minY, -100_000) { CGRect(x: r.minX, y: $0, width: r.width, height: r.height) }
                }
                Text("Inset Image").font(.callout)
                HStack {
                    Button("Place Embedded…") { DocumentSession.shared.placeEmbedded(into: doc) }
                    Button("Place Linked…") { DocumentSession.shared.placeLinked(into: doc) }
                }
                .controlSize(.small).disabled(layer.locks.all)
                if !layer.isEmptyFrame {
                    Toggle("Move the photo inside the frame", isOn: Binding(get: { layer.vectorMask?.linked == false }, set: { doc.setMaskLinked(layer.id, !$0, vector: true) }))
                        .controlSize(.small).help("Off: the frame and its photo move together (the link between their thumbnails)")
                    HStack(spacing: 6) { FrameButtons(doc: doc, layer: layer) }
                }
            }
        }
    }

    private func field(_ label: String, _ v: Double, _ least: Double, _ make: @escaping (Double) -> CGRect) -> some View {
        ScrubbyField(label: label, value: v.rounded(), range: least...100_000, suffix: "px", decimals: 0, fieldWidth: 54, pointsPerUnit: 1, showsSlider: false,
                     enabled: layer.locks.canMove, begin: { doc.beginGesture(label: "Resize Frame") },
                     set: { n in let to = make(n); doc.live { try? FrameOps.setRect(layer.id, to, in: &$0) } }, end: { doc.endGesture() })
    }
}

extension DocumentModel {
    var canFrameLayers: Bool { !selectedLayerIDs.isEmpty && !selectedLayerIDs.contains { let l = document.layer($0); return l?.isBackground == true || l?.isFrame == true || l?.isArtboard == true } }
    var canConvertToFrame: Bool {
        guard selectedLayerIDs.count == 1, let l = activeLayer, !l.locks.all else { return false }
        switch l.content { case .shape, .text: return true; default: return false }
    }

    func frameFromLayers(name: String? = nil) {
        let ids = selectedLayerIDs, pkg = package
        var made: UUID?
        frameEdit("Frame from Layers") { made = try FrameOps.fromLayers(ids, name: name, in: &$0, package: pkg) }
        if let made, document.layer(made) != nil { select([made]) }
    }
    func convertToFrame() { if let id = activeLayerID { frameEdit("Convert to Frame") { try FrameOps.convert(id, in: &$0) } } }
    func removeFrame(_ id: UUID) {
        frameEdit("Remove Frame") { try FrameOps.remove(id, in: &$0) }
        if document.layer(id) == nil { select(document.layers.last.map { [$0.id] } ?? []) }
    }

    /// Frame from Layers…: asks the name first, as Photoshop does.
    func askFrameFromLayers() {
        let a = NSAlert(), f = NSTextField(string: selectedLayerIDs.count == 1 ? (activeLayer?.name ?? "") + " Frame" : FrameOps.nextName(in: document))
        a.messageText = "New Frame from Layers"
        a.informativeText = "Name:"
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        f.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = f.stringValue.trimmingCharacters(in: .whitespaces)
        frameFromLayers(name: n.isEmpty ? nil : n)
    }
}

/// Layer ▸ New's frame items.
struct FrameNewMenuItems: View {
    let doc: DocumentModel?
    var body: some View {
        Button("Frame from Layers…") { doc?.askFrameFromLayers() }.disabled(doc?.canFrameLayers != true)
        Button("Convert to Frame") { doc?.convertToFrame() }.disabled(doc?.canConvertToFrame != true)
    }
}

/// The Layers panel's right-click items for frames.
struct FrameLayerMenuItems: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    var body: some View {
        let l = doc.document.layer(layerID)
        let select = { if !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) } }
        if l?.isFrame == true {
            Button("Remove Frame") { doc.removeFrame(layerID) }.disabled(l?.locks.all == true)
        } else if l?.isGroup != true {
            Button("Frame from Layers…") { select(); doc.askFrameFromLayers() }.disabled(l?.isBackground == true)
            if case .shape? = l?.content { Button("Convert to Frame") { select(); doc.convertToFrame() } }
            if case .text? = l?.content { Button("Convert to Frame") { select(); doc.convertToFrame() } }
        }
    }
}
