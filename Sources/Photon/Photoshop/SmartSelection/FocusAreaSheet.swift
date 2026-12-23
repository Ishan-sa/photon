import AppKit
import PhotonCore
import SwiftUI

/// Select ▸ Focus Area…: selects what's sharp. The sliders start on Auto; the Add and Subtract
/// brushes (E swaps them, ⌥ for one stroke) fix the rest on the preview.
struct FocusAreaSheet: View {
    let doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    @State private var model: FocusAreaModel
    @State private var hover: CGPoint?
    @State private var advanced: Bool

    init(doc: DocumentModel, model: FocusAreaModel? = nil, advanced: Bool = false) {
        self.doc = doc
        _model = State(initialValue: model ?? FocusAreaModel(doc: doc))
        _advanced = State(initialValue: advanced)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            tools
            preview
            controls.frame(width: 250)
        }
        .padding(18)
        .background { keys }
        .task { await model.load() }
    }

    // MARK: Tools

    private var tools: some View {
        VStack(spacing: 6) {
            tool("plus.circle", "Focus Area Add Tool (E): paint what should be selected", on: !model.subtract) { model.subtract = false }
            tool("minus.circle", "Focus Area Subtract Tool (E, or hold ⌥)", on: model.subtract) { model.subtract = true }
            Divider().frame(width: 24)
            tool("arrow.uturn.backward", "Take back the last stroke", on: false) { model.undoStroke() }
                .disabled(model.strokes.isEmpty)
        }
        .padding(.top, 2)
    }

    private func tool(_ symbol: String, _ help: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 28, height: 26)
                .background(on ? Color.accentColor.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    /// E, F, [ and ] without a menu item.
    private var keys: some View {
        ZStack {
            Button { model.subtract.toggle() } label: { EmptyView() }.keyboardShortcut("e", modifiers: [])
            Button { model.view = model.view.next } label: { EmptyView() }.keyboardShortcut("f", modifiers: [])
            Button { model.stepBrush(false) } label: { EmptyView() }.keyboardShortcut("[", modifiers: [])
            Button { model.stepBrush(true) } label: { EmptyView() }.keyboardShortcut("]", modifiers: [])
        }
        .buttonStyle(.plain).opacity(0).accessibilityHidden(true)
    }

    // MARK: Preview

    private var preview: some View {
        let c = doc.document.size, k = min(620 / max(c.width, 1), 520 / max(c.height, 1))
        let size = CGSize(width: max(1, c.width * k), height: max(1, c.height * k))
        return ZStack {
            Checkerboard(cell: 6)
            if let img = model.image { Image(decorative: img, scale: 1).resizable().interpolation(.high) }
            if let ants = model.ants, let img = model.image {
                let p = Path(ants).applying(CGAffineTransform(scaleX: size.width / CGFloat(img.width), y: size.height / CGFloat(img.height)))
                p.stroke(.white, lineWidth: 1)
                p.stroke(.black, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if !model.ready { ProgressView().controlSize(.small) }
            if let h = hover {
                let d = max(2, model.brushSize * k)
                Circle().stroke(.black.opacity(0.6), lineWidth: 2).frame(width: d, height: d).position(h).allowsHitTesting(false)
                Circle().stroke(.white, lineWidth: 1).frame(width: d, height: d).position(h).allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay(Rectangle().stroke(Color.white.opacity(0.15), lineWidth: 1))
        .contentShape(Rectangle())
        .onContinuousHover { if case .active(let p) = $0 { hover = p } else { hover = nil } }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                hover = g.location
                model.stroke(to: CGPoint(x: g.location.x / k, y: g.location.y / k), option: NSEvent.modifierFlags.contains(.option))
            }
            .onEnded { _ in model.endStroke() })
        .frame(minWidth: 320, minHeight: 300)
    }

    // MARK: Settings

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Focus Area").font(.headline)
            row("View:") {
                Picker("", selection: $model.view) { ForEach(FocusAreaView.allCases) { Text($0.label).tag($0) } }
                    .labelsHidden().help("Press F for the next view")
            }
            Divider()
            slider("In-Focus Range:", value: model.resolved.range, in: FocusAreaSettings.ranges, digits: 2, auto: $model.settings.autoRange) {
                model.settings.range = $0; model.settings.autoRange = false
            }
            .help("How blurred something may be and still be selected. Higher selects more")
            DisclosureGroup("Advanced", isExpanded: $advanced) {
                slider("Image Noise Level:", value: model.resolved.noise, in: FocusAreaSettings.noises, digits: 3, auto: $model.settings.autoNoise) {
                    model.settings.noise = $0; model.settings.autoNoise = false
                }
                .help("Raise it when grain in the blurred parts gets selected")
                .padding(.top, 6)
            }
            Divider()
            row("Output To:") {
                Picker("", selection: $model.output) { ForEach(RefineOutput.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
            }
            Toggle("Soften Edge", isOn: $model.settings.softenEdge).toggleStyle(.checkbox)
            Spacer(minLength: 8)
            Button("Select and Mask…") {
                finish(.selection) { SelectAndMask.open(doc) }
            }
            .disabled(!model.ready)
            HStack {
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: { model.reset() })
                Button("OK") { finish(model.output) }.keyboardShortcut(.defaultAction).disabled(!model.ready)
            }
        }
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack { Text(title); content() }
    }

    private func slider(_ title: String, value: Double, in range: ClosedRange<Double>, digits: Int, auto: Binding<Bool>, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.\(digits)f", value)).monospacedDigit()
            }
            HStack {
                Slider(value: Binding(get: { value }, set: set), in: range).accessibilityLabel(title)
                // turning Auto off keeps the value it came to
                Toggle("Auto", isOn: Binding(get: { auto.wrappedValue }, set: { on in if on { auto.wrappedValue = true } else { set(value) } })).toggleStyle(.checkbox)
            }
        }
    }

    private func finish(_ output: RefineOutput, then: (() -> Void)? = nil) {
        let model = self.model
        dismiss()
        Task { if await model.commit(to: output) { then?() } }
    }
}
