import AppKit
import PhotonCore
import SwiftUI

// Owner: artboards & slice agent. Photoshop's Artboard tool (V group, ⇧V cycles with Move):
// drag on the pasteboard or canvas to make an artboard, drag inside one to move it with its
// layers, drag its edges or corners to resize it, click the "+" beside the selected artboard to
// add one next to it (⌥: a copy with its layers). The options bar has the Size presets, W/H,
// Make Portrait / Landscape and Add New Artboard.

@MainActor final class ArtboardToolHandler: CanvasToolHandler {
    static let shared = ArtboardToolHandler()

    private enum Drag {
        case create(start: CGPoint, id: UUID?)
        case move(id: UUID, start: CGPoint, rect: CGRect, transforms: [UUID: LayerTransform])
        case resize(id: UUID, handle: TransformBox.Handle, start: CGPoint, rect: CGRect)
    }
    private var drag: Drag?

    /// The artboard the tool works on: the selected one (or the one holding the active layer).
    func target(_ doc: DocumentModel) -> DocLayer? { doc.activeArtboardID.flatMap { doc.document.layer($0) } }

    static func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// The "+" buttons' centres (view points): 22 points outside the middle of each side.
    static func plusPoints(_ r: CGRect, mapping m: CanvasMapping) -> [(ArtboardOps.Side, CGPoint)] {
        let c = CGPoint(x: r.midX, y: r.midY)
        func out(_ edge: CGPoint) -> CGPoint {
            let e = m.toView(edge), o = m.toView(c)
            let dx = e.x - o.x, dy = e.y - o.y, len = max(hypot(dx, dy), 0.001)
            return CGPoint(x: e.x + dx / len * 22, y: e.y + dy / len * 22)
        }
        return [(.top, out(CGPoint(x: r.midX, y: r.minY))), (.right, out(CGPoint(x: r.maxX, y: r.midY))),
                (.bottom, out(CGPoint(x: r.midX, y: r.maxY))), (.left, out(CGPoint(x: r.minX, y: r.midY)))]
    }

    func plus(at view: CGPoint, doc: DocumentModel) -> ArtboardOps.Side? {
        guard let r = target(doc)?.artboardRect else { return nil }
        return Self.plusPoints(r, mapping: doc.mapping).first { hypot($0.1.x - view.x, $0.1.y - view.y) <= 9 }?.0
    }

    func handle(at p: CGPoint, doc: DocumentModel) -> TransformBox.Handle? {
        guard let r = target(doc)?.artboardRect else { return nil }
        return QuadGesture.handle(at: p, in: Self.corners(r), radius: handleRadius(doc))
    }

    // MARK: Pointer

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        drag = nil
        if let side = plus(at: e.viewPoint, doc: doc), let t = target(doc) {
            doc.addArtboardBeside(t.id, side: side, duplicate: e.modifiers.contains(.option))
            return
        }
        if let h = handle(at: e.point, doc: doc), let t = target(doc), let r = t.artboardRect, t.locks.canMove {
            doc.beginGesture(label: "Resize Artboard")
            drag = .resize(id: t.id, handle: h, start: e.point, rect: r)
            return
        }
        if let ab = doc.document.artboard(at: e.point) {
            if !doc.selectedLayerIDs.contains(ab.id) { doc.select([ab.id]) }
            guard ab.locks.canMove, let r = ab.artboardRect else { return }
            let placed = doc.document.movableLayers(for: [ab.id])
            let starts = Dictionary(uniqueKeysWithValues: placed.compactMap { id in doc.document.layer(id)?.content.transform.map { (id, $0) } })
            doc.beginGesture(label: "Move Artboard")
            drag = .move(id: ab.id, start: e.point, rect: r, transforms: starts)
            return
        }
        drag = .create(start: e.point, id: nil)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let d = drag else { return }
        switch d {
        case .create(let start, let id):
            var r = CGRect(x: min(start.x, e.point.x), y: min(start.y, e.point.y), width: abs(e.point.x - start.x), height: abs(e.point.y - start.y))
            if e.modifiers.contains(.shift) { let s = max(r.width, r.height); r.size = CGSize(width: s, height: s) }
            r = r.integral
            guard r.width >= 2, r.height >= 2 else { return }
            if let id {
                doc.live { $0.update(id) { l in l.artboard?.rect = r } }
            } else {
                doc.beginGesture(label: "New Artboard")
                var made: UUID?
                doc.live { made = ArtboardOps.add(r, to: &$0, grow: false) }
                if let made { doc.select([made]); drag = .create(start: start, id: made) }
            }
        case .move(let id, let start, let rect, let transforms):
            var dx = e.point.x - start.x, dy = e.point.y - start.y
            if e.modifiers.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            dx = dx.rounded(); dy = dy.rounded()
            doc.live { d in
                for (lid, t) in transforms { var u = t; u.x += Double(dx); u.y += Double(dy); d.update(lid) { $0.content.transform = u } }
                d.update(id) { $0.artboard?.rect = rect.offsetBy(dx: dx, dy: dy) }
            }
        case .resize(let id, let h, let start, let rect):
            let r = Self.resized(rect, handle: h, by: CGPoint(x: e.point.x - start.x, y: e.point.y - start.y), keepRatio: e.modifiers.contains(.shift))
            doc.live { $0.update(id) { $0.artboard?.rect = r } }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let d = drag else { return }
        drag = nil
        switch d {
        case .create(_, let id):
            guard id != nil else { return }
            doc.growCanvasForArtboards()
            doc.endGesture(label: "New Artboard")
        case .move:
            doc.growCanvasForArtboards()
            doc.endGesture(label: "Move Artboard")
        case .resize:
            doc.growCanvasForArtboards()
            doc.endGesture(label: "Resize Artboard")
        }
    }

