import AppKit
import PhotonCore
import SwiftUI

// Owner: selections agent. The selection tools' options bar, and the Edit ▸ Fill / Stroke and
// Select ▸ Save / Load Selection sheets.

// MARK: - Options bar

@MainActor enum SelectionOptionsBar {
    /// Registers the Marquee and Lasso options with the options bar (once).
    static let registerOnce: Void = {
        for t in [PSTool.rectMarquee, .ellipseMarquee, .lasso, .polygonLasso] {
            PSOptionsBar.register(t) { session, _ in AnyView(SelectionOptionsView(tool: session.tool)) }
        }
    }()
}

struct SelectionOptionsView: View {
    let tool: PSTool
    @Bindable private var ui = SelectionUI.shared

    var body: some View {
        HStack(spacing: 10) {
            SelectionModeButtons(mode: $ui.options.mode)
            divider
            PSValueField(title: "Feather", value: $ui.options.feather, range: 0...250, unit: "px",
                         help: "Softens the edge of new selections")
            if tool == .rectMarquee || tool == .ellipseMarquee {
                divider
                Text("Style:").foregroundStyle(.secondary)
                Picker("", selection: $ui.options.style) {
                    ForEach(MarqueeStyle.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                if ui.options.style != .normal {
                    let ratio = ui.options.style == .fixedRatio
                    number("W:", ratio ? $ui.options.ratioW : $ui.options.fixedW, unit: ratio ? "" : "px")
                    Button { swapWH() } label: { Image(systemName: "arrow.left.arrow.right") }
                        .buttonStyle(.plain).help("Swap width and height")
                    number("H:", ratio ? $ui.options.ratioH : $ui.options.fixedH, unit: ratio ? "" : "px")
                }
            }
            hint(tool == .polygonLasso ? "Click points; double-click or click the start to close. Delete removes a point."
                 : tool == .lasso ? "⌥ while drawing for straight segments"
                 : "⇧ adds, ⌥ subtracts, ⇧⌥ intersects. Drag inside the selection to move it.")
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
    private func hint(_ s: String) -> some View { Text(s).foregroundStyle(.secondary).lineLimit(1) }

    private func number(_ title: String, _ v: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            TextField("", value: v, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 52)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }

    private func swapWH() {
        var o = ui.options
        if o.style == .fixedRatio { swap(&o.ratioW, &o.ratioH) } else { swap(&o.fixedW, &o.fixedH) }
        ui.options = o
    }
}

/// New / Add / Subtract / Intersect, as Photoshop's four little squares.
struct SelectionModeButtons: View {
    @Binding var mode: SelectionOp

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SelectionOp.allCases, id: \.self) { op in
                Button { mode = op } label: {
                    Image(systemName: Self.symbol(op)).font(.system(size: 12))
                        .frame(width: 24, height: 20)
                        .background(mode == op ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help(Self.help(op))
            }
        }
    }

    static func symbol(_ op: SelectionOp) -> String {
        switch op {
        case .replace: "rectangle"
        case .add: "plus.rectangle.on.rectangle"
        case .subtract: "minus.rectangle"
        case .intersect: "rectangle.on.rectangle"
        }
    }

    static func help(_ op: SelectionOp) -> String {
        switch op {
        case .replace: "New selection"
        case .add: "Add to selection (⇧)"
        case .subtract: "Subtract from selection (⌥)"
        case .intersect: "Intersect with selection (⇧⌥)"
        }
    }
}

// MARK: - Sheets

/// Presents the selection sheets for the document on screen.
struct SelectionSheetHost: View {
    let doc: DocumentModel
    @Bindable private var ui = SelectionUI.shared

    var body: some View {
        Color.clear
            .sheet(item: $ui.sheet) { s in
                switch s {
                case .fill: FillSheet(doc: doc)
                case .clearBackground: FillSheet(doc: doc, opening: .contentAware)
                case .stroke: StrokeSheet(doc: doc)
                case .save: SaveSelectionSheet(doc: doc)
                case .load: LoadSelectionSheet(doc: doc)
                }
            }
    }
}

fileprivate extension RGB {
    init(picked c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
    }
    var pickerColor: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

/// Cancel (⌥: Reset, which puts the sheet's values back as it opened) and OK.
private struct SheetButtons: View {
    /// OK can be clicked. Cancel always can.
    var enabled = true
    let reset: () -> Void
    let ok: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack {
            Spacer()
            PSCancelButton(cancel: { dismiss() }, reset: reset)
            Button("OK") { ok(); dismiss() }.keyboardShortcut(.defaultAction).disabled(!enabled)
        }
    }
}

/// Edit ▸ Fill (⇧F5).
struct FillSheet: View {
    let doc: DocumentModel
    enum Contents: String, CaseIterable, Identifiable {
        case foreground = "Foreground Color", background = "Background Color", color = "Color…"
        case history = "History"
        case black = "Black", gray = "50% Gray", white = "White"
        case pattern = "Pattern"                                   // patterns agent
        case contentAware = "Content-Aware"                        // content-aware agent
        var id: String { rawValue }
    }
    /// What Contents opens on, and goes back to with Reset.
    let opening: Contents
    @State private var contents: Contents
    @State private var color: Color = .black
    @State private var opacity: Double = 100
    @State private var preserve = false
    @State private var mode: BrushMode = .normal
    @State private var openingColor: Color = .black

    init(doc: DocumentModel, opening: Contents = .foreground) {
        self.doc = doc
        self.opening = opening
        _contents = State(initialValue: opening)
    }

    /// Preserve Transparency: available on pixel layers; forced on when the layer's transparent
    /// pixels are locked (as Photoshop greys it, checked).
    private var layerLocked: Bool { !doc.targetsAlpha && doc.activeLayer?.locks.transparency == true }
    private var canPreserve: Bool {
        guard !doc.targetsAlpha, let l = doc.activeLayer, case .paint = l.content, !doc.targetsMask || l.mask == nil else { return false }
        return contents != .contentAware
    }

    var body: some View {
        let s = DocumentSession.shared
        VStack(alignment: .leading, spacing: 14) {
            Text("Fill").font(.headline)
            Picker("Contents:", selection: $contents) { ForEach(Contents.allCases) { Text($0.rawValue).tag($0) } }
                .fixedSize()
            if contents == .color { ColorPicker("Color:", selection: $color, supportsOpacity: false) }
            if contents == .pattern { FillPatternRow() }
            if contents == .history {
                Text("From “\(HistoryBrushToolHandler.sourceLabel(doc))”, the source set in the History panel.").font(.caption).foregroundStyle(.secondary)
            }
            FillBlendingRows(mode: $mode, opacity: $opacity, transparency: doc.fillsTransparency && contents != .contentAware)
            Toggle("Preserve Transparency", isOn: Binding(get: { (preserve || layerLocked) && canPreserve }, set: { preserve = $0 }))
                .toggleStyle(.checkbox)
                .disabled(!canPreserve || layerLocked)
                .help(layerLocked ? "The layer's transparent pixels are locked" : "Fill only where the layer already has pixels, keeping its transparency")
            Text(doc.selection != nil ? "Fills the selection." : "Fills the whole \(doc.targetsAlpha ? "channel" : doc.activeLayer.map(doc.paintsMask) == true ? "layer mask" : "layer") (nothing is selected).")
                .font(.caption).foregroundStyle(.secondary)
            SheetButtons(reset: {
                contents = opening; color = openingColor; opacity = 100; preserve = false; mode = .normal
            }) {
                let keep = preserve && canPreserve                 // the layer's own lock applies anyway
                let how = (doc.fillsTransparency && contents != .contentAware) || mode.worksWithLockedTransparency ? mode.fill : .normal
                if contents == .pattern {
                    doc.fillSelection(pattern: PatternUI.shared.fillPattern, opacity: opacity / 100, preserveTransparency: keep, how: how); return
                }
                if contents == .history { doc.fillFromHistory(opacity: opacity / 100, preserveTransparency: keep, how: how); return }
                if contents == .contentAware { 
                    if doc.greyTargets.isEmpty, doc.partialColors == nil, doc.channelsBlock("Content-Aware Fill") { return }
                    ContentAwareFillWorkspace.quickFill(doc, mode: how.blend, opacity: opacity / 100); return      // a new layer, masked by the selection
                }
                let c: RGB = switch contents {
                case .foreground: s.foreground
                case .background: s.background
                case .color: RGB(picked: color)
                case .black: RGB(0, 0, 0)
                case .gray: RGB(0.5, 0.5, 0.5)
                case .white, .pattern, .contentAware, .history: RGB(1, 1, 1)
                }
                doc.fillSelection(c, opacity: opacity / 100, preserveTransparency: keep, how: how)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { color = s.foreground.pickerColor; openingColor = color }
    }
}

/// Fill and Stroke's Blending: Mode and Opacity. `transparency`: Behind and Clear can be chosen.
private struct FillBlendingRows: View {
    @Binding var mode: BrushMode
    @Binding var opacity: Double
    let transparency: Bool
    var body: some View {
        Picker("Mode:", selection: $mode) { BrushModeItems(transparencyLocked: !transparency) }.fixedSize()
        HStack {
            Text("Opacity:")
            Slider(value: $opacity, in: 1...100).frame(width: 160)
            Text("\(Int(opacity))%").monospacedDigit().frame(width: 40, alignment: .trailing)
        }
    }
}

/// Edit ▸ Stroke.
struct StrokeSheet: View {
    let doc: DocumentModel
    @State private var width: Double = 3
    @State private var color: Color = .black
    @State private var location: StrokeAlignment = .center
    @State private var opacity: Double = 100
    @State private var mode: BrushMode = .normal
    @State private var preserve = false
    @State private var openingColor: Color = .black
    private var locked: Bool { !doc.targetsAlpha && doc.activeLayer?.locks.transparency == true }
    private var canPreserve: Bool {
        guard !doc.targetsAlpha, let l = doc.activeLayer, case .paint = l.content else { return false }
        return !doc.paintsMask(l)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Stroke").font(.headline)
            HStack {
                Text("Width:")
                TextField("", value: $width, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                Text("px")
                Spacer()
                ColorPicker("Color:", selection: $color, supportsOpacity: false)
            }
            Picker("Location:", selection: $location) {
                Text("Inside").tag(StrokeAlignment.inside)
                Text("Center").tag(StrokeAlignment.center)
                Text("Outside").tag(StrokeAlignment.outside)
            }
            .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            FillBlendingRows(mode: $mode, opacity: $opacity, transparency: doc.fillsTransparency)
            Toggle("Preserve Transparency", isOn: Binding(get: { (preserve || locked) && canPreserve }, set: { preserve = $0 }))
                .toggleStyle(.checkbox)
                .disabled(!canPreserve || locked)
                .help(locked ? "The layer's transparent pixels are locked" : "Stroke only where the layer already has pixels, keeping its transparency")
            Text(doc.targetsAlpha ? "Strokes onto the selected channel." : doc.activeLayer.map(doc.paintsMask) == true ? "Strokes onto the layer mask." : "Strokes onto the active pixel layer, or a new one.").font(.caption).foregroundStyle(.secondary)
            SheetButtons(enabled: doc.selection != nil, reset: {
                width = 3; color = openingColor; location = .center; opacity = 100; mode = .normal; preserve = false
            }) {
                doc.strokeSelection(width: max(1, width), color: RGB(picked: color), alignment: location, opacity: opacity / 100,
                                    preserveTransparency: preserve && canPreserve, how: doc.fillsTransparency || mode.worksWithLockedTransparency ? mode.fill : .normal)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { color = DocumentSession.shared.foreground.pickerColor; openingColor = color }
    }
}

/// Select ▸ Save Selection…
struct SaveSelectionSheet: View {
    let doc: DocumentModel
    @State private var name = ""
    @State private var opening = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Selection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 280)
            SheetButtons(reset: { name = opening }) { doc.saveSelection(name: name) }
        }
        .padding(20)
        .onAppear { name = Calculations.channelName(in: doc.document); opening = name }
    }
}

/// Select ▸ Load Selection…
struct LoadSelectionSheet: View {
    let doc: DocumentModel
    @State private var chosen: UUID?
    @State private var op: SelectionOp = .replace
    @State private var invert = false
    @State private var openingChannel: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Load Selection").font(.headline)
            Picker("Channel:", selection: $chosen) {
                ForEach(doc.document.savedSelections) { Text($0.name).tag(Optional($0.id)) }
            }
            .frame(width: 300)
            Toggle("Invert", isOn: $invert)
            Picker("Operation:", selection: $op) {
                Text("New Selection").tag(SelectionOp.replace)
                Text("Add to Selection").tag(SelectionOp.add)
                Text("Subtract from Selection").tag(SelectionOp.subtract)
                Text("Intersect with Selection").tag(SelectionOp.intersect)
            }
            .pickerStyle(.radioGroup)
            .disabled(doc.selection == nil)
            SheetButtons(enabled: chosen != nil, reset: { chosen = openingChannel; op = .replace; invert = false }) {
                guard let id = chosen, let s = doc.document.savedSelections.first(where: { $0.id == id }) else { return }
                doc.setSelection(invert ? DocumentSelection.inverse(s.mask) : s.mask, op: doc.selection == nil ? .replace : op, label: "Load Selection")
            }
        }
        .padding(20)
        .onAppear { chosen = doc.document.savedSelections.last?.id; openingChannel = chosen }
    }
}
