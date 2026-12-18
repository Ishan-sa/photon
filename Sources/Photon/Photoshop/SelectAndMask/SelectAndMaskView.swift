import AppKit
import PhotonCore
import SwiftUI

/// Laid over the Photoshop window while Select and Mask is open: the workspace takes the whole
/// window, as in Photoshop.
struct SelectAndMaskOverlay: View {
    var host = SelectAndMask.shared
    var body: some View {
        if let m = host.model {
            SelectAndMaskWorkspace(model: m)
                .transition(.opacity)
        }
    }
}

struct SelectAndMaskWorkspace: View {
    @Bindable var model: SelectAndMaskModel

    var body: some View {
        VStack(spacing: 0) {
            SMOptionsBar(model: model)
            Rectangle().fill(PSLook.line).frame(height: 1)
            HStack(spacing: 0) {
                SMToolStrip(model: model)
                Rectangle().fill(PSLook.line).frame(width: 1)
                ZStack(alignment: .bottomLeading) {
                    SMCanvas(model: model)
                    Text(model.zoomLabel)
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(PSLook.bar.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                        .allowsHitTesting(false)
                    if let busy = model.busy {
                        SMBusyCard(text: busy, progress: model.progress)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                Rectangle().fill(PSLook.line).frame(width: 1)
                SMProperties(model: model)
                    .frame(width: 300)
            }
        }
        .background(PSLook.deep)
        .contentShape(Rectangle())
    }
}

private struct SMBusyCard: View {
    let text: String
    let progress: Double?
    var body: some View {
        VStack(spacing: 8) {
            Text(text + "…").font(.callout)
            if let p = progress { ProgressView(value: p).frame(width: 220) } else { ProgressView().controlSize(.small) }
        }
        .padding(16)
        .background(PSLook.card, in: RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 12)
        .allowsHitTesting(false)
    }
}

// MARK: - Options bar

private struct SMOptionsBar: View {
    @Bindable var model: SelectAndMaskModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.tool.symbol).frame(width: 22)
            if model.tool.hasBrush || model.tool == .lasso || model.tool == .objectSelection {
                modeButtons
            }
            if model.tool.hasBrush {
                Text("Size").font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $model.brushSize, in: 1...500).frame(width: 120).controlSize(.small)
                Text("\(Int(model.brushSize)) px").font(.system(size: 11).monospacedDigit()).frame(width: 46, alignment: .leading)
            }
            if model.tool == .brush {
                Text("Hardness").font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $model.brushHardness, in: 0...100).frame(width: 90).controlSize(.small)
                Text("\(Int(model.brushHardness))%").font(.system(size: 11).monospacedDigit()).frame(width: 36, alignment: .leading)
            }
            if model.tool == .quickSelection, !model.quickReady { Text("Preparing…").font(.system(size: 11)).foregroundStyle(.secondary) }
            Divider().frame(height: 18)
            PSBarButton(title: "Select Subject", symbol: "person.crop.circle", help: "Selects the most prominent subject", disabled: model.busy != nil) {
                model.selectSubject()
            }
            SubjectProcessingMenu().padding(.leading, -6)
            Spacer()
            if let n = DocumentSession.shared.notice {
                Label(n, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.yellow)
                    .lineLimit(1).truncationMode(.middle).help(n)
            }
            Text(model.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: PSLook.barHeight)
        .background(PSLook.bar)
    }

    private var modeButtons: some View {
        HStack(spacing: 2) {
            modeButton(false, symbol: "plus.circle", help: model.tool == .refineEdge ? "Expand detection area" : "Add to selection")
            modeButton(true, symbol: "minus.circle", help: model.tool == .refineEdge ? "Restore original edge" : "Subtract from selection (⌥)")
        }
    }

    private func modeButton(_ sub: Bool, symbol: String, help: String) -> some View {
        Button { model.subtract = sub } label: {
            Image(systemName: symbol).font(.system(size: 13))
                .frame(width: 24, height: 22)
                .background(model.subtract == sub ? Color(white: 0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Tool strip

private struct SMToolStrip: View {
    @Bindable var model: SelectAndMaskModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(SMTool.allCases) { t in
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14))
                        .frame(width: 30, height: 28)
                        .background(model.tool == t ? Color(white: 0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(t.label) (\(String(t.key).uppercased()))")
            }
            Spacer()
        }
        .padding(.top, 8)
        .frame(width: PSLook.toolBarWidth)
        .background(PSLook.bar)
    }
}

// MARK: - Properties

private struct SMProperties: View {
    @Bindable var model: SelectAndMaskModel
    @State private var open: Set<String> = ["view", "edge", "global", "output"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Properties").font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section("view", "View Mode") { viewMode }
                    section("edge", "Edge Detection") { edgeDetection }
                    section("global", "Global Refinements") { global }
                    section("output", "Output Settings") { output }
                }
                .padding(12)
            }
            Rectangle().fill(PSLook.line).frame(height: 1)
            footer
        }
        .background(PSLook.dock)
        .font(.system(size: 11))
    }

    private func section<C: View>(_ id: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if open.contains(id) { open.remove(id) } else { open.insert(id) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: open.contains(id) ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.contains(id) {
                content().padding(.leading, 14)
            }
            Divider()
        }
    }

    // View Mode

    @ViewBuilder private var viewMode: some View {
        HStack {
            Text("View").foregroundStyle(.secondary)
            Picker("", selection: $model.view) {
                ForEach(SMViewMode.allCases) { v in Text("\(v.label) (\(String(v.key).uppercased()))").tag(v) }
            }
            .labelsHidden()
            .controlSize(.small)
        }
        Toggle("Show Edge (J)", isOn: $model.showEdge).toggleStyle(.checkbox)
        Toggle("Show Original (P)", isOn: $model.showOriginal).toggleStyle(.checkbox)
        if let t = model.view.amountTitle {
            SMSlider(title: t, value: Binding(get: { model.amounts[model.view] ?? model.view.defaultAmount },
                                              set: { model.amounts[model.view] = $0; model.refreshPreview() }),
                     range: 0...100, suffix: "%")
        }
        if model.view == .overlay {
            HStack {
                Text("Color").foregroundStyle(.secondary)
                ColorPicker("", selection: Binding(get: { Color(red: model.overlayColor.r, green: model.overlayColor.g, blue: model.overlayColor.b) },
                                                   set: { c in
                    if let n = NSColor(c).usingColorSpace(.sRGB) { model.overlayColor = RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)) }
                }), supportsOpacity: false)
                .labelsHidden()
                Spacer()
            }
        }
        Text("F cycles views · X shows the original").font(.caption2).foregroundStyle(.tertiary)
    }

    // Edge Detection

    @ViewBuilder private var edgeDetection: some View {
        SMSlider(title: "Radius", value: $model.settings.radius, range: 0...250, suffix: "px")
        Toggle("Smart Radius", isOn: $model.settings.smartRadius).toggleStyle(.checkbox)
    }

    // Global Refinements

    @ViewBuilder private var global: some View {
        SMSlider(title: "Smooth", value: $model.settings.smooth, range: 0...100)
        SMSlider(title: "Feather", value: $model.settings.feather, range: 0...250, step: 0.1, decimals: 1, suffix: "px")
        SMSlider(title: "Contrast", value: $model.settings.contrast, range: 0...100, suffix: "%")
        SMSlider(title: "Shift Edge", value: $model.settings.shiftEdge, range: -100...100, suffix: "%")
        HStack {
            Button("Clear Selection") { model.clearSelection() }
            Button("Invert") { model.invert() }
        }
        .controlSize(.small)
    }

    // Output Settings

    @ViewBuilder private var output: some View {
        Toggle("Decontaminate Colors", isOn: $model.settings.decontaminate).toggleStyle(.checkbox)
        if model.settings.decontaminate {
            SMSlider(title: "Amount", value: $model.settings.decontaminateAmount, range: 0...100, suffix: "%")
        }
        HStack {
            Text("Output To").foregroundStyle(.secondary)
            Picker("", selection: $model.settings.output) {
                ForEach(RefineOutput.allCases, id: \.self) { o in
                    Text(o.label).tag(o)
                        .selectionDisabled((model.settings.decontaminate && !o.allowsDecontaminate) || (o.needsLayer && model.layerID == nil))
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Remember Settings", isOn: $model.rememberSettings).toggleStyle(.checkbox)
            HStack {
                Button { model.resetSettings() } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .help("Reset the Properties")
                Spacer()
                Button("Cancel") { model.cancel() }
                Button("OK") { model.commit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.loaded || model.busy != nil)
            }
            .controlSize(.regular)
        }
        .padding(12)
        .background(PSLook.bar)
    }
}

extension RefineOutput {
    /// Outputs that act on a layer (the mask's, or the active one).
    var needsLayer: Bool { self == .layerMask || self == .newLayerWithMask }
}

/// A Properties slider: title, value field, suffix, then the slider.
private struct SMSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var decimals = 0
    var suffix = ""

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number.precision(.fractionLength(decimals)))
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 48)
                if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary).frame(width: 18, alignment: .leading) }
            }
            Slider(value: Binding(get: { value }, set: { v in
                let s = (v / step).rounded() * step
                if abs(s - value) > 1e-9 { value = s }
            }), in: range)
            .controlSize(.mini)
        }
    }
}

