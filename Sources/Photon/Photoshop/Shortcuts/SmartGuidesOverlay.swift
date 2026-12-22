import AppKit
import PhotonCore
import SwiftUI

// View ▸ Show ▸ Smart Guides and View ▸ Snap To (the maths is PhotonCore's SmartGuides.swift).
// A drag sets `doc.smartGuides`; the canvas view takes it away when the button comes up.

// MARK: - Snapping

/// View ▸ Snap and Snap To: canvas points and dragged boxes land on guides, grid lines, other
/// layers, slices and the canvas edges and centre when within 8 screen points. ⌃ held during a
/// drag turns it off.
@MainActor enum PSSnap {
    static var active: Bool { PSViewOptions.shared.snap && !paused }
    /// ⌃ held during the drag (the canvas view sets it).
    static var paused = false

    /// The straight lines to land on. `guides` false: only the canvas's own (a guide being moved).
    static func candidates(_ doc: DocumentModel, guides: Bool = true) -> (xs: [Double], ys: [Double]) {
        let o = PSViewOptions.shared, c = doc.document.canvas
        let w = Double(c.width), h = Double(c.height)
        var xs: [Double] = [], ys: [Double] = []
        if o.snapToBounds { xs = [0, w / 2, w]; ys = [0, h / 2, h] }
        guard guides else { return (xs, ys) }
        if o.snapToGuides, o.showsGuides {
            for g in doc.document.guides { if g.vertical { xs.append(g.position) } else { ys.append(g.position) } }
        }
        if o.snapToGrid, o.showsGrid {
            let step = PSPreferences.shared.gridStep(c), every = step / Double(max(PSPreferences.shared.gridSubdivisions, 1))
            // finer than the overlay draws: the main lines only
            let s = every * Double(doc.viewScale) >= 4 ? every : step
            if s > 0, w / s < 5000, h / s < 5000 { xs += stride(from: 0, through: w, by: s); ys += stride(from: 0, through: h, by: s) }
        }
        if o.snapToSlices, SliceUI.shared.show {
            for r in doc.document.slices.map(\.rect) { xs += [Double(r.minX), Double(r.maxX)]; ys += [Double(r.minY), Double(r.maxY)] }
        }
        return (xs, ys)
    }

    static func threshold(_ doc: DocumentModel) -> Double { 8 / Double(max(doc.viewScale, 0.0001)) }

    /// The other layers' boxes; measured once per change to the document.
    static func boxes(_ doc: DocumentModel, moving: Set<UUID> = []) -> [CGRect] {
        if let b = measured, b.doc == doc.id, b.revision == doc.revision, b.moving == moving { return b.boxes }
        let r = doc.smartGuideBoxes(moving: moving)
        measured = (doc.id, doc.revision, moving, r)
        return r
    }
    private static var measured: (doc: UUID, revision: Int, moving: Set<UUID>, boxes: [CGRect])?

    /// `p`, on the nearest line or layer edge or centre. `moving`: layers it doesn't go by.
    static func point(_ p: CGPoint, doc: DocumentModel, moving: Set<UUID> = []) -> CGPoint {
        guard active else { return p }
        var c = candidates(doc)
        if PSViewOptions.shared.snapToLayers {
            for b in boxes(doc, moving: moving) {
                c.xs += [b.minX, b.midX, b.maxX].map(Double.init); c.ys += [b.minY, b.midY, b.maxY].map(Double.init)
            }
        }
        let t = threshold(doc)
        return CGPoint(x: PSSnapMath.snap(Double(p.x), to: c.xs, threshold: t), y: PSSnapMath.snap(Double(p.y), to: c.ys, threshold: t))
    }

    /// A drag of `box` by `d`, landing among `boxes` (the layers that stay) and the lines.
    static func delta(_ d: CGPoint, box: CGRect?, doc: DocumentModel, boxes: [CGRect], shift: Bool = false) -> CGPoint {
        guard active, let box else { return d }
        let c = candidates(doc), o = PSViewOptions.shared
        let t = SmartGuides.Targets(xs: c.xs, ys: c.ys, boxes: o.snapToLayers ? boxes : [], spacing: o.showsSmartGuides)
        // ⇧ keeps the drag on its line: level and upright drags still land, slanted ones don't
        return SmartGuides.snap(d, box: box, to: t, threshold: threshold(doc),
                                x: !shift || (d.y == 0 && d.x != 0), y: !shift || (d.x == 0 && d.y != 0))
    }

