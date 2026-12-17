import AppKit
import PhotonCore
import SwiftUI

/// View menu state in Photoshop mode: rulers, extras (guides, grid, selection edges), snap,
/// proof colours, and the temporary zoom keys. App-wide, like Photoshop's View menu.
@MainActor @Observable final class PSViewOptions {
    static let shared = PSViewOptions()

    var rulers = false
    /// ⌘H: guides, grid and selection edges together.
    var extras = true
    var guides = true
    var grid = false
    var snap = true
    var lockGuides = false
    var proofColors = false
    var gamutWarning = false
    /// ⌘Space (in) / ⌥⌘Space (out) held: clicks zoom whatever the tool.
    var tempZoom: TempZoom?
    enum TempZoom { case zoomIn, zoomOut }

    var showsGuides: Bool { extras && guides }
    var showsGrid: Bool { extras && grid }
    var showsSelectionEdges: Bool { extras }

    /// The canvas's soft proof (nil = off): Lightroom mode's proof profile when it has one.
    var proof: SoftProofSettings? {
        guard proofColors || gamutWarning else { return nil }
        var s = DocumentSession.shared.library?.softProof ?? SoftProofSettings()
        s.gamutWarning = gamutWarning
        return s
    }
}

// MARK: - Snapping

/// View ▸ Snap: canvas points and dragged boxes land on guides and the canvas edges and centre
/// when within 8 screen points.
@MainActor enum PSSnap {
    static var active: Bool { PSViewOptions.shared.snap }

    static func candidates(_ doc: DocumentModel) -> (xs: [Double], ys: [Double]) {
        let w = Double(doc.document.canvas.width), h = Double(doc.document.canvas.height)
        var xs = [0, w / 2, w], ys = [0, h / 2, h]
        if PSViewOptions.shared.showsGuides {
            for g in doc.document.guides { if g.vertical { xs.append(g.position) } else { ys.append(g.position) } }
        }
        return (xs, ys)
    }

    static func threshold(_ doc: DocumentModel) -> Double { 8 / Double(max(doc.viewScale, 0.0001)) }

    static func point(_ p: CGPoint, doc: DocumentModel) -> CGPoint {
        guard active else { return p }
        let c = candidates(doc), t = threshold(doc)
        return CGPoint(x: PSSnapMath.snap(Double(p.x), to: c.xs, threshold: t), y: PSSnapMath.snap(Double(p.y), to: c.ys, threshold: t))
    }

    static func delta(_ d: CGPoint, box: CGRect?, doc: DocumentModel) -> CGPoint {
        guard active, let box else { return d }
        let c = candidates(doc)
        return PSSnapMath.snapDelta(d, box: box, xs: c.xs, ys: c.ys, threshold: threshold(doc))
    }
}

// MARK: - Canvas overlay: grid, guides, rulers

/// Drawn over the canvas (DocCanvasView): the grid, the guides (draggable with the Move tool) and
/// the rulers along the top and left (drag out of one to make a guide).
struct PSViewExtrasOverlay: View {
    @Bindable var doc: DocumentModel
    let mapping: CanvasMapping
    @Bindable var options = PSViewOptions.shared
    @Bindable var prefs = PSPreferences.shared
    @State private var newGuide: (vertical: Bool, pos: CGFloat)?
    @State private var movingGuide: (index: Int, pos: CGFloat)?

