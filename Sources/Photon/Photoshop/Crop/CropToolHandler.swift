import AppKit
import PhotonCore
import SwiftUI

/// The Crop tool on the canvas. Outside the box the pointer is a curved arrow and a drag turns the
/// crop, from the first moment the tool is picked; a first drag inside draws a new box, later ones
/// move the picture under it (the box itself in Classic Mode).
final class PSCropToolHandler: CanvasToolHandler {
    static let shared = PSCropToolHandler()
    private var options: CropToolOptions { .shared }
    /// The view as the drag began: the picture may move under the pointer while it's under way.
    private var start = CanvasMapping()

    /// Tools that only move the view: the crop stays on screen under them.
    private static let viewTools: Set<PSTool> = [.crop, .hand, .zoom, .rotateView]

    static func overlayTool(_ t: PSTool, doc: DocumentModel) -> PSTool {
        if [.hand, .zoom, .rotateView].contains(t), doc.perspectiveCrop.isActive, doc.perspectiveCrop.shown { return .perspectiveCrop }
        return doc.cropState.isActive && viewTools.contains(t) && doc.cropState.shown ? .crop : t
    }

    /// Another tool: the picture goes back to its own place, the box waits for the Crop tool.
    static func toolChanged(to t: PSTool, session: DocumentSession) {
        guard !viewTools.contains(t) else {
            if t == .crop, let d = session.active, d.cropState.isActive, d.cropState.viewOffset == nil { d.holdCropView(d.mapping); d.cropState.shown = true }
            return
        }
        for d in session.documents where d.cropState.viewOffset != nil || d.cropState.straightening || d.cropState.shown {
            d.cropState.viewOffset = nil; d.cropState.straightening = false; d.cropState.line = nil; d.cropState.shown = false
        }
    }

    // MARK: Drags