    /// A rectangle with one handle dragged by `d` (whole pixels, at least 1 px).
    static func resized(_ r: CGRect, handle h: TransformBox.Handle, by d: CGPoint, keepRatio: Bool = false) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if h.local.x < 0 { minX = min(r.maxX - 1, r.minX + d.x) }
        if h.local.x > 0 { maxX = max(r.minX + 1, r.maxX + d.x) }
        if h.local.y < 0 { minY = min(r.maxY - 1, r.minY + d.y) }
        if h.local.y > 0 { maxY = max(r.minY + 1, r.maxY + d.y) }
        var out = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if keepRatio, h.local.x != 0, h.local.y != 0, r.height > 0 {
            let k = r.width / r.height
            if out.width / max(out.height, 1) > k { out.size.height = out.width / k } else { out.size.width = out.height * k }
            if h.local.x < 0 { out.origin.x = r.maxX - out.width }
            if h.local.y < 0 { out.origin.y = r.maxY - out.height }
        }
        return out.integral
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let (dx, dy) = arrowDelta(event), let t = target(doc), t.locks.canMove else { return false }
        doc.artboardEdit("Nudge") { ArtboardOps.move(t.id, dx: dx, dy: dy, in: &$0, grow: false) }
        return true
    }

    // MARK: Drawing and cursor

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let r = target(doc)?.artboardRect else { return nil }
        let q = Self.corners(r).map(mapping.toView)
        let handles = TransformBox.Handle.allCases.map { mapping.toView(QuadGesture.position(of: $0, in: Self.corners(r))) }
        let plus = Self.plusPoints(r, mapping: mapping).map(\.1)
        return AnyView(Canvas { ctx, _ in
            var outline = Path()
            outline.addLines(q); outline.closeSubpath()
            ctx.stroke(outline, with: .color(Color(red: 0.2, green: 0.55, blue: 1)), lineWidth: 1.5)
            for h in handles {
                let b = CGRect(x: h.x - 3.5, y: h.y - 3.5, width: 7, height: 7)
                ctx.fill(Path(b), with: .color(.white))
                ctx.stroke(Path(b), with: .color(Color(red: 0.2, green: 0.55, blue: 1)), lineWidth: 1)
            }
            for p in plus {
                let c = CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)
                ctx.fill(Path(ellipseIn: c), with: .color(Color.black.opacity(0.55)))
                ctx.stroke(Path(ellipseIn: c), with: .color(.white.opacity(0.85)), lineWidth: 1)
                var cross = Path()
                cross.move(to: CGPoint(x: p.x - 4, y: p.y)); cross.addLine(to: CGPoint(x: p.x + 4, y: p.y))
                cross.move(to: CGPoint(x: p.x, y: p.y - 4)); cross.addLine(to: CGPoint(x: p.x, y: p.y + 4))
                ctx.stroke(cross, with: .color(.white), lineWidth: 1.5)
            }
        })
    }

    var cursor: NSCursor { PSCursors.cursor(.artboard) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, plus(at: v, doc: doc) != nil { return PSCursors.cursor(.blackArrow) }
        if let p = c.point, let r = target(doc)?.artboardRect, let h = handle(at: p, doc: doc) {
            let q = Self.corners(r)
            return PSCursors.cursor(.scale(angle: handleViewAngle(q, h, c.mapping) % 180))
        }
        return c.standard(.artboard)
    }

    // MARK: Options bar

    private static var installed = false
    static func installOptionsBar() {
        guard !installed else { return }
        installed = true
        PSOptionsBar.register(.artboard) { s, d in AnyView(ArtboardOptionsBar(session: s, doc: d)) }
    }
}

