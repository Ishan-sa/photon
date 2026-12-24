import AppKit
import PhotonCore
import SwiftUI

// The Ruler tool (I group): drag to measure; drag an end or the line to change it; ⌥-drag from an
// end for a protractor. Straighten Layer makes the line level, and Image Rotation ▸ Arbitrary…
// opens with its angle.

final class RulerToolHandler: CanvasToolHandler {
    static let shared = RulerToolHandler()

    enum Part: Equatable { case start, end, arm, line }
    private enum Drag { case draw, end, start, arm, move(from: CGPoint, RulerMeasure) }
    private var drag: Drag?

    /// Whole pixels: a line measures from one pixel's edge to another's.
    private static func snapped(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x.rounded(), y: p.y.rounded()) }

    /// The part of the line under a view point: an end within 8 points, the line within 5.
    @MainActor static func hit(_ v: CGPoint, _ r: RulerMeasure?, _ m: CanvasMapping) -> Part? {
        guard let r else { return nil }
        let s = m.toView(r.start), e = m.toView(r.end), arm = r.arm.map(m.toView)
        func near(_ p: CGPoint) -> Bool { hypot(p.x - v.x, p.y - v.y) <= 8 }
        func along(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
            guard l > 0 else { return false }
            let t = min(1, max(0, ((v.x - a.x) * dx + (v.y - a.y) * dy) / l))
            return hypot(a.x + dx * t - v.x, a.y + dy * t - v.y) <= 5
        }
        if let arm, near(arm) { return .arm }
        if near(e) { return .end }
        if near(s) { return .start }
        return along(s, e) || arm.map({ along(s, $0) }) == true ? .line : nil
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let p = Self.snapped(e.point)
        switch (Self.hit(e.viewPoint, doc.ruler, doc.mapping), doc.ruler) {
        case (let part?, var r?):
            if e.modifiers.contains(.option), part == .start || part == .end, r.arm == nil {
                // a second line from the end that was pressed
                if part == .end { swap(&r.start, &r.end) }
                r.arm = r.start
                doc.ruler = r
                drag = .arm
            } else {
                switch part {
                case .start: drag = .start
                case .end: drag = .end
                case .arm: drag = .arm
                case .line: drag = .move(from: p, r)
                }
            }
        default:
            doc.ruler = RulerMeasure(p, p)
            drag = .draw
        }
        if !WorkspaceController.shared.layout.isShowing(PanelID.info) { WorkspaceController.shared.reveal(PanelID.info) }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let drag, var r = doc.ruler else { return }
        let p = Self.snapped(e.point)
        func held(from o: CGPoint) -> CGPoint { e.modifiers.contains(.shift) ? RulerMeasure.constrained(p, from: o) : p }
        switch drag {
        case .draw, .end: r.end = held(from: r.start)
        case .start: r.start = r.arm == nil ? held(from: r.end) : p
        case .arm: r.arm = held(from: r.start)
        case .move(let from, let was): r = was.moved(by: CGSize(width: p.x - from.x, height: p.y - from.y))
        }
        doc.ruler = r
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        drag = nil
        guard let r = doc.ruler else { return }
        if r.arm == r.start { doc.ruler?.arm = nil }                    // ⌥-click: nothing was drawn
        if r.start == r.end { doc.ruler = nil }                          // a click: no line
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        doc.ruler.map { AnyView(RulerOverlay(ruler: $0, mapping: mapping)) }
    }

    var cursor: NSCursor { PSCursors.cursor(.ruler) }

    /// The ruler; over its line the arrow (drag moves it). ⌥ over an end draws, so it's the ruler
    /// again. Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, let part = Self.hit(v, doc.ruler, c.mapping),
           !(c.modifiers.contains(.option) && (part == .start || part == .end) && doc.ruler?.arm == nil) {
            return PSCursors.cursor(.blackArrow)
        }
        return c.standard(.ruler)
    }
}

extension DocumentModel {
    /// The Ruler's Straighten Layer: the selected layers turn until the line is level, or upright
    /// if that's nearer.
    func straightenLayer() {
        guard let r = ruler else { return }
        if transformState.isActive { commitTransform() }
        NudgeBurst.finish(self)
        var d = document
        guard !DocumentOps.turnLayers(selectedLayerIDs.filter { document.layer($0) != nil }, degrees: r.leveling, renderer: renderer, in: &d).isEmpty else {
            DocumentSession.shared.alert = "The selected layer can't be straightened: it's locked, or has nothing to turn."
            return
        }
        change(label: "Straighten Layer") { $0 = d }
        ruler = nil
    }
}