    private func radius(_ doc: DocumentModel) -> Double { 8 / Double(max(doc.viewScale, 0.0001)) }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard !options.working else { return }
        let box = doc.cropBox
        if e.clickCount >= 2, doc.isCropping, box.contains(e.point) { doc.commitCrop(); return }
        start = doc.mapping
        doc.cropState.remember()
        doc.cropState.shown = true
        if doc.cropState.straightening || e.modifiers.contains(.command) {
            doc.cropState.drag = .straighten(from: e.point)
            doc.cropState.line = (e.point, e.point)
        } else if let h = box.handle(at: e.point, radius: radius(doc)) {
            begin(box, doc)
            doc.cropState.drag = .scale(h, box: box)
        } else if !box.contains(e.point) {
            begin(box, doc)
            if doc.cropState.wanted == nil { doc.cropState.wanted = CGSize(width: box.width, height: box.height) }
            doc.cropState.drag = .rotate(from: e.point, box: box)
        } else if doc.cropState.box != nil {
            begin(box, doc)
            doc.cropState.drag = .move(from: e.point, box: box)
        } else {
            doc.cropState.drag = .draw(from: PSSnap.point(e.point, doc: doc))
        }
    }

    private func begin(_ box: TransformBox, _ doc: DocumentModel) {
        doc.cropState.box = box
        doc.holdCropView(start)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let drag = doc.cropState.drag else { return }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        let under = !options.settings.classic                      // the picture moves, not the box
        let point = under ? start.toCanvas(e.viewPoint) : e.point   // where the pointer was over the picture as the drag began
        let sp = PSSnap.point(point, doc: doc)                     // View ▸ Snap
        let aspect = options.settings.spec.aspect(ppi: doc.document.canvas.ppi)
        switch drag {
        case .draw(let from):
            let rect = CropBoxGeometry.drawn(from: from, to: sp, aspect: aspect ?? (shift ? 1 : nil), fromCenter: option)
            guard rect.width >= 1, rect.height >= 1 else { return }
            doc.cropState.box = TransformBox(rect: rect)
            doc.cropState.wanted = nil
            doc.holdCropView(start)
        case .move(let from, let box):
            var d = CGPoint(x: point.x - from.x, y: point.y - from.y)
            if shift { d = constrainTo45(d) }
            doc.cropState.box = box.moved(by: under ? CGPoint(x: -d.x, y: -d.y) : d)
            doc.cropState.wanted = nil
        case .scale(let h, let box):
            // free unless the options bar has a ratio; ⇧ keeps the box's own
            doc.cropState.box = box.resized(h, to: sp, proportional: shift || aspect != nil, fromCenter: option)
            doc.cropState.wanted = nil
            doc.holdCropView(start)
        case .rotate(let from, let box):
            if under {
                // the picture follows the pointer round, so the crop turns the other way
                let t = box.rotated(from: point, to: from, snap: shift)
                doc.cropState.box = doc.turnedCrop(box, to: t.rotation)
            } else {
                doc.cropState.box = box.rotated(from: from, to: e.point, snap: shift)
            }
        case .straighten(let from):
            var to = point
            if shift { let d = constrainTo45(CGPoint(x: to.x - from.x, y: to.y - from.y)); to = CGPoint(x: from.x + d.x, y: from.y + d.y) }
            doc.cropState.line = (from, to)
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let was = doc.cropState.drag
        doc.cropState.drag = nil
        // a box flipped by dragging past its edge is the same crop, unflipped
        if var b = doc.cropState.box { b.width = abs(b.width); b.height = abs(b.height); doc.cropState.box = b }
        doc.cropState.forgetUnchanged()
        if case .straighten = was {
            if let l = doc.cropState.line, hypot(l.to.x - l.from.x, l.to.y - l.from.y) * start.scale >= 4,
               let a = CropBoxGeometry.straightenAngle(from: l.from, to: l.to) {
                doc.setCropAngle(a)
                doc.cropState.straightening = false
            }
            doc.cropState.line = nil
            return
        }
        doc.centreCropView()
    }

    // MARK: Keys

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard !options.working else { return [36, 76, 53].contains(event.keyCode) }
        switch event.keyCode {
        case 36, 76: guard doc.isCropping else { return false }; doc.commitCrop(); return true
        case 53:
            if doc.cropState.straightening { doc.cropState.straightening = false; return true }
            guard doc.cropState.isActive else { return false }
            doc.cancelCrop()
            return true
        default: break
        }
        // single keys only while there's a box: without one they pick tools as anywhere else
        guard doc.isCropping else { return false }
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            let shift = event.modifierFlags.contains(.shift)
            switch (event.charactersIgnoringModifiers ?? "").lowercased() {
            case "x" where !shift: doc.swapCrop(); return true
            case "o":
                if shift { options.cycleOrientation() } else { options.cycleOverlay() }
                return true
            case "h" where !shift: if !event.isARepeat { options.settings.showCroppedArea.toggle() }; return true
            case "p" where !shift: if !event.isARepeat { doc.setClassicCrop(!options.settings.classic) }; return true
            case "/": if !event.isARepeat { options.settings.shield.toggle() }; return true
            default: break
            }
        }
        guard let (dx, dy) = arrowDelta(event) else { return false }
        let b = doc.cropBox
        if !event.isARepeat { doc.cropState.remember() }
        doc.cropState.box = b.moved(by: CGPoint(x: dx, y: dy))
        doc.cropState.wanted = nil
        return true
    }

    // MARK: Drawing

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        let box = doc.cropBox, s = options.settings, dragging = doc.cropState.drag != nil
        var label: String?
        switch doc.cropState.drag {
        case .rotate: label = String(format: "%.1f°", box.rotation == 0 ? 0 : s.classic ? box.rotation : -box.rotation)
        case .straighten:
            if let l = doc.cropState.line, let a = CropBoxGeometry.straightenAngle(from: l.from, to: l.to) { label = String(format: "%.1f°", a) }
        case .some:
            let o = s.spec.output(boxWidth: abs(box.width), boxHeight: abs(box.height), ppi: doc.document.canvas.ppi)
            let w = Int(abs(box.width).rounded()), h = Int(abs(box.height).rounded())
            label = "W: \(w) px  H: \(h) px" + (o.width == w && o.height == h ? "" : "  →  \(o.width) × \(o.height) px")
        case nil: break
        }
        var turning = false
        if case .rotate = doc.cropState.drag { turning = true }
        return AnyView(CropOverlayView(
            corners: box.corners.map(mapping.toView), handles: TransformBox.Handle.allCases.map { mapping.toView(box.position(of: $0)) },
            aspect: abs(box.width) / max(abs(box.height), 1e-6), settings: s, active: doc.isCropping, dragging: dragging, turning: turning,
            line: doc.cropState.line.map { (mapping.toView($0.from), mapping.toView($0.to)) }, label: label))
    }

    var cursor: NSCursor { PSCursors.cursor(.crop) }

    /// The curved arrow outside the box (rotate), the resize arrow on its handles, inside the black
    /// arrowhead (move), or the crop icon where a first drag draws a box; a crosshair to straighten.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if doc.cropState.straightening || c.modifiers.contains(.command) { return PSCursors.cursor(.crosshair) }
        guard let p = c.point else { return c.standard(.crop) }
        let box = doc.cropBox
        if let h = box.handle(at: p, radius: radius(doc)) {
            return PSCursors.cursor(.scale(angle: handleViewAngle(box.corners, h, c.mapping) % 180))
        }
        if box.contains(p) { return doc.cropState.box == nil ? c.standard(.crop) : PSCursors.cursor(.blackArrow) }
        return PSCursors.cursor(.rotate(angle: PSCursorLogic.handleAngle(from: c.mapping.toView(box.center), to: c.viewPoint ?? .zero)))
    }
}