/// The Artboard tool's options bar: Size (presets), W, H, Make Portrait / Make Landscape, Add New Artboard.
struct ArtboardOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    /// The size new artboards get when none is selected.
    @AppStorage("ps.artboard.size") private var sizeSpec = "1080x1350"

    private var target: DocLayer? { doc.flatMap { d in ArtboardToolHandler.shared.target(d) } }
    private var size: CGSize {
        if let r = target?.artboardRect { return r.size }
        let p = sizeSpec.split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : CGSize(width: 1080, height: 1350)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("Size:").foregroundStyle(.secondary)
            Menu(target?.artboard?.presetName ?? "Custom") {
                ForEach(ArtboardPreset.groups, id: \.self) { g in
                    Section(g) {
                        ForEach(ArtboardPreset.all.filter { $0.group == g }) { p in
                            Button("\(p.name)  \(p.sizeLabel)") { choose(p) }
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
            dimension("W", size.width) { setSize(CGSize(width: $0, height: size.height)) }
            Button { setSize(CGSize(width: size.height, height: size.width)) } label: { Image(systemName: "arrow.left.arrow.right") }
                .buttonStyle(.borderless).help("Swap width and height")
            dimension("H", size.height) { setSize(CGSize(width: size.width, height: $0)) }
            PSBarButton(title: "", symbol: "rectangle.portrait", help: "Make Portrait") { orient(true) }
            PSBarButton(title: "", symbol: "rectangle", help: "Make Landscape") { orient(false) }
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            PSBarButton(title: "Add New Artboard", symbol: "plus.rectangle.on.rectangle", help: "An artboard of this size beside the others") {
                guard let doc else { return }
                doc.newArtboard(name: ArtboardOps.nextName(in: doc.document), size: size,
                                preset: target?.artboard?.presetName)
            }
            Text(target.map { "“\($0.name)”" } ?? "Drag to make an artboard").foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func dimension(_ label: String, _ v: CGFloat, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label + ":").foregroundStyle(.secondary)
            TextField("", value: Binding(get: { Double(v) }, set: { if $0 >= 1, $0 != Double(v) { set($0.rounded()) } }),
                      format: .number.precision(.fractionLength(0)).grouping(.never))
                .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 60)
            Text("px").foregroundStyle(.secondary)
        }
    }

    private func choose(_ p: ArtboardPreset) {
        guard let doc else { return }
        if let t = target { doc.applyArtboardPreset(t.id, p) } else {
            let s = p.pixels(ppi: doc.document.canvas.ppi)
            sizeSpec = "\(Int(s.width))x\(Int(s.height))"
        }
    }

    private func setSize(_ s: CGSize) {
        if let doc, let t = target, let r = t.artboardRect {
            doc.artboardEdit("Resize Artboard") { d in
                ArtboardOps.resize(t.id, to: CGRect(origin: r.origin, size: s), in: &d, grow: false)
                d.update(t.id) { $0.artboard?.presetName = nil }
            }
        } else {
            sizeSpec = "\(Int(s.width))x\(Int(s.height))"
        }
    }

    private func orient(_ portrait: Bool) {
        if let doc, let t = target { doc.orientArtboard(t.id, portrait: portrait); return }
        let s = size
        if (s.height >= s.width) != portrait { sizeSpec = "\(Int(s.height))x\(Int(s.width))" }
    }
}
