import AppKit
import PhotonCore
import SwiftUI

// The Perspective Crop tool (C group): click the four corners of something that's really a
// rectangle, or drag a box and pull its corners onto them. Return squares it up into the canvas.

/// The four corners on one document, canvas px.
struct PSPerspectiveCrop {
    /// Top-left, top-right, bottom-right, bottom-left, once there are four.
    var quad: [CGPoint]?
    /// Corners clicked so far, in the order they were clicked.
    var marks: [CGPoint] = []
    /// Where the pointer is while corners are being clicked: the next side follows it.
    var pointer: CGPoint?
    var drag: Drag?
    /// The tool is showing this area (the Hand, Zoom and Rotate View tools keep it on screen).
    var shown = false
    private(set) var steps: [Step] = []

    struct Step { var quad: [CGPoint]?; var marks: [CGPoint] }

    enum Drag {
        /// Pressed with no area yet: a click marks a corner, a drag draws a box.
        case press(from: CGPoint, view: CGPoint)
        case draw(from: CGPoint)
        case corner(Int, quad: [CGPoint])
        /// 0 top, 1 right, 2 bottom, 3 left.
        case side(Int, quad: [CGPoint])
        case move(from: CGPoint, quad: [CGPoint])
        case rotate(from: CGPoint, quad: [CGPoint])
    }

    var isActive: Bool { quad != nil || !marks.isEmpty }
    var canStepBack: Bool { shown && !steps.isEmpty && drag == nil }

    mutating func remember() {
        shown = true
        steps.append(Step(quad: quad, marks: marks))
        if steps.count > 100 { steps.removeFirst() }
    }
    /// Forgets the last step: the drag changed nothing.
    mutating func forgetUnchanged() { if let s = steps.last, s.quad == quad, s.marks == marks { steps.removeLast() } }

    mutating func stepBack() -> Bool {
        guard canStepBack, let s = steps.popLast() else { return false }
        quad = s.quad; marks = s.marks
        return true
    }
}

/// The options bar: what stays set from one crop to the next.
@MainActor @Observable final class PerspectiveCropOptions {
    static let shared = PerspectiveCropOptions()
    private static let key = "ps.perspectiveCrop.options"

    struct Settings: Codable, Equatable {
        var spec = CropSpec(.size)
        var showGrid = true
    }

    var settings: Settings {
        didSet {
            guard settings != oldValue, !DocumentFileState.isHarness, let d = try? JSONEncoder().encode(settings) else { return }
            UserDefaults.standard.set(d, forKey: Self.key)
        }
    }
    /// A crop is being made.
    var working = false

    private init() {
        let d = DocumentFileState.isHarness ? nil : UserDefaults.standard.data(forKey: Self.key)
        settings = d.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        settings.spec.mode = .size
    }
}

extension DocumentModel {
    func cancelPerspectiveCrop() { perspectiveCrop = PSPerspectiveCrop() }

    /// Return, ✓ or a double-click inside. Lands as one History step.
    func commitPerspectiveCrop() {
        let o = PerspectiveCropOptions.shared
        guard let quad = perspectiveCrop.quad, !o.working else { return }
        let c = PerspectiveCrop(quad, spec: o.settings.spec), n = PerspectiveCrop.naturalSize(quad), out = c.output(ppi: document.canvas.ppi)
        guard max(n.width, n.height) <= 30_000, max(out.width, out.height) <= 30_000 else {
            DocumentSession.shared.alert = "That would be \(out.width) × \(out.height) px. The most is 30,000 px a side."
            return
        }
        let before = document, sel = selection, renderer = renderer, ui = ContentAwareUI.shared
        o.working = true
        // most crops are done before there's anything to say
        let note = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { ui.busy = "Cropping…" } }
        Task {
            let r: Result<(PerspectiveCrop.Result, Mask?), Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let r = try c.apply(to: before, renderer: renderer)
                    return (r, try sel.flatMap { try r.selection($0, package: renderer.package) })
                }
            }.value
            note.cancel()
            _ = await note.value
            ui.busy = nil
            o.working = false
            switch r {
            case .failure(let e): DocumentSession.shared.alert = "Couldn't crop: \(e.localizedDescription)"
            case .success(let (x, s)):
                guard document == before else { DocumentSession.shared.alert = "The document changed while it was being cropped, so it was left as it is. Crop it again."; return }
                if transformState.isActive { commitTransform() }
                NudgeBurst.finish(self)
                perspectiveCrop = PSPerspectiveCrop()
                cropState = PSCropState()
                changeCanvas(label: "Perspective Crop", to: x.doc, moved: x.map)
                selection = s
                fitOnScreen()
            }
        }
    }
}