extension CropToolOptions {
    func cycleOverlay() { settings.overlay = settings.overlay.cycled; settings.overlayOrientation = 0 }
    func cycleOrientation() { settings.overlayOrientation = (settings.overlayOrientation + 1) % settings.overlay.orientations }
}

extension DocumentModel {
    /// Use Classic Mode (P): the view goes to the other way of showing the same box.
    func setClassicCrop(_ on: Bool) {
        CropToolOptions.shared.settings.classic = on
        if on { cropState.viewOffset = nil } else if cropState.box != nil { holdCropView(mapping); centreCropView() }
    }
}

/// The crop on screen, in view points: the shield outside the box, the guides, the handles, the
/// line being drawn to straighten along.
struct CropOverlayView: View {
    var corners: [CGPoint]
    var handles: [CGPoint]
    var aspect: Double
    var settings: CropSettings
    var active: Bool
    var dragging: Bool
    var turning: Bool
    var line: (CGPoint, CGPoint)?
    var label: String?

    private var shield: Color? {
        guard active else { return nil }
        let canvas = PSLook.deep
        if !settings.showCroppedArea { return canvas }
        guard settings.shield else { return nil }
        let o = dragging && settings.autoAdjustOpacity ? settings.shieldOpacity * 0.6 : settings.shieldOpacity
        return (settings.shieldColor.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) } ?? canvas).opacity(o)
    }

    private var showsGuides: Bool {
        guard active else { return false }
        switch settings.overlayShow { case .always: return true; case .auto: return dragging; case .never: return false }
    }

    var body: some View {
        Canvas { ctx, size in
            guard corners.count == 4 else { return }
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: corners[0].x + (corners[1].x - corners[0].x) * p.x + (corners[3].x - corners[0].x) * p.y,
                        y: corners[0].y + (corners[1].y - corners[0].y) * p.x + (corners[3].y - corners[0].y) * p.y)
            }
            var quad = Path()
            quad.addLines(corners); quad.closeSubpath()
            if let shield {
                var out = Path(CGRect(origin: .zero, size: size).insetBy(dx: -4000, dy: -4000))
                out.addPath(quad)
                ctx.fill(out, with: .color(shield), style: FillStyle(eoFill: true))
            }
            var guides = Path()
            if turning {
                // a fine grid to line things up with, whatever the overlay
                let nx = max(2, Int((hypot(corners[1].x - corners[0].x, corners[1].y - corners[0].y) / 40).rounded()))
                let ny = max(2, Int((hypot(corners[3].x - corners[0].x, corners[3].y - corners[0].y) / 40).rounded()))
                for i in 1..<nx { let t = Double(i) / Double(nx); guides.move(to: at(CGPoint(x: t, y: 0))); guides.addLine(to: at(CGPoint(x: t, y: 1))) }
                for i in 1..<ny { let t = Double(i) / Double(ny); guides.move(to: at(CGPoint(x: 0, y: t))); guides.addLine(to: at(CGPoint(x: 1, y: t))) }
            } else if showsGuides {
                for (a, b) in settings.overlay.lines(orientation: settings.overlayOrientation, aspect: aspect) { guides.move(to: at(a)); guides.addLine(to: at(b)) }
                if let s = settings.overlay.spiral(orientation: settings.overlayOrientation) { guides.addLines(s.map(at)) }
            }
            ctx.stroke(guides, with: .color(.black.opacity(0.25)), lineWidth: 1.5)
            ctx.stroke(guides, with: .color(.white.opacity(turning ? 0.4 : 0.6)), lineWidth: 0.75)
            ctx.stroke(quad, with: .color(.black.opacity(0.5)), lineWidth: 2.5)
            ctx.stroke(quad, with: .color(.white), lineWidth: 1)
            // Photoshop's crop marks: heavy corners, a bar on each side
            let ux = unit(corners[0], corners[1]), uy = unit(corners[0], corners[3])
            let w = hypot(corners[1].x - corners[0].x, corners[1].y - corners[0].y), h = hypot(corners[3].x - corners[0].x, corners[3].y - corners[0].y)
            let arm = min(18, w / 4, h / 4)
            var marks = Path()
            for (i, c) in corners.enumerated() {
                let sx: CGFloat = i == 0 || i == 3 ? 1 : -1, sy: CGFloat = i < 2 ? 1 : -1
                marks.move(to: CGPoint(x: c.x + ux.x * sx * arm, y: c.y + ux.y * sx * arm))
                marks.addLine(to: c)
                marks.addLine(to: CGPoint(x: c.x + uy.x * sy * arm, y: c.y + uy.y * sy * arm))
            }
            for (a, b, u) in [(0, 1, ux), (3, 2, ux), (0, 3, uy), (1, 2, uy)] {
                let m = CGPoint(x: (corners[a].x + corners[b].x) / 2, y: (corners[a].y + corners[b].y) / 2)
                marks.move(to: CGPoint(x: m.x - u.x * arm * 0.7, y: m.y - u.y * arm * 0.7))
                marks.addLine(to: CGPoint(x: m.x + u.x * arm * 0.7, y: m.y + u.y * arm * 0.7))
            }
            ctx.stroke(marks, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 5, lineCap: .square, lineJoin: .miter))
            ctx.stroke(marks, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .square, lineJoin: .miter))
            if let (a, b) = line {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                ctx.stroke(p, with: .color(.black.opacity(0.6)), lineWidth: 3)
                ctx.stroke(p, with: .color(.white), lineWidth: 1.25)
                for q in [a, b] { ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(.white)) }
            }
            if let label {
                let text = ctx.resolve(Text(label).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white))
                let s = text.measure(in: CGSize(width: 400, height: 30))
                let top = line.map { CGPoint(x: ($0.0.x + $0.1.x) / 2, y: min($0.0.y, $0.1.y)) } ?? corners.min { $0.y < $1.y } ?? corners[0]
                let x = min(max(top.x - s.width / 2 - 6, 4), max(4, size.width - s.width - 16))
                let bg = CGRect(x: x, y: max(4, top.y - s.height - 16), width: s.width + 12, height: s.height + 4)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(.black.opacity(0.8)))
                ctx.draw(text, at: CGPoint(x: bg.midX, y: bg.midY))
            }
        }
        .allowsHitTesting(false)
    }

    private func unit(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let d = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
        return CGPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d)
    }
}
