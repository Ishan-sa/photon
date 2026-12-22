import AppKit
import PhotonCore
import SwiftUI

// Owner: shapes agent. Rectangle, Ellipse, Polygon, Line (U) making shape layers; live shape
// properties; fill/stroke options; Pen in Shape mode. The rest lives in Photoshop/Shapes/.

/// Rectangle, Ellipse, Polygon and Line: drag to draw (⇧ square/circle/snapped angle, ⌥ from the
/// centre), click for a dialog with exact sizes. In Shape mode each makes a shape layer (⇧ at the
/// start adds to the active shape layer instead); Path mode draws into the Work Path; Pixels mode
/// fills the outline on the active pixel layer with the foreground colour.
final class ShapeToolHandler: CanvasToolHandler {
    static let shared = ShapeToolHandler()

    private enum Target {
        case newLayer
        case component(UUID, PathOperation)
        case path
        case pixels
    }

    private var target: Target = .newLayer
    private var tool: PSTool = .rectangle
    private var start: CGPoint = .zero
    private var downView: CGPoint = .zero
    /// Space held mid-drag: the shape moves with the pointer instead of growing (Photoshop).
    private var spaceFrom: CGPoint?
    private var pressed = false
    private var started = false
    private var layerID: UUID?
    private var base: ShapeContent?
    private var before: PhotonDocument?
    private var beforeSelection: [UUID] = []

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let o = ShapeOptions.shared
        tool = session.tool
        start = PSSnap.point(e.point, doc: doc); downView = e.viewPoint; spaceFrom = nil
        pressed = true; started = false; layerID = nil; base = nil; before = nil
        switch o.mode {
        case .path: target = .path
        case .pixels: target = .pixels
        case .shape:
            if let a = doc.activeShape, a.shape.transform.scaleX != 0, e.modifiers.contains(.shift) || o.combine != .newLayer {
                // ⇧ at the start: Combine with the active shape (or the options bar's operation)
                var op = PathOperation.combine
                if case .op(let x) = o.combine, !e.modifiers.contains(.shift) { op = x }
                target = .component(a.id, op)
            } else {
                target = .newLayer
            }
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard pressed else { return }
        if !started {
            guard hypot(e.viewPoint.x - downView.x, e.viewPoint.y - downView.y) >= 3 else { return }
            started = true
        }
        if session.spaceHand {
            if let from = spaceFrom { start.x += e.point.x - from.x; start.y += e.point.y - from.y }
            spaceFrom = e.point
        } else {
            spaceFrom = nil
        }
        // View ▸ Snap (⇧ has its own places) and Smart Guides; not by the shape being drawn
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option), own = Set([layerID].compactMap { $0 })
        let p = shift || session.spaceHand || tool == .polygon ? e.point : PSSnap.point(e.point, doc: doc, moving: own)
        let g = Self.geometry(tool, from: start, to: p, shift: shift, option: option, options: .shared)
        apply(g, doc: doc, session: session)
        if tool != .polygon, tool != .line, !shift {
            let w = abs(p.x - start.x), h = abs(p.y - start.y)
            PSSnap.show(option ? CGRect(x: start.x - w, y: start.y - h, width: 2 * w, height: 2 * h) : .around([start, p]),
                        doc: doc, boxes: PSSnap.boxes(doc, moving: Set([layerID].compactMap { $0 })), spacing: false)
        } else { PSSnap.hide(doc) }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard pressed else { return }
        pressed = false
        if !started {
            // a click: Photoshop's Create Rectangle / Ellipse / Polygon / Line dialog
            if let g = ShapeCreateDialog.run(tool, at: start) {
                Self.create(tool, g, doc: doc, session: session, combine: targetCombine)
            }
            return
        }
        finish(doc: doc, session: session)
    }

    private var targetCombine: (UUID, PathOperation)? {
        if case .component(let id, let op) = target { return (id, op) }
        return nil
    }

    /// The live geometry follows the pointer (a real layer in Shape mode, an outline otherwise).
    private func apply(_ g: ShapeDraft, doc: DocumentModel, session: DocumentSession) {
        let o = ShapeOptions.shared
        switch target {
        case .newLayer:
            let s = g.content(o)
            if let id = layerID {
                doc.liveShape(id) { x in
                    let fill = x.fill, stroke = x.stroke
                    x = s; x.fill = fill; x.stroke = stroke
                }
            } else {
                before = doc.document; beforeSelection = doc.selectedLayerIDs
                doc.beginGesture(label: "New Shape Layer")
                layerID = doc.addShapeLayer(s, base: g.baseName, live: true)
            }
        case .component(let id, let op):
            if base == nil {
                guard case .shape(let s)? = doc.document.layer(id)?.content else { return }
                base = s
                before = doc.document; beforeSelection = doc.selectedLayerIDs
                doc.beginGesture(label: op.label)
            }
            guard let b = base else { return }
            let add = g.canvasPath(o)
            doc.liveShape(id) { x in
                x = b
                var p = ShapeGeometry.canvasPath(b)
                for var sub in add.subpaths {
                    sub.operation = p.subpaths.isEmpty ? .combine : op
                    p.subpaths.append(sub)
                }
                ShapeGeometry.setCanvasPath(p, on: &x)
                x.live = nil; x.arrows = nil
            }
        case .path, .pixels:
            doc.shapeState.preview = g.canvasPath(o)
        }
    }

    private func finish(doc: DocumentModel, session: DocumentSession) {
        switch target {
        case .newLayer:
            doc.endGesture(label: "New Shape Layer")
        case .component(_, let op):
            doc.endGesture(label: op.label)
        case .path:
            if let p = doc.shapeState.preview { doc.addShapeToWorkPath(p, label: "\(Self.baseName(tool)) Tool") }
        case .pixels:
            if let p = doc.shapeState.preview { doc.paintShapePixels(p, color: session.foreground, label: "\(Self.baseName(tool)) Tool") }
        }
        doc.shapeState.preview = nil
        reset()
    }

    private func cancel(doc: DocumentModel) {
        if let before {
            doc.live { $0 = before }
            doc.endGesture()
            doc.select(beforeSelection)
        }
        doc.shapeState.preview = nil
        reset()
    }

    private func reset() {
        pressed = false; started = false; layerID = nil; base = nil; before = nil
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard pressed, started else { return false }
        switch event.keyCode {
        case 53: cancel(doc: doc); return true                                 // Esc: no shape
        case 36, 76: pressed = false; finish(doc: doc, session: session); return true   // Return: as it is
        default: return false
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ShapeOverlay(doc: doc, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// The crosshair; with an active shape layer, the combine op a drag would do as a badge
    /// (⇧ adds, or the options bar's operation).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        let o = ShapeOptions.shared
        guard o.mode == .shape, let a = doc.activeShape, a.shape.transform.scaleX != 0 else { return c.standard(session.tool) }
        if c.modifiers.contains(.shift) { return PSCursors.cursor(.crosshair, badge: .plus) }
        if case .op(let x) = o.combine {
            switch x {
            case .combine: return PSCursors.cursor(.crosshair, badge: .plus)
            case .subtract: return PSCursors.cursor(.crosshair, badge: .minus)
            case .intersect, .exclude: return PSCursors.cursor(.crosshair, badge: .cross)
            }
        }
        return c.standard(session.tool)
    }

    // MARK: Geometry

    static func baseName(_ tool: PSTool) -> String {
        switch tool {
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .line: "Line"
        case .triangle: "Triangle"
        case .customShape: "Shape"
        default: "Rectangle"
        }
    }

    /// The shape a drag from `a` to `b` (canvas px) describes.
    static func geometry(_ tool: PSTool, from a: CGPoint, to b: CGPoint, shift: Bool, option: Bool, options o: ShapeOptions) -> ShapeDraft {
        switch tool {
        case .triangle, .customShape:                                       // track 3: Shapes/CustomShapeTool.swift
            return CustomShapeTool.geometry(tool, from: a, to: b, shift: shift, option: option)
        case .polygon:
            // from the centre: the drag sets the radius and turns the first corner towards the pointer
            let r = max(hypot(b.x - a.x, b.y - a.y), 1)
            var angle = atan2(b.y - a.y, b.x - a.x) * 180 / .pi + 90
            if shift { angle = (angle / 15).rounded() * 15 }
            return ShapeDraft(live: .polygon(radius: r, sides: o.sides, starRatio: o.starRatio / 100, cornerRadius: o.polygonCorner),
                              centre: a, rotation: normalise(angle), baseName: "Polygon")
        case .line:
            let end = shift ? PathEditing.constrain45(from: a, to: b) : b
            let len = max(hypot(end.x - a.x, end.y - a.y), 1)
            let angle = atan2(end.y - a.y, end.x - a.x) * 180 / .pi
            return ShapeDraft(live: .line(length: len, weight: max(o.lineWeight, 0.5)),
                              centre: CGPoint(x: (a.x + end.x) / 2, y: (a.y + end.y) / 2), rotation: normalise(angle),
                              baseName: "Line", arrows: o.arrows.any ? o.arrows : nil)
        default:
            var dx = b.x - a.x, dy = b.y - a.y
            if shift {
                let m = max(abs(dx), abs(dy))
                dx = dx < 0 ? -m : m; dy = dy < 0 ? -m : m
            }
            let r: CGRect = option
                ? CGRect(x: a.x - abs(dx), y: a.y - abs(dy), width: 2 * abs(dx), height: 2 * abs(dy))
                : CGRect(x: min(a.x, a.x + dx), y: min(a.y, a.y + dy), width: abs(dx), height: abs(dy))
            let w = max(r.width, 1), h = max(r.height, 1)
            let live: LiveShape = tool == .ellipse ? .ellipse(width: w, height: h)
                : .rectangle(width: w, height: h, radii: Array(repeating: max(o.cornerRadius, 0), count: 4))
            return ShapeDraft(live: live, centre: CGPoint(x: r.midX, y: r.midY), rotation: 0, baseName: baseName(tool))
        }
    }

    static func normalise(_ deg: Double) -> Double {
        var r = deg.truncatingRemainder(dividingBy: 360)
        if r <= -180 { r += 360 }
        if r > 180 { r -= 360 }
        return r
    }

    /// Makes a finished shape at once (the click dialog, the harness): a layer, a component of
    /// the active shape, a Work Path component or pixels, as the options bar's mode says.
    static func create(_ tool: PSTool, _ g: ShapeDraft, doc: DocumentModel, session: DocumentSession,
                       combine: (UUID, PathOperation)? = nil) {
        let o = ShapeOptions.shared
        switch o.mode {
        case .shape:
            if let (id, op) = combine {
                doc.addShapeComponents(id, canvasPath: g.canvasPath(o), op: op, label: op.label)
            } else {
                doc.addShapeLayer(g.content(o), base: g.baseName)
            }
        case .path:
            doc.addShapeToWorkPath(g.canvasPath(o), label: "\(baseName(tool)) Tool")
        case .pixels:
            doc.paintShapePixels(g.canvasPath(o), color: session.foreground, label: "\(baseName(tool)) Tool")
        }
    }
}

/// A shape about to be made: live geometry, where its centre goes and its turn.
struct ShapeDraft {
    var live: LiveShape
    var centre: CGPoint
    var rotation: Double
    var baseName: String
    var arrows: LineArrows?
    /// The Custom Shape tool: the shape and the box it's drawn into (canvas px); `live` is unused then.
    var custom: (shape: CustomShape, box: CGRect)?

    @MainActor func content(_ o: ShapeOptions) -> ShapeContent {
        if let custom { return CustomShapes.content(custom.shape, in: custom.box, fill: o.fill.fill, stroke: o.stroke) }
        return ShapeGeometry.make(live, centre: centre, rotation: rotation, fill: o.fill.fill, stroke: o.stroke, arrows: arrows)
    }

    @MainActor func canvasPath(_ o: ShapeOptions) -> VectorPath { ShapeGeometry.canvasPath(content(o)) }
}

/// The active shape layer's outline (thin, like Photoshop's) and the outline being dragged in
/// Path and Pixels mode.
struct ShapeOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping

    var body: some View {
        let _ = doc.followLive()
        let preview = doc.shapeState.preview
        let active = doc.activeShape.map { ShapeGeometry.canvasPath($0.shape) }
        Canvas { ctx, _ in
            let t = mapping.viewTransform
            for (p, w) in [(active, 1.0), (preview, 1.5)] as [(VectorPath?, CGFloat)] {
                guard let p, !p.isEmpty else { continue }
                let path = Path(p.applying(t).cgPath)
                ctx.stroke(path, with: .color(.black.opacity(0.35)), lineWidth: w + 1)
                ctx.stroke(path, with: .color(PathOverlay.blue), lineWidth: w)
            }
        }
        .allowsHitTesting(false)
    }
}