// MARK: - Keys

extension SelectAndMask {
    /// The workspace's keys while it's open (called first by Photoshop mode's key handling):
    /// tools W R B L H Z, views O M V A T K Y, F cycles views, X / P show the original, J shows
    /// the edge, [ ] brush size, ⌘Z / ⇧⌘Z, ⌘+ ⌘− ⌘0, Return = OK, Esc = Cancel, Space = hand.
    /// Everything else is swallowed so the document underneath doesn't change.
    static func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        guard let m = shared.model else { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView {
            // typing in a Properties field; Return / Esc end the edit
            return false
        }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let shift = e.modifierFlags.contains(.shift)
        if e.keyCode == 49 {                                            // space: hold for the hand
            if mods.isEmpty || mods == [.option] { m.spaceHand = down }
            return true
        }
        guard down else { return true }
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if mods == [.command] {
            switch ch {
            case "z": if shift { m.redo() } else { m.undo() }
            case "=", "+": m.zoomStep(1)
            case "-": m.zoomStep(-1)
            case "0": m.fit()
            case "1": m.setZoom(1 / PSView.backing)
            case "q", "w", "h", "`": return false                     // quit, close, hide, window cycling still work
            default: break
            }
            return true
        }
        guard mods.isEmpty || mods == [.option] else { return true }
        switch e.keyCode {
        case 36, 76: m.commit(); return true                           // return / enter
        case 53: m.cancel(); return true                               // esc
        default: break
        }
        switch ch {
        case "f":
            let all = SMViewMode.allCases
            let i = all.firstIndex(of: m.view) ?? 0
            m.view = all[(i + (shift ? all.count - 1 : 1)) % all.count]
        case "x", "p": m.showOriginal.toggle()
        case "j": m.showEdge.toggle()
        case "[": m.brushSize = max(1, (m.brushSize / 1.2).rounded())
        case "]": m.brushSize = min(500, (m.brushSize * 1.2).rounded())
        default:
            if let c = ch.first, ch.count == 1 {
                if let v = SMViewMode.allCases.first(where: { $0.key == c }) { m.view = v; return true }
                if c == "w" {
                    m.tool = m.tool == .quickSelection && shift ? .objectSelection : m.tool == .objectSelection && shift ? .quickSelection
                        : (m.tool == .objectSelection ? .objectSelection : .quickSelection)
                    return true
                }
                if let t = SMTool.allCases.first(where: { $0.key == c }) { m.tool = t }
            }
        }
        return true
    }
}