    /// Where a handle dragged to `p` lands so that the box's side or corner is in place.
    static func handle(_ h: TransformBox.Handle, _ p: CGPoint, box: TransformBox, proportional: Bool, about: CGPoint?, doc: DocumentModel, boxes: [CGRect]) -> CGPoint {
        guard active, box.rotation == 0 else { return p }
        var c = candidates(doc)
        if PSViewOptions.shared.snapToLayers {
            for b in boxes { c.xs += [Double(b.minX), Double(b.maxX)]; c.ys += [Double(b.minY), Double(b.maxY)] }
        }
        let t = threshold(doc)
        let q = box.resized(h, to: p, proportional: proportional, about: about).position(of: h)
        let x = PSSnapMath.snap(Double(q.x), to: h.local.x == 0 ? [] : c.xs, threshold: t)
        let y = PSSnapMath.snap(Double(q.y), to: h.local.y == 0 ? [] : c.ys, threshold: t)
        let dx = x - Double(q.x), dy = y - Double(q.y)
        guard dx != 0 || dy != 0 else { return p }
        guard proportional, h.isCorner else { return CGPoint(x: x, y: y) }
        // in proportion the corner stays on its line from the anchor: the nearer of the two decides
        let a = box.point(about ?? CGPoint(x: -h.local.x, y: -h.local.y))
        let useX = dy == 0 || (dx != 0 && abs(dx) <= abs(dy))
        let from = Double(useX ? q.x - a.x : q.y - a.y)
        guard abs(from) > 1 else { return p }
        let k = (from + (useX ? dx : dy)) / from
        return CGPoint(x: Double(a.x) + Double(q.x - a.x) * k, y: Double(a.y) + Double(q.y - a.y) * k)
    }

    // MARK: The guides on screen

    /// Shows what `box` is in line with among `boxes`, and `extra` distances.
    static func show(_ box: CGRect?, doc: DocumentModel, boxes: [CGRect], spacing: Bool = true, extra: [SmartGuides.Gap] = []) {
        var g: SmartGuides?
        if PSViewOptions.shared.showsSmartGuides, let box, box.width > 0 || box.height > 0 {
            var m = SmartGuides.marks(for: box, among: boxes, canvas: doc.document.canvasRect, spacing: spacing)
            m.gaps += extra
            g = m.isEmpty ? nil : m
        }
        if doc.smartGuides != g { doc.smartGuides = g }
    }

    static func hide(_ doc: DocumentModel) { if doc.smartGuides != nil { doc.smartGuides = nil } }

    /// ⌘ over a layer: how far the selected layers are from it (or from the canvas's edges).
    static func showDistances(from box: CGRect?, at p: CGPoint, moving: Set<UUID>, doc: DocumentModel) {
        guard PSViewOptions.shared.showsSmartGuides, let box else { hide(doc); return }
        let d = doc.document
        let other = doc.layerHit(p).flatMap { id in moving.contains(id) ? nil : d.layer(id) }.flatMap { l in l.artboardRect ?? doc.renderer.visibleBounds(of: l, in: d) } ?? d.canvasRect
        let g = SmartGuides(gaps: SmartGuides.distances(from: box, to: other))
        let shown = g.isEmpty ? nil : g
        if doc.smartGuides != shown { doc.smartGuides = shown }
    }
}

extension DocumentModel {
    /// The selected layers' box on the canvas, upright: what Move snaps and measures.
    var movingBox: CGRect? {
        transformBoxForSelection().map(\.outerRect)
    }
    func smartGuideBoxes(moving: Set<UUID> = []) -> [CGRect] {
        document.smartGuideBoxes(moving: moving) { [renderer, document] in renderer.visibleBounds(of: $0, in: document) }
    }
    /// The top layer with something to see at a point of the canvas (Auto-Select), and all of them.
    func layerHit(_ p: CGPoint) -> UUID? { document.hitTest(p) { [renderer, document] in renderer.isVisible($0, at: $1, in: document) } }
    func layerHits(_ p: CGPoint) -> [UUID] { document.hitTestAll(p) { [renderer, document] in renderer.isVisible($0, at: $1, in: document) } }

    /// The layers a drag of the selected ones takes along.
    var movingLayers: Set<UUID> {
        Set(selectedLayerIDs + document.movableLayers(for: selectedLayerIDs) + document.movableArtboards(for: selectedLayerIDs))
    }
}

extension TransformBox {
    /// The upright rectangle round the box as it's turned.
    var outerRect: CGRect { .around(corners) }
}

extension PSPreferences {
    /// Gridline Every, in canvas px.
    func gridStep(_ c: DocCanvas) -> Double {
        let unit = rulerUnits == .percent ? Unit.pixels : rulerUnits
        return gridSpacing / unit.perPixel(ppi: c.ppi, extent: Double(c.width))
    }
}

// MARK: - Drawing

/// The lines and distances over the canvas.
struct SmartGuidesOverlay: View {
    @Bindable var doc: DocumentModel
    let mapping: CanvasMapping
    @Bindable var prefs = PSPreferences.shared