// MARK: - On the canvas

final class PerspectiveCropToolHandler: CanvasToolHandler {
    static let shared = PerspectiveCropToolHandler()
    private var options: PerspectiveCropOptions { .shared }

    /// Another tool: the area waits, out of sight.
    static func toolChanged(to t: PSTool, session: DocumentSession) {
        if t == .perspectiveCrop {
            if let d = session.active, d.perspectiveCrop.isActive { d.perspectiveCrop.shown = true }
        } else if ![.hand, .zoom, .rotateView].contains(t) {
            for d in session.documents where d.perspectiveCrop.shown { d.perspectiveCrop.shown = false; d.perspectiveCrop.pointer = nil }
        }
    }

    private enum Spot: Equatable { case corner(Int), side(Int), inside, outside }

    private func spot(_ p: CGPoint, _ q: [CGPoint], scale: CGFloat) -> Spot {
        let r = 9 / max(scale, 0.0001)
        func near(_ c: CGPoint) -> Bool { hypot(c.x - p.x, c.y - p.y) <= r }
        if let i = q.indices.min(by: { hypot(q[$0].x - p.x, q[$0].y - p.y) < hypot(q[$1].x - p.x, q[$1].y - p.y) }), near(q[i]) { return .corner(i) }
        if let i = (0..<4).first(where: { near(Self.middle(q, $0)) }) { return .side(i) }
        return Quad.contains(q, p) ? .inside : .outside
    }