    static let rulerSize: CGFloat = 16

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if options.showsGrid { grid.allowsHitTesting(false) }
                if options.showsGuides { guides(size: g.size) }
                if let n = newGuide { guideLine(vertical: n.vertical, at: n.pos, size: g.size).allowsHitTesting(false) }
                if options.rulers { rulers(size: g.size) }
            }
        }
    }

    // MARK: Grid

    private var grid: some View {
        Canvas { ctx, size in
            let c = doc.document.canvas
            let unit = prefs.rulerUnits == .percent ? PSPreferences.Unit.pixels : prefs.rulerUnits
            let stepPx = prefs.gridSpacing / unit.perPixel(ppi: c.ppi, extent: Double(c.width))
            guard stepPx > 0 else { return }
            let sub = stepPx / Double(max(prefs.gridSubdivisions, 1))
            // too dense on screen: skip subdivisions (and the grid when even the lines crowd)
            let scale = Double(mapping.scale)
            let color = prefs.gridColor.color
            func lines(every s: Double, opacity: Double) {
                guard s * scale >= 4 else { return }
                var p = Path()
                var x = 0.0
                while x <= Double(c.width) + 0.01 {
                    p.move(to: mapping.toView(CGPoint(x: x, y: 0))); p.addLine(to: mapping.toView(CGPoint(x: x, y: Double(c.height)))); x += s
                }
                var y = 0.0
                while y <= Double(c.height) + 0.01 {
                    p.move(to: mapping.toView(CGPoint(x: 0, y: y))); p.addLine(to: mapping.toView(CGPoint(x: Double(c.width), y: y))); y += s
                }
                ctx.stroke(p, with: .color(color.opacity(opacity)), lineWidth: 0.5)
            }
            if prefs.gridSubdivisions > 1 { lines(every: sub, opacity: 0.35) }
            lines(every: stepPx, opacity: 0.8)
            _ = size
        }
    }

    // MARK: Guides

    private func guides(size: CGSize) -> some View {
        let canMove = !options.lockGuides && DocumentSession.shared.tool == .move
        return ZStack(alignment: .topLeading) {
            ForEach(Array(doc.document.guides.enumerated()), id: \.offset) { i, g in
                let pos = movingGuide?.index == i ? movingGuide!.pos : viewPos(g)
                guideLine(vertical: g.vertical, at: pos, size: size)
                    .allowsHitTesting(false)
                if canMove {
                    // a thin strip over the guide picks it up (Move tool, guides not locked)
                    Rectangle().fill(Color.white.opacity(0.001))
                        .frame(width: g.vertical ? 7 : size.width, height: g.vertical ? size.height : 7)
                        .position(x: g.vertical ? pos : size.width / 2, y: g.vertical ? size.height / 2 : pos)
                        .onHover { $0 ? (g.vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() : NSCursor.pop() }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("psExtras"))
                            .onChanged { v in movingGuide = (i, g.vertical ? v.location.x : v.location.y) }
                            .onEnded { v in moveGuide(i, vertical: g.vertical, to: v.location, size: size) })
                }
            }
        }
        .coordinateSpace(name: "psExtras")
    }

    private func viewPos(_ g: DocGuide) -> CGFloat {
        let p = mapping.toView(g.vertical ? CGPoint(x: g.position, y: 0) : CGPoint(x: 0, y: g.position))
        return g.vertical ? p.x : p.y
    }

    private func guideLine(vertical: Bool, at pos: CGFloat, size: CGSize) -> some View {
        Path { p in
            if vertical { p.move(to: CGPoint(x: pos, y: 0)); p.addLine(to: CGPoint(x: pos, y: size.height)) }
            else { p.move(to: CGPoint(x: 0, y: pos)); p.addLine(to: CGPoint(x: size.width, y: pos)) }
        }
        .stroke(prefs.guideColor.color, lineWidth: 1)
    }

    /// Canvas px along one axis for a view position.
    private func canvasPos(_ v: CGFloat, vertical: Bool) -> Double {
        let p = mapping.toCanvas(vertical ? CGPoint(x: v, y: mapping.center.y) : CGPoint(x: mapping.center.x, y: v))
        return (Double(vertical ? p.x : p.y)).rounded()
    }

    private func moveGuide(_ i: Int, vertical: Bool, to loc: CGPoint, size: CGSize) {
        movingGuide = nil
        let outside = loc.x < Self.rulerSize * (options.rulers ? 1 : 0) || loc.y < Self.rulerSize * (options.rulers ? 1 : 0)
            || loc.x > size.width || loc.y > size.height
        if outside {
            doc.change(label: "Delete Guide") { d in if i < d.guides.count { d.guides.remove(at: i) } }
        } else {
            let pos = canvasPos(vertical ? loc.x : loc.y, vertical: vertical)
            doc.change(label: "Move Guide") { d in if i < d.guides.count { d.guides[i].position = pos } }
        }
    }

    // MARK: Rulers

    private func rulers(size: CGSize) -> some View {
        let s = Self.rulerSize
        return ZStack(alignment: .topLeading) {
            ruler(horizontal: true, length: size.width)
                .frame(width: size.width, height: s)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("psExtras"))
                    .onChanged { v in if !options.lockGuides { newGuide = (false, v.location.y) } }
                    .onEnded { v in addGuide(vertical: false, at: v.location) })
            ruler(horizontal: false, length: size.height)
                .frame(width: s, height: size.height)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("psExtras"))
                    .onChanged { v in if !options.lockGuides { newGuide = (true, v.location.x) } }
                    .onEnded { v in addGuide(vertical: true, at: v.location) })
            Rectangle().fill(PSLook.bar).frame(width: s, height: s)
                .overlay(Text(prefs.rulerUnits.short).font(.system(size: 7)).foregroundStyle(.secondary))
        }
        .coordinateSpace(name: "psExtras")
    }

    private func addGuide(vertical: Bool, at loc: CGPoint) {
        newGuide = nil
        guard !options.lockGuides else { return }
        let v = vertical ? loc.x : loc.y
        guard v > Self.rulerSize else { return }                         // dropped back on the ruler
        var pos = canvasPos(v, vertical: vertical)
        if PSSnap.active {
            let c = PSSnap.candidates(doc)
            pos = PSSnapMath.snap(pos, to: vertical ? c.xs : c.ys, threshold: PSSnap.threshold(doc))
        }
        doc.change(label: "New Guide") { $0.guides.append(DocGuide(vertical: vertical, position: pos)) }
        options.guides = true
        options.extras = true
    }

    /// Ticks and numbers in the preference units, along the canvas's own axis (view rotation aside).
    private func ruler(horizontal: Bool, length: CGFloat) -> some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(PSLook.bar))
            let c = doc.document.canvas
            let extent = Double(horizontal ? c.width : c.height)
            let perPx = prefs.rulerUnits.perPixel(ppi: c.ppi, extent: extent)
            // view points per unit
            let scale = Double(mapping.scale) / perPx
            guard scale > 0 else { return }
            let major = Self.niceStep(minimum: 60 / scale)
            let minor = major / (major / Self.niceStep(minimum: 6 / scale) >= 10 ? 10 : 5)
            let originView = Double(horizontal ? mapping.toView(.zero).x : mapping.toView(.zero).y)
            let firstUnit = (-originView / scale / minor).rounded(.down) * minor
            var u = firstUnit
            var ticks = Path()
            while true {
                let v = originView + u * scale
                if v > Double(length) { break }
                let isMajor = abs((u / major).rounded() - u / major) < 1e-6
                let len: Double = isMajor ? Double(horizontal ? size.height : size.width) : 4
                if horizontal {
                    ticks.move(to: CGPoint(x: v, y: Double(size.height))); ticks.addLine(to: CGPoint(x: v, y: Double(size.height) - len))
                } else {
                    ticks.move(to: CGPoint(x: Double(size.width), y: v)); ticks.addLine(to: CGPoint(x: Double(size.width) - len, y: v))
                }
                if isMajor {
                    let label = Text(Self.format(u)).font(.system(size: 8)).foregroundColor(.secondary)
                    if horizontal { ctx.draw(label, at: CGPoint(x: v + 2, y: 1), anchor: .topLeading) }
                    else {
                        var c2 = ctx
                        c2.translateBy(x: 1, y: v + 2)
                        c2.rotate(by: .degrees(-90))
                        c2.draw(label, at: .zero, anchor: .topTrailing)
                    }
                }
                u += minor
            }
            ctx.stroke(ticks, with: .color(.white.opacity(0.45)), lineWidth: 0.5)
            var edge = Path()
            if horizontal { edge.move(to: CGPoint(x: 0, y: size.height - 0.25)); edge.addLine(to: CGPoint(x: size.width, y: size.height - 0.25)) }
            else { edge.move(to: CGPoint(x: size.width - 0.25, y: 0)); edge.addLine(to: CGPoint(x: size.width - 0.25, y: size.height)) }
            ctx.stroke(edge, with: .color(.black.opacity(0.6)), lineWidth: 0.5)
        }
    }

    /// The smallest 1, 2, 5 × 10ⁿ step at least `minimum`.
    static func niceStep(minimum: Double) -> Double {
        guard minimum > 0, minimum.isFinite else { return 1 }
        let p = pow(10, floor(log10(minimum)))
        for m in [1.0, 2, 5, 10] where p * m >= minimum { return p * m }
        return p * 10
    }

    static func format(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(format: "%g", r)
    }
}
