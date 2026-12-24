import AppKit
import PhotonCore
import SwiftUI

// Hue/Saturation's eyedroppers in Properties: pressed, a click or drag on the canvas sets the chosen range by the
// colour there (⇧ adds, ⌥ subtracts), whatever the tool. Another press, Esc, another range or layer ends it.

@MainActor @Observable final class HueRangePicker {
    static let shared = HueRangePicker()
    private(set) weak var doc: DocumentModel?
    private(set) var layer: UUID?
    private(set) var range = 0
    private(set) var mode: HueRangePick?

    func toggle(_ m: HueRangePick, range r: Int, layer id: UUID, in d: DocumentModel) {
        if mode == m, layer == id, range == r { stop(); return }
        doc = d; layer = id; range = r; mode = m
        DocCanvasNSView.refreshCursors()
    }
    func stop() {
        guard mode != nil else { return }
        mode = nil; doc = nil; layer = nil
        DocCanvasNSView.refreshCursors()
    }

    /// Whether canvas clicks are the eyedroppers' in a document.
    func isActive(_ d: DocumentModel) -> Bool { mode != nil && doc === d && layer != nil && d.activeLayerID == layer && value(d) != nil }
    fileprivate func value(_ d: DocumentModel) -> HueSaturation? {
        guard let id = layer, case .adjustment(.hueSaturation(let h))? = d.document.layer(id)?.content, !h.colorize else { return nil }
        return h
    }

    func click(_ p: CGPoint, shift: Bool, option: Bool, in d: DocumentModel) {
        guard let id = layer, let m = mode, var h = value(d),
              let c = HueRangeSample.color(at: p, below: id, in: d.document, renderer: d.renderer, size: InfoPointer.shared.sampleSize) else { return }
        guard h.pick(c, range: range, option ? .subtract : shift ? .add : m) else { return }
        d.updateLayer(id, label: "Modify Hue/Saturation Layer") { $0.content = .adjustment(.hueSaturation(h)) }
    }
}

final class HueRangeToolHandler: CanvasToolHandler {
    static let shared = HueRangeToolHandler()
    private var gesture: EditGesture?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        gesture = doc.editGesture("Modify Hue/Saturation Layer")
        gesture?.begin()
        click(e, doc)
    }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { click(e, doc) }
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { gesture?.end(); gesture = nil }
    private func click(_ e: CanvasEvent, _ doc: DocumentModel) {
        HueRangePicker.shared.click(e.point, shift: e.modifiers.contains(.shift), option: e.modifiers.contains(.option), in: doc)
    }
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53 else { return false }
        HueRangePicker.shared.stop()
        return true
    }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        let m = c.modifiers.contains(.option) ? .subtract : c.modifiers.contains(.shift) ? .add : HueRangePicker.shared.mode ?? .pick
        return PSCursors.cursor(c.precise ? PSCursorSpec(.precise) : m == .pick ? PSCursorSpec(.eyedropper) : PSCursorSpec(.eyedropper, badge: m == .add ? .plus : .minus))
    }
}

/// The document and layer an adjustment's settings are for, where canvas clicks can set them.
struct HueEyedropperTarget: Equatable {
    weak var doc: DocumentModel?
    var layer: UUID
    static func == (a: Self, b: Self) -> Bool { a.doc === b.doc && a.layer == b.layer }
}
private struct HueEyedropperKey: EnvironmentKey { static let defaultValue: HueEyedropperTarget? = nil }
extension EnvironmentValues {
    var hueEyedropperTarget: HueEyedropperTarget? {
        get { self[HueEyedropperKey.self] }
        set { self[HueEyedropperKey.self] = newValue }
    }
}

/// The three buttons under the colour bars. Off on Master and with Colorize, as in Photoshop.
struct HueEyedroppers: View {
    /// nil: Master.
    let range: Int?
    @Environment(\.hueEyedropperTarget) private var target
    private var picker: HueRangePicker { .shared }

    var body: some View {
        if let target, let doc = target.doc {
            HStack(spacing: 4) {
                ForEach(HueRangePick.allCases, id: \.self) { m in
                    Button { if let range { picker.toggle(m, range: range, layer: target.layer, in: doc) } } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "eyedropper").frame(width: 24, height: 20)
                            if m != .pick { Image(systemName: m == .add ? "plus" : "minus").font(.system(size: 7, weight: .bold)).offset(x: -1, y: 2) }
                        }
                        .background(picker.mode == m && picker.layer == target.layer ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.label)
                    .help(help(m))
                }
                Spacer()
            }
            .disabled(range == nil)
            .opacity(range == nil ? 0.4 : 1)
            .onChange(of: range) { _, _ in picker.stop() }
            .onDisappear { picker.stop() }
        }
    }

    private func help(_ m: HueRangePick) -> String {
        guard range != nil else { return "Choose a range of colours first" }
        switch m {
        case .pick: return "Click a colour in the picture: the range moves to it (⇧ adds, ⌥ subtracts)"
        case .add: return "Click a colour in the picture: the range grows to take it in"
        case .subtract: return "Click a colour in the picture: the range shrinks to leave it out"
        }
    }
}