    /// The middle of side `i`.
    static func middle(_ q: [CGPoint], _ i: Int) -> CGPoint {
        CGPoint(x: (q[i].x + q[(i + 1) % 4].x) / 2, y: (q[i].y + q[(i + 1) % 4].y) / 2)
    }
    private static func centre(_ q: [CGPoint]) -> CGPoint { CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4) }

    // MARK: Drags

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard !options.working else { return }
        guard let q = doc.perspectiveCrop.quad else {
            doc.perspectiveCrop.remember()
            doc.perspectiveCrop.drag = .press(from: PSSnap.point(e.point, doc: doc), view: e.viewPoint)
            return
        }
        let at = spot(e.point, q, scale: doc.viewScale)
        if e.clickCount >= 2, at == .inside { doc.commitPerspectiveCrop(); return }
        doc.perspectiveCrop.remember()
        switch at {
        case .corner(let i): doc.perspectiveCrop.drag = .corner(i, quad: q)
        case .side(let i): doc.perspectiveCrop.drag = .side(i, quad: q)
        case .inside: doc.perspectiveCrop.drag = .move(from: e.point, quad: q)
        case .outside: doc.perspectiveCrop.drag = .rotate(from: e.point, quad: q)
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let drag = doc.perspectiveCrop.drag else { return }
        let shift = e.modifiers.contains(.shift), sp = PSSnap.point(e.point, doc: doc)
        switch drag {
        case .press(let from, let view):
            guard doc.perspectiveCrop.marks.isEmpty else { doc.perspectiveCrop.pointer = sp; return }
            guard hypot(e.viewPoint.x - view.x, e.viewPoint.y - view.y) >= 4 else { return }
            doc.perspectiveCrop.drag = .draw(from: from)
            self.drag(e, doc: doc, session: session)
        case .draw(let from):
            let r = CropBoxGeometry.drawn(from: from, to: sp, aspect: shift ? 1 : nil, fromCenter: e.modifiers.contains(.option)).standardized
            guard r.width >= 1, r.height >= 1 else { return }
            doc.perspectiveCrop.quad = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        case .corner(let i, let q):
            var n = q
            n[i] = sp
            if shift { let d = constrainTo45(CGPoint(x: e.point.x - q[i].x, y: e.point.y - q[i].y)); n[i] = CGPoint(x: q[i].x + d.x, y: q[i].y + d.y) }
            // a corner that would dent or cross the shape stays where it last could be
            if PerspectiveCrop.isUsable(n) { doc.perspectiveCrop.quad = n }
        case .side(let i, let q):
            if let n = PerspectiveCrop.movingSide(i, of: q, through: sp) { doc.perspectiveCrop.quad = n }
        case .move(let from, let q):
            var d = CGPoint(x: e.point.x - from.x, y: e.point.y - from.y)
            if shift { d = constrainTo45(d) }
            doc.perspectiveCrop.quad = q.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }
        case .rotate(let from, let q):
            let c = Self.centre(q)
            var a = atan2(e.point.y - c.y, e.point.x - c.x) - atan2(from.y - c.y, from.x - c.x)
            if shift { a = (a / (.pi / 12)).rounded() * (.pi / 12) }
            let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: a).translatedBy(x: -c.x, y: -c.y)
            doc.perspectiveCrop.quad = q.map { $0.applying(t) }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let was = doc.perspectiveCrop.drag
        doc.perspectiveCrop.drag = nil
        if case .press(let from, _) = was {
            let p = doc.perspectiveCrop.marks.isEmpty ? from : PSSnap.point(e.point, doc: doc)
            // the same place twice isn't a corner
            if let l = doc.perspectiveCrop.marks.last, hypot(l.x - p.x, l.y - p.y) * doc.viewScale < 3 { doc.perspectiveCrop.forgetUnchanged(); return }
            let marks = doc.perspectiveCrop.marks + [p]
            if marks.count < 4 {
                doc.perspectiveCrop.marks = marks
                doc.perspectiveCrop.pointer = p
            } else if let q = PerspectiveCrop.ordered(marks) {
                doc.perspectiveCrop.quad = q
                doc.perspectiveCrop.marks = []
                doc.perspectiveCrop.pointer = nil
            } else {
                NSSound.beep()                                   // that would dent the shape: click it again
            }
        }
        doc.perspectiveCrop.forgetUnchanged()
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard !doc.perspectiveCrop.marks.isEmpty, let e else { return }
        doc.perspectiveCrop.pointer = PSSnap.point(e.point, doc: doc)
    }

    // MARK: Keys

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard !options.working else { return [36, 76, 53].contains(event.keyCode) }
        switch event.keyCode {
        case 36, 76: guard doc.perspectiveCrop.quad != nil else { return false }; doc.commitPerspectiveCrop(); return true
        case 53: guard doc.perspectiveCrop.isActive else { return false }; doc.cancelPerspectiveCrop(); return true
        default: break
        }
        guard let q = doc.perspectiveCrop.quad, let (dx, dy) = arrowDelta(event) else { return false }
        if !event.isARepeat { doc.perspectiveCrop.remember() }
        doc.perspectiveCrop.quad = q.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return true
    }

    // MARK: Drawing

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        let s = doc.perspectiveCrop
        var label: String?
        if let q = s.quad, s.drag != nil {
            let n = PerspectiveCrop.naturalSize(q), o = PerspectiveCrop(q, spec: options.settings.spec).output(ppi: doc.document.canvas.ppi)
            label = "W: \(Int(n.width)) px  H: \(Int(n.height)) px" + (o.width == Int(n.width) && o.height == Int(n.height) ? "" : "  →  \(o.width) × \(o.height) px")
        }
        return AnyView(PerspectiveCropOverlayView(quad: s.quad?.map(mapping.toView), marks: s.marks.map(mapping.toView),
                                                  pointer: s.pointer.map(mapping.toView), grid: options.settings.showGrid, label: label))
    }

    var cursor: NSCursor { PSCursors.cursor(.perspectiveCrop) }

    /// The tool's icon while there's no area; then the white arrowhead on its corners, resize arrows
    /// on its sides, the black arrowhead inside (move) and the curved arrow outside (turn).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        guard let q = doc.perspectiveCrop.quad, let p = c.point, let v = c.viewPoint else { return c.standard(.perspectiveCrop) }
        switch spot(p, q, scale: c.mapping.scale) {
        case .corner: return PSCursors.cursor(.whiteArrow)
        case .side(let i):
            let a = c.mapping.toView(q[i]), b = c.mapping.toView(q[(i + 1) % 4])
            // across the side
            return PSCursors.cursor(.scale(angle: PSCursorLogic.handleAngle(from: .zero, to: CGPoint(x: a.y - b.y, y: b.x - a.x)) % 180))
        case .inside: return PSCursors.cursor(.blackArrow)
        case .outside: return PSCursors.cursor(.rotate(angle: PSCursorLogic.handleAngle(from: c.mapping.toView(Self.centre(q)), to: v)))
        }
    }
}

/// The area on screen, in view points: its outline, a grid in its perspective, and the handles.
struct PerspectiveCropOverlayView: View {
    var quad: [CGPoint]?
    var marks: [CGPoint]
    var pointer: CGPoint?
    var grid: Bool
    var label: String?

