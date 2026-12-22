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
    /// A guide being dragged (out of a ruler: index nil), in view points along its axis.
    var guideDrag: PSGuideDrag?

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

/// Drawn over the canvas (DocCanvasView): the grid, the guides and the rulers along the top and
/// left. Drawing only: the canvas view routes the pointer to `PSGuideDrag` (drag out of a ruler for
/// a new guide; with the Move tool, drag a guide to move it, off the canvas to delete it).
struct PSViewExtrasOverlay: View {
    @Bindable var doc: DocumentModel
    let mapping: CanvasMapping
    @Bindable var options = PSViewOptions.shared
    @Bindable var prefs = PSPreferences.shared

    static let rulerSize: CGFloat = 16

    var body: some View {
        let _ = doc.followLive()
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if options.showsGrid { grid }
                if options.showsGuides {
                    ForEach(Array(doc.document.guides.enumerated()), id: \.offset) { i, gd in
                        if options.guideDrag?.index != i { guideLine(vertical: gd.vertical, at: PSGuideDrag.viewPos(gd, mapping), size: g.size) }
                    }
                }
                if let d = options.guideDrag { guideLine(vertical: d.vertical, at: d.viewPos, size: g.size) }
                if options.rulers { rulers(size: g.size) }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Grid

    private var grid: some View {
        Canvas { ctx, size in
            let c = doc.document.canvas
            let unit = prefs.rulerUnits == .percent ? PSPreferences.Unit.pixels : prefs.rulerUnits
            let stepPx = prefs.gridSpacing / unit.perPixel(ppi: c.ppi, extent: Double(c.width))
            guard stepPx > 0 else { return }
            let sub = stepPx / Double(max(prefs.gridSubdivisions, 1))
            let scale = Double(mapping.scale)
            let color = prefs.gridColor.color
            // lines closer than 4 points on screen are skipped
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

    private func guideLine(vertical: Bool, at pos: CGFloat, size: CGSize) -> some View {
        Path { p in
            if vertical { p.move(to: CGPoint(x: pos, y: 0)); p.addLine(to: CGPoint(x: pos, y: size.height)) }
            else { p.move(to: CGPoint(x: 0, y: pos)); p.addLine(to: CGPoint(x: size.width, y: pos)) }
        }
        .stroke(prefs.guideColor.color, lineWidth: 1)
    }

    // MARK: Rulers

    private func rulers(size: CGSize) -> some View {
        let s = Self.rulerSize
        return ZStack(alignment: .topLeading) {
            ruler(horizontal: true, length: size.width).frame(width: size.width, height: s)
            ruler(horizontal: false, length: size.height).frame(width: s, height: size.height)
            Rectangle().fill(PSLook.bar).frame(width: s, height: s)
                .overlay(Text(prefs.rulerUnits.short).font(.system(size: 7)).foregroundStyle(.secondary))
        }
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

// MARK: - Guide dragging (routed from the canvas view)

/// A guide on the move: out of a ruler (a new one) or an existing one with the Move tool.
struct PSGuideDrag: Equatable {
    var index: Int?
    var vertical: Bool
    var viewPos: CGFloat

    static func viewPos(_ g: DocGuide, _ m: CanvasMapping) -> CGFloat {
        let p = m.toView(g.vertical ? CGPoint(x: g.position, y: 0) : CGPoint(x: 0, y: g.position))
        return g.vertical ? p.x : p.y
    }

    /// A mouse-down at view point `p` that picks up a guide, or nil.
    @MainActor static func begin(at p: CGPoint, doc: DocumentModel, tool: PSTool, mapping m: CanvasMapping) -> PSGuideDrag? {
        let o = PSViewOptions.shared
        guard !o.lockGuides else { return nil }
        let r = PSViewExtrasOverlay.rulerSize
        if o.rulers {
            if p.y < r, p.x >= r { return PSGuideDrag(index: nil, vertical: false, viewPos: p.y) }   // top ruler: a horizontal guide
            if p.x < r, p.y >= r { return PSGuideDrag(index: nil, vertical: true, viewPos: p.x) }    // left ruler: a vertical one
        }
        guard tool == .move, o.showsGuides else { return nil }
        for (i, g) in doc.document.guides.enumerated() where abs((g.vertical ? p.x : p.y) - viewPos(g, m)) <= 3 {
            return PSGuideDrag(index: i, vertical: g.vertical, viewPos: g.vertical ? p.x : p.y)
        }
        return nil
    }

    /// The cursor over `p` when it would pick up a guide (Move tool).
    @MainActor static func cursor(at p: CGPoint, doc: DocumentModel, tool: PSTool, mapping m: CanvasMapping) -> NSCursor? {
        guard let d = begin(at: p, doc: doc, tool: tool, mapping: m) else { return nil }
        return d.vertical ? .resizeLeftRight : .resizeUpDown
    }

    mutating func move(to p: CGPoint) { viewPos = vertical ? p.x : p.y }

    /// Drops it: adds/moves the guide (snapped to the canvas edges and centre when Snap is on), or
    /// deletes it when dropped back on the ruler or off the canvas view.
    @MainActor func end(at p: CGPoint, doc: DocumentModel, mapping m: CanvasMapping, viewSize: CGSize) {
        let r = PSViewExtrasOverlay.rulerSize * (PSViewOptions.shared.rulers ? 1 : 0)
        let v = vertical ? p.x : p.y
        let outside = v < r || v > (vertical ? viewSize.width : viewSize.height)
        let cp = m.toCanvas(vertical ? CGPoint(x: v, y: m.center.y) : CGPoint(x: m.center.x, y: v))
        var pos = Double(vertical ? cp.x : cp.y).rounded()
        if PSSnap.active {
            let c = PSSnap.candidates(doc)
            pos = PSSnapMath.snap(pos, to: (vertical ? c.xs : c.ys).enumerated().filter { index == nil || $0.offset < 3 }.map(\.element),
                                  threshold: PSSnap.threshold(doc))
        }
        if let i = index {
            if outside { doc.change(label: "Delete Guide") { d in if i < d.guides.count { d.guides.remove(at: i) } } }
            else { doc.change(label: "Move Guide") { d in if i < d.guides.count { d.guides[i].position = pos } } }
        } else if !outside {
            doc.change(label: "New Guide") { $0.guides.append(DocGuide(vertical: vertical, position: pos)) }
            PSViewOptions.shared.guides = true
            PSViewOptions.shared.extras = true
        }
    }
}