    var body: some View {
        if let g = doc.smartGuides {
            let color = prefs.smartGuideColor.color
            Canvas { ctx, _ in
                var p = Path()
                for l in g.lines {
                    p.move(to: mapping.toView(l.vertical ? CGPoint(x: l.position, y: l.from) : CGPoint(x: l.from, y: l.position)))
                    p.addLine(to: mapping.toView(l.vertical ? CGPoint(x: l.position, y: l.to) : CGPoint(x: l.to, y: l.position)))
                }
                for gap in g.gaps {
                    let a = mapping.toView(gap.from), b = mapping.toView(gap.to), n = hypot(b.x - a.x, b.y - a.y)
                    guard n > 0 else { continue }
                    let t = CGPoint(x: -(b.y - a.y) / n * 4, y: (b.x - a.x) / n * 4)
                    p.move(to: a); p.addLine(to: b)
                    for e in [a, b] { p.move(to: CGPoint(x: e.x - t.x, y: e.y - t.y)); p.addLine(to: CGPoint(x: e.x + t.x, y: e.y + t.y)) }
                }
                ctx.stroke(p, with: .color(color), lineWidth: 1)
                for gap in g.gaps { label(gap, color, ctx) }
            }
            .allowsHitTesting(false)
        }
    }

    /// The distance in the ruler's units, beside the line when it doesn't fit on it.
    private func label(_ gap: SmartGuides.Gap, _ color: Color, _ ctx: GraphicsContext) {
        let c = doc.document.canvas
        let s = RulerText.length(gap.length, doc, extent: gap.vertical ? c.height : c.width, whole: true) + " " + prefs.rulerUnits.short
        let text = ctx.resolve(Text(s).font(.system(size: 10, weight: .medium)).foregroundColor(prefs.smartGuideColor.isLight ? .black : .white))
        let size = text.measure(in: CGSize(width: 200, height: 40)), box = CGSize(width: size.width + 8, height: size.height + 2)
        let a = mapping.toView(gap.from), b = mapping.toView(gap.to)
        var mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let upright = abs(b.y - a.y) > abs(b.x - a.x), room = upright ? abs(b.y - a.y) - box.height : abs(b.x - a.x) - box.width
        if room < 6 { if upright { mid.x += box.width / 2 + 7 } else { mid.y += box.height / 2 + 7 } }
        let r = CGRect(x: mid.x - box.width / 2, y: mid.y - box.height / 2, width: box.width, height: box.height)
        ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(color))
        ctx.draw(text, at: mid)
    }
}

/// View ▸ Snap To.
struct SnapToMenuItems: View {
    var body: some View {
        let o = PSViewOptions.shared
        Button((o.snapToGuides ? "✓ " : "") + "Guides") { o.snapToGuides.toggle() }
        Button((o.snapToGrid ? "✓ " : "") + "Grid") { o.snapToGrid.toggle() }
        Button((o.snapToLayers ? "✓ " : "") + "Layers") { o.snapToLayers.toggle() }
        Button((o.snapToSlices ? "✓ " : "") + "Slices") { o.snapToSlices.toggle() }
        Button((o.snapToBounds ? "✓ " : "") + "Document Bounds") { o.snapToBounds.toggle() }
        Divider()
        Button("All") { o.snapToAll(true) }
        Button("None") { o.snapToAll(false) }
    }
}

/// Layer ▸ Align and Layer ▸ Distribute.
struct AlignMenus: View {
    let doc: DocumentModel?
    var body: some View {
        Menu("Align") {
            Button("Top Edges") { doc?.align(.top) }
            Button("Vertical Centers") { doc?.align(.verticalCenter) }
            Button("Bottom Edges") { doc?.align(.bottom) }
            Divider()
            Button("Left Edges") { doc?.align(.left) }
            Button("Horizontal Centers") { doc?.align(.horizontalCenter) }
            Button("Right Edges") { doc?.align(.right) }
        }
        .disabled(doc?.canAlign != true)
        Menu("Distribute") {
            Button("Top Edges") { doc?.distribute(.top) }
            Button("Vertical Centers") { doc?.distribute(.verticalCenter) }
            Button("Bottom Edges") { doc?.distribute(.bottom) }
            Divider()
            Button("Left Edges") { doc?.distribute(.left) }
            Button("Horizontal Centers") { doc?.distribute(.horizontalCenter) }
            Button("Right Edges") { doc?.distribute(.right) }
            Divider()
            Button("Horizontally") { doc?.distributeSpacing(horizontal: true) }
            Button("Vertically") { doc?.distributeSpacing(horizontal: false) }
        }
        .disabled(doc?.canDistribute != true)
    }
}