    var body: some View {
        Canvas { ctx, size in
            func stroke(_ p: Path, _ w: CGFloat = 1, _ o: Double = 1) {
                ctx.stroke(p, with: .color(.black.opacity(0.5 * o)), lineWidth: w + 1.5)
                ctx.stroke(p, with: .color(.white.opacity(o)), lineWidth: w)
            }
            func handle(_ c: CGPoint) {
                let r = CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)
                ctx.fill(Path(r), with: .color(.white))
                ctx.stroke(Path(r), with: .color(.black.opacity(0.7)), lineWidth: 1)
            }
            guard let q = quad else {
                guard !marks.isEmpty else { return }
                var p = Path()
                p.addLines(marks + (pointer.map { [$0] } ?? []))
                // with three down, the last corner closes the shape
                if marks.count == 3 { p.closeSubpath() }
                stroke(p)
                marks.forEach(handle)
                return
            }
            if grid, let H = Matrix3.rect(CGRect(x: 0, y: 0, width: 1, height: 1), to: q) {
                func side(_ a: Int, _ b: Int) -> CGFloat { hypot(q[a].x - q[b].x, q[a].y - q[b].y) }
                func count(_ l: CGFloat) -> Int { min(24, max(3, Int((l / 45).rounded()))) }
                var lines = Path()
                func line(_ a: CGPoint, _ b: CGPoint) { if let x = H.map(a), let y = H.map(b) { lines.move(to: x); lines.addLine(to: y) } }
                let nx = count(max(side(0, 1), side(3, 2))), ny = count(max(side(0, 3), side(1, 2)))
                for i in 1..<nx { let t = CGFloat(i) / CGFloat(nx); line(CGPoint(x: t, y: 0), CGPoint(x: t, y: 1)) }
                for i in 1..<ny { let t = CGFloat(i) / CGFloat(ny); line(CGPoint(x: 0, y: t), CGPoint(x: 1, y: t)) }
                ctx.stroke(lines, with: .color(.black.opacity(0.3)), lineWidth: 1.75)
                ctx.stroke(lines, with: .color(.white.opacity(0.7)), lineWidth: 0.75)
            }
            var outline = Path()
            outline.addLines(q); outline.closeSubpath()
            stroke(outline)
            q.forEach(handle)
            for i in 0..<4 { handle(PerspectiveCropToolHandler.middle(q, i)) }
            if let label {
                let text = ctx.resolve(Text(label).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white))
                let s = text.measure(in: CGSize(width: 400, height: 30)), top = q.min { $0.y < $1.y } ?? q[0]
                let x = min(max(top.x - s.width / 2 - 6, 4), max(4, size.width - s.width - 16))
                let bg = CGRect(x: x, y: max(4, top.y - s.height - 16), width: s.width + 12, height: s.height + 4)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(.black.opacity(0.8)))
                ctx.draw(text, at: CGPoint(x: bg.midX, y: bg.midY))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Options bar

/// W ⇄ H, Resolution, Front Image, Clear, Show Grid; cancel and commit while there's an area.
struct PerspectiveCropOptionsView: View {
    let doc: DocumentModel
    @Bindable private var o = PerspectiveCropOptions.shared

    var body: some View {
        HStack(spacing: 8) {
            Text("W:").foregroundStyle(.secondary)
            CropField(value: o.settings.spec.width, mode: .size, name: "Width") { o.settings.spec.width = $0 }
            PSBarButton(title: "", symbol: "arrow.left.arrow.right", help: "Swap width and height") { o.settings.spec = o.settings.spec.swapped }
            Text("H:").foregroundStyle(.secondary)
            CropField(value: o.settings.spec.height, mode: .size, name: "Height") { o.settings.spec.height = $0 }
            Text("Resolution:").foregroundStyle(.secondary)
            CropResolutionField(value: o.settings.spec.resolution) { o.settings.spec.resolution = $0 }
            PSBarButton(title: "Front Image", help: "Use this document's width, height and resolution") { frontImage() }
            PSBarButton(title: "Clear", help: "Empty the width, height and resolution: the crop keeps the size it has in the picture", disabled: o.settings.spec.isEmpty) {
                o.settings.spec = CropSpec(.size)
            }
            line
            Toggle("Show Grid", isOn: $o.settings.showGrid).toggleStyle(.checkbox).fixedSize()
            if doc.perspectiveCrop.isActive {
                line
                PSBarButton(title: "", symbol: "nosign", help: "Cancel the crop (Esc)", disabled: o.working) { doc.cancelPerspectiveCrop() }
                PSBarButton(title: "", symbol: "checkmark", help: "Commit the crop (Return)", disabled: o.working || doc.perspectiveCrop.quad == nil) { doc.commitPerspectiveCrop() }
            } else {
                Text("Click the four corners, or drag a box and pull its corners into place.").foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.system(size: 11))
    }

    private var line: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
    private func frontImage() { o.settings.spec = CropPreset.frontImage(doc.document.canvas) }
}