/// The line as text: the options bar and the Info panel.
@MainActor enum RulerText {
    static func length(_ v: Double, _ doc: DocumentModel, extent: Int, whole: Bool = false) -> String {
        let u = PSPreferences.shared.rulerUnits
        let n = v * u.perPixel(ppi: doc.document.canvas.ppi, extent: Double(extent))
        return whole && u == .pixels ? String(Int(n.rounded())) : String(format: "%.2f", n)
    }
    static func angle(_ r: RulerMeasure) -> String { String(format: "%.1f°", r.angle) }

    static func fields(_ r: RulerMeasure, _ doc: DocumentModel) -> [(String, String)] {
        let c = doc.document.canvas
        var o = [("X", length(r.start.x, doc, extent: c.width, whole: true)), ("Y", length(r.start.y, doc, extent: c.height, whole: true)),
                 ("W", r.size.map { length($0.width, doc, extent: c.width, whole: true) } ?? ""),
                 ("H", r.size.map { length($0.height, doc, extent: c.height, whole: true) } ?? ""),
                 ("A", angle(r)), ("L1", length(r.length, doc, extent: c.width))]
        o.append(("L2", r.armLength.map { length($0, doc, extent: c.width) } ?? ""))
        return o
    }

    static func angleAndLengths(_ r: RulerMeasure, _ doc: DocumentModel) -> String {
        let w = doc.document.canvas.width
        return (["A \(angle(r))", "L \(length(r.length, doc, extent: w))"] + (r.armLength.map { [length($0, doc, extent: w)] } ?? [])).joined(separator: "  ")
    }
}

struct RulerOptionsView: View {
    @Bindable var doc: DocumentModel
    var body: some View {
        let r = doc.ruler
        let empty = ["X", "Y", "W", "H", "A", "L1", "L2"].map { ($0, "") }
        HStack(spacing: 10) {
            ForEach(r.map { RulerText.fields($0, doc) } ?? empty, id: \.0) { k, v in
                HStack(spacing: 4) {
                    Text("\(k):").foregroundStyle(.secondary)
                    Text(v).monospacedDigit().frame(minWidth: k.hasPrefix("L") ? 50 : 38, alignment: .leading)
                }
            }
            Text(PSPreferences.shared.rulerUnits.short).foregroundStyle(.secondary)
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            PSBarButton(title: "Straighten Layer", help: "Turn the selected layer until the line is level, or upright if that's nearer", disabled: r == nil) { doc.straightenLayer() }
            PSBarButton(title: "Clear", help: "Remove the line", disabled: r == nil) { doc.ruler = nil }
        }
        .fixedSize()
    }
}

struct RulerOverlay: View {
    let ruler: RulerMeasure
    let mapping: CanvasMapping
    var body: some View {
        Canvas { ctx, _ in
            let s = mapping.toView(ruler.start), ends = [ruler.end, ruler.arm].compactMap { $0.map(mapping.toView) }
            var p = Path()
            for e in ends { p.move(to: s); p.addLine(to: e) }
            for q in [s] + ends {
                p.move(to: CGPoint(x: q.x - 5, y: q.y)); p.addLine(to: CGPoint(x: q.x + 5, y: q.y))
                p.move(to: CGPoint(x: q.x, y: q.y - 5)); p.addLine(to: CGPoint(x: q.x, y: q.y + 5))
            }
            ctx.stroke(p, with: .color(.black.opacity(0.65)), lineWidth: 3)
            ctx.stroke(p, with: .color(.white), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Image ▸ Image Rotation ▸ Arbitrary…: opens with the turn that levels the Ruler's line.
struct RotateCanvasSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    @State private var angle = 0.0
    @State private var clockwise = true
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rotate Canvas").font(.headline)
            HStack(spacing: 12) {
                Text("Angle:")
                TextField("", value: $angle, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 80).multilineTextAlignment(.trailing)
                Picker("", selection: $clockwise) {
                    Text("°CW").tag(true)
                    Text("°CCW").tag(false)
                }
                .pickerStyle(.radioGroup).labelsHidden().fixedSize()
            }
            Text("The canvas grows to hold the whole picture. The new corners are transparent.").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: load)
                Button("OK") { doc.rotateCanvas(degrees: clockwise ? angle : -angle); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(abs(angle) > 360)
            }
        }
        .padding(20).frame(width: 340)
        .onAppear { if !loaded { load(); loaded = true } }
    }

    private func load() {
        let t = doc.ruler?.leveling ?? 0
        angle = (abs(t) * 100).rounded() / 100
        clockwise = t >= 0
    }
}