extension PSHarness {
    /// Shape flags, in the order given:
    ///   --ps-shape rect|ellipse|polygon|line:x,y,w,h   a shape with the tool's options (polygon: centre x,y,
    ///        radius w, angle h; line: from x,y to w,h). Repeatable.
    ///   --ps-shape-fill #hex|none|gradient:#hex,#hex   --ps-shape-stroke #hex,width[,inside|center|outside[,dashed|dotted]]|none
    ///   --ps-shape-mode shape|path|pixels   --ps-shape-combine new|combine|subtract|intersect|exclude
    ///   --ps-shape-radius r   --ps-shape-sides n   --ps-shape-star pct   --ps-shape-weight w   --ps-shape-arrows start|end|both|none
    ///   --ps-shape-tool rectangle|ellipse|polygon|line   (selects the tool)
    ///   --ps-shape-drag x1,y1,x2,y2[:shift|opt]   drives the tool's handler with canvas-px pointer events
    ///   --ps-shape-live k=v   Properties edits on the active shape: w, h, radius, radii (a,b,c,d), sides, star, weight
    ///   --ps-shape-direct x1,y1,x2,y2 / --ps-shape-move x1,y1,x2,y2   Direct / Path Selection drags on the shape's path
    ///   --ps-shape-rasterize   Layer ▸ Rasterize ▸ Shape
    ///   --ps-pen-shape on|off   the Pen in Shape mode   --ps-shape-pen "x,y;x,y;…[;close][;shift]"   Pen clicks in Shape mode
    static func shapes(_ a: [String], session: DocumentSession) async {
        ShapeToolOptionsBar.install()
        guard let doc = session.active else { return }
        let o = ShapeOptions.shared
        if a.contains("--ps-shape-drag") {
            for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        }
        var touched = false
        for (i, arg) in a.enumerated() where i + 1 < a.count {
            let v = a[i + 1]
            switch arg {
            case "--ps-shape-fill":
                o.fill = paint(v); touched = true
            case "--ps-shape-stroke":
                touched = true
                if v == "none" { o.strokePaint = .none; continue }
                let p = v.split(separator: ",").map(String.init)
                o.strokePaint = paint(p[0])
                if p.count > 1, let w = Double(p[1]) { o.strokeWidth = w }
                if p.count > 2, let al = StrokeAlignment(rawValue: p[2]) { o.strokeAlign = al }
                let dash = p.count > 3 ? p[3] : "solid"
                o.strokeDash = dash == "dashed" ? ShapeGeometry.dashed : dash == "dotted" ? ShapeGeometry.dotted : []
                o.strokeCap = dash == "dotted" ? .round : .butt
            case "--ps-shape-mode":
                if let m = ShapeToolMode(rawValue: v) { o.mode = m }
            case "--ps-shape-combine":
                o.combine = PathOperation(rawValue: v).map { .op($0) } ?? .newLayer
            case "--ps-shape-radius": o.cornerRadius = Double(v) ?? 0
            case "--ps-shape-sides": o.sides = Int(v) ?? 5
            case "--ps-shape-star": o.starRatio = Double(v) ?? 100
            case "--ps-shape-weight": o.lineWeight = Double(v) ?? 3
            case "--ps-shape-arrows":
                o.arrows = LineArrows(start: v == "start" || v == "both", end: v == "end" || v == "both")
            case "--ps-shape-tool":
                if let t = PSTool(rawValue: v) { session.tool = t }
            case "--ps-pen-shape":
                o.penShape = v != "off"
            case "--ps-shape":
                let parts = v.split(separator: ":").map(String.init)
                let n = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
                guard n.count == 4 else { continue }
                let tool: PSTool = switch parts[0] { case "ellipse": .ellipse; case "polygon": .polygon; case "line": .line; default: .rectangle }
                let g: ShapeDraft
                switch tool {
                case .polygon:
                    var d = ShapeToolHandler.geometry(.polygon, from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[0] + n[2], y: n[1]),
                                                      shift: false, option: false, options: o)
                    d.rotation = n[3]
                    g = d
                case .line:
                    g = ShapeToolHandler.geometry(.line, from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), shift: false, option: false, options: o)
                default:
                    g = ShapeToolHandler.geometry(tool, from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[0] + n[2], y: n[1] + n[3]),
                                                  shift: false, option: false, options: o)
                }
                var combine: (UUID, PathOperation)?
                if o.mode == .shape, case .op(let op) = o.combine, let s = doc.activeShape { combine = (s.id, op) }
                ShapeToolHandler.create(tool, g, doc: doc, session: session, combine: combine)
                session.tool = tool
            case "--ps-shape-drag":
                let spec = v.split(separator: ":").map(String.init)
                let n = spec[0].split(separator: ",").compactMap { Double($0) }
                guard n.count == 4 else { continue }
                if !session.tool.isShapeTool { session.tool = .rectangle }
                let mods: NSEvent.ModifierFlags = switch spec.count > 1 ? spec[1] : "" { case "shift": .shift; case "opt": .option; default: [] }
                let h = ShapeToolHandler.shared, m = doc.mapping
                func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: m.toView(CGPoint(x: x, y: y)), modifiers: mods) }
                h.down(ev(n[0], n[1]), doc: doc, session: session)
                for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                    h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session)
                }
                h.up(ev(n[2], n[3]), doc: doc, session: session)
            case "--ps-shape-pen":
                // Pen clicks in Shape mode, "x,y;x,y;…[;close]" (⇧ held with a trailing ";shift")
                for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                o.penShape = true
                session.tool = .pen
                var parts = v.split(separator: ";").map(String.init)
                let shift = parts.last == "shift"
                if shift { parts.removeLast() }
                if parts.last == "close", let f = parts.first { parts[parts.count - 1] = f }
                let m = doc.mapping
                for (k, part) in parts.enumerated() {
                    let n = part.split(separator: ",").compactMap { Double($0) }
                    guard n.count == 2 else { continue }
                    let c = CGPoint(x: n[0], y: n[1])
                    let e = CanvasEvent(point: c, viewPoint: m.toView(c), modifiers: shift && k == 0 ? .shift : [])
                    PenToolHandler.shared.down(e, doc: doc, session: session)
                    PenToolHandler.shared.up(e, doc: doc, session: session)
                }
                doc.pathState.drawing = nil
            case "--ps-shape-direct", "--ps-shape-move":
                // Direct Selection / Path Selection drag on the active shape's path, canvas px
                let n = v.split(separator: ",").compactMap { Double($0) }
                guard n.count == 4 else { continue }
                for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                session.tool = arg == "--ps-shape-direct" ? .directSelection : .pathSelection
                let m = doc.mapping, h = PathSelectionToolHandler.shared
                func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: m.toView(CGPoint(x: x, y: y)), modifiers: []) }
                h.down(ev(n[0], n[1]), doc: doc, session: session)
                for t in stride(from: 0.1, through: 1.0, by: 0.1) { h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session) }
                h.up(ev(n[2], n[3]), doc: doc, session: session)
            case "--ps-shape-live":
                liveEdit(v, doc: doc)
            default:
                break
            }
        }
        if touched, let s = doc.activeShape {
            // the options bar's fill/stroke apply to the active shape, as in Photoshop
            doc.updateShape(s.id, label: "Fill/Stroke") { x in x.fill = o.fill.fill; x.stroke = o.stroke }
        }
        if a.contains("--ps-shape-rasterize") { doc.rasterizeShape() }
        if a.contains(where: { $0.hasPrefix("--ps-shape") }) {
            let shapes = doc.document.allLayers.compactMap { l -> String? in
                guard case .shape(let s) = l.content else { return nil }
                let b = ShapeGeometry.canvasPath(s).bounds
                return "\(l.name){live:\(s.live.map(ShapeGeometry.label) ?? "path") bounds:\(Int(b.minX)),\(Int(b.minY)),\(Int(b.width))x\(Int(b.height)) comps:\(s.path.subpaths.count)}"
            }
            print("ps-shapes:", shapes, "work", doc.document.workPath?.subpaths.count ?? 0, "history", doc.historyLabels.suffix(3))
        }
    }

    private static func paint(_ v: String) -> ShapePaint {
        if v == "none" { return .none }
        if v.hasPrefix("gradient:") {
            let cs = v.dropFirst(9).split(separator: ",").compactMap { ShapeHex.rgb(String($0)) }
            var g = GradientFill()
            if cs.count >= 2 { g.stops = [GradientStop(0, cs[0]), GradientStop(1, cs[1])] }
            g.angle = 0
            return .gradient(g)
        }
        return ShapeHex.rgb(v).map { .solid($0) } ?? .none
    }

    private static func liveEdit(_ v: String, doc: DocumentModel) {
        guard let (id, s) = doc.activeShape, let live = s.live else { return }
        let kv = v.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { return }
        let nums = kv[1].split(separator: ",").compactMap { Double($0) }
        guard let x = nums.first else { return }
        var n = live
        switch (kv[0], live) {
        case ("w", .rectangle(_, let h, let r)): n = .rectangle(width: x, height: h, radii: r)
        case ("h", .rectangle(let w, _, let r)): n = .rectangle(width: w, height: x, radii: r)
        case ("radius", .rectangle(let w, let h, _)): n = .rectangle(width: w, height: h, radii: [x, x, x, x])
        case ("radii", .rectangle(let w, let h, _)) where nums.count == 4: n = .rectangle(width: w, height: h, radii: nums)
        case ("w", .ellipse(_, let h)): n = .ellipse(width: x, height: h)
        case ("h", .ellipse(let w, _)): n = .ellipse(width: w, height: x)
        case ("sides", .polygon(let r, _, let st, let c)): n = .polygon(radius: r, sides: Int(x), starRatio: st, cornerRadius: c)
        case ("star", .polygon(let r, let k, _, let c)): n = .polygon(radius: r, sides: k, starRatio: x / 100, cornerRadius: c)
        case ("radius", .polygon(_, let k, let st, let c)): n = .polygon(radius: x, sides: k, starRatio: st, cornerRadius: c)
        case ("corner", .polygon(let r, let k, let st, _)): n = .polygon(radius: r, sides: k, starRatio: st, cornerRadius: x)
        case ("weight", .line(let l, _)): n = .line(length: l, weight: x)
        default: return
        }
        doc.setLiveShape(id, n)
    }
}

extension PSTool {
    var isShapeTool: Bool { [.rectangle, .ellipse, .polygon, .line, .triangle, .customShape].contains(self) }
}
