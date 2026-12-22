import AppKit
import PhotonCore
import SwiftUI

// The Crop tool's options bar, in Photoshop's order: preset menu, width ⇄ height, resolution,
// Clear, Straighten, overlay, settings, Delete Cropped Pixels, Fill; reset, cancel and commit
// while there's a crop to finish.

struct CropOptionsView: View {
    let doc: DocumentModel
    @Bindable private var o = CropToolOptions.shared

    private var spec: CropSpec { o.settings.spec }

    var body: some View {
        HStack(spacing: 8) {
            presetMenu
            HStack(spacing: 3) {
                CropField(value: spec.width, mode: spec.mode, name: "Width") { v in set { $0.width = v } }
                PSBarButton(title: "", symbol: "arrow.left.arrow.right", help: "Swap width and height (X)") { doc.swapCrop() }
                CropField(value: spec.height, mode: spec.mode, name: "Height") { v in set { $0.height = v } }
            }
            if spec.mode == .size { CropResolutionField(value: spec.resolution) { v in set { $0.resolution = v } } }
            PSBarButton(title: "Clear", help: "Empty the width, height and resolution: crop any shape", disabled: spec.isEmpty) {
                doc.setCropSpec(CropSpec(spec.mode))
            }
            line
            Toggle(isOn: Binding(get: { doc.cropState.straightening }, set: { doc.cropState.straightening = $0 })) {
                Label("Straighten", systemImage: "level")
            }
            .toggleStyle(.button).buttonStyle(.plain).padding(.horizontal, 6).frame(height: 22)
            .background(doc.cropState.straightening ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .help("Draw a line along something that should be level or upright (or ⌘-drag any time)")
            CropAngleField(doc: doc)
            overlayMenu
            CropSettingsButton(doc: doc)
            line
            Toggle("Delete Cropped Pixels", isOn: $o.settings.deletePixels).toggleStyle(.checkbox).fixedSize()
                .help("Off: what's cropped away stays in the layers, and cropping again brings it back")
            HStack(spacing: 4) {
                Text("Fill:").foregroundStyle(.secondary).fixedSize()
                Picker("", selection: $o.settings.fill) { ForEach(CropFill.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().fixedSize()
                    .help("What goes where the crop reaches past the picture")
            }
            line
            PSBarButton(title: "", symbol: "arrow.counterclockwise", help: "Reset the crop box, the angle and the size", disabled: !doc.isCropping && spec.isEmpty) { doc.resetCrop() }
            if doc.isCropping {
                PSBarButton(title: "", symbol: "nosign", help: "Cancel the crop (Esc)", disabled: o.working) { doc.cancelCrop() }
                PSBarButton(title: "", symbol: "checkmark", help: "Commit the crop (Return)", disabled: o.working) { doc.commitCrop() }
            }
        }
        .font(.system(size: 11))
        .onAppear { o.reloadPresets() }
    }

    private var line: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    private func set(_ change: (inout CropSpec) -> Void) {
        var s = spec
        change(&s)
        doc.setCropSpec(s)
    }

    // MARK: Presets

    private var presetMenu: some View {
        let canvas = doc.document.canvas, now = o.title(canvas: canvas)
        return Menu {
            item("Ratio", now) { doc.setCropSpec(CropSpec(.ratio, width: spec.mode == .ratio ? spec.width : nil, height: spec.mode == .ratio ? spec.height : nil)) }
            item("W x H x Resolution", now) { if spec.mode != .size { doc.setCropSpec(CropSpec(.size)) } }
            Divider()
            item("Original Ratio", now) { doc.setCropSpec(CropPreset.original(canvas), showBox: true) }
            ForEach(CropPreset.ratios) { p in item(p.name, now) { doc.setCropSpec(p.spec, showBox: true) } }
            Divider()
            item("Front Image", now) { doc.setCropSpec(CropPreset.frontImage(canvas), showBox: true) }
            ForEach(CropPreset.sizes) { p in item(p.name, now) { doc.setCropSpec(p.spec, showBox: true) } }
            if !o.saved.isEmpty {
                Divider()
                ForEach(o.saved) { p in item(p.name, now) { doc.setCropSpec(p.spec, showBox: true) } }
            }
            Divider()
            Button("New Crop Preset…") { Self.newPreset(spec) }.disabled(spec.isEmpty)
            Button("Delete Crop Preset…") { Self.deletePreset() }.disabled(o.saved.isEmpty)
        } label: { Text(now).lineLimit(1) }
        .menuStyle(.button).frame(width: 150)
        .help("Crop to a ratio, a size or a preset of yours")
    }

    @ViewBuilder private func item(_ name: String, _ now: String, _ pick: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { name == now }, set: { _ in pick() }))
    }

    static func newPreset(_ spec: CropSpec) {
        PSDialog.present { close in NewCropPresetView(spec: spec, close: close) }
    }

    static func deletePreset() {
        PSDialog.present { close in DeleteCropPresetView(close: close) }
    }

    // MARK: Overlay

    private var overlayMenu: some View {
        Menu {
            Picker("Overlay", selection: $o.settings.overlay) {
                ForEach([CropGuide.thirds, .grid, .diagonal, .triangle, .goldenRatio, .goldenSpiral], id: \.self) { Text($0 == .thirds ? "Rule of Thirds" : $0.label).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Picker("Show", selection: $o.settings.overlayShow) { ForEach(CropOverlayShow.allCases, id: \.self) { Text($0.label).tag($0) } }
                .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Cycle Overlay") { o.cycleOverlay() }
            Button("Cycle Orientation") { o.cycleOrientation() }
                .disabled(o.settings.overlay.orientations < 2)
        } label: { Image(systemName: "grid") }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help("The lines over the crop box (O steps through them, ⇧O turns them)")
    }
}

// MARK: - Fields

/// A width or height: a number, or in W x H x Resolution a number with its unit ("4 in").
private struct CropField: View {
    let value: CropLength?
    let mode: CropSpec.Mode
    let name: String
    let set: (CropLength?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { value.map { mode == .size ? $0.text : $0.numberText } ?? "" }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain).multilineTextAlignment(.center).monospacedDigit().focused($focused)
            .frame(width: mode == .size ? 62 : 44, height: 20)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(focused ? 0.3 : 0.08), lineWidth: 1))
            .onSubmit { submit(); focused = false }
            .onExitCommand { text = shown; focused = false }
            .onChange(of: focused) { _, f in if !f { submit() } }
            .onAppear { text = shown }
            .onChange(of: shown) { _, s in if !focused { text = s } }
            .psArrowSteps(focused: focused) { up, shift in
                let v = CropLength.parse(text, unit: value?.unit ?? .px) ?? value ?? CropLength(1)
                let step = (shift ? 10.0 : 1) * (up ? 1 : -1)
                let n = CropLength(max(v.value + step, v.unit == .px || mode == .ratio ? 1 : 0.1), v.unit)
                text = mode == .size ? n.text : n.numberText
                set(n)
            }
            .help(mode == .size ? "\(name): a number and px, in, cm, mm or pt" : "\(name) of the ratio")
            .accessibilityLabel(name)
    }

    private func submit() {
        guard text != shown else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { set(nil); return }
        guard var v = CropLength.parse(text, unit: value?.unit ?? .px) else { text = shown; return }
        if mode == .ratio { v.unit = .px }
        text = mode == .size ? v.text : v.numberText
        set(v)
    }
}

/// The resolution, in pixels per inch or per centimetre.
private struct CropResolutionField: View {
    let value: Double?
    let set: (Double?) -> Void
    @AppStorage("ps.crop.perCm") private var perCm = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String {
        guard let v = value else { return "" }
        let x = perCm ? v / 2.54 : v
        return abs(x - x.rounded()) < 0.005 ? String(Int(x.rounded())) : String(format: "%.2f", x)
    }

    var body: some View {
        HStack(spacing: 3) {
            TextField("", text: $text)
                .textFieldStyle(.plain).multilineTextAlignment(.center).monospacedDigit().focused($focused)
                .frame(width: 44, height: 20)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(focused ? 0.3 : 0.08), lineWidth: 1))
                .onSubmit { submit(); focused = false }
                .onExitCommand { text = shown; focused = false }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .onAppear { text = shown }
                .onChange(of: shown) { _, s in if !focused { text = s } }
                .help("Resolution: the crop is resampled to it")
                .accessibilityLabel("Resolution")
            Picker("", selection: $perCm) { Text("px/in").tag(false); Text("px/cm").tag(true) }.labelsHidden().fixedSize()
        }
    }

    private func submit() {
        guard text != shown else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { set(nil); return }
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")), v > 0 else { text = shown; return }
        set(min(max(perCm ? v * 2.54 : v, 1), 30_000))
    }
}

/// The box's angle; the picture turns the other way under it.
private struct CropAngleField: View {
    let doc: DocumentModel

    var body: some View {
        PSValueField(title: "Angle", value: Binding(get: { (doc.cropBox.rotation * 10).rounded() / 10 }, set: { doc.setCropAngle($0) }),
                     range: -180...180, unit: "°", help: "Turn the crop: type an angle, or drag outside the box")
    }
}

// MARK: - The gear

private struct CropSettingsButton: View {
    let doc: DocumentModel
    @State private var open = false

    var body: some View {
        PSBarButton(title: "", symbol: "gearshape", help: "Crop options") { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .bottom) { CropSettingsView(doc: doc).padding(14).frame(width: 260) }
    }
}

struct CropSettingsView: View {
    let doc: DocumentModel
    @Bindable private var o = CropToolOptions.shared

    private var color: Binding<Color> {
        Binding(get: { let c = o.settings.shieldColor ?? RGB(0, 0, 0); return Color(.sRGB, red: c.r, green: c.g, blue: c.b) },
                set: { c in
                    guard let n = NSColor(c).usingColorSpace(.sRGB) else { return }
                    o.settings.shieldColor = RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Use Classic Mode", isOn: Binding(get: { o.settings.classic }, set: { doc.setClassicCrop($0) }))
                .help("The box moves and turns over the picture, instead of the picture under the box (P)")
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show Cropped Area", isOn: $o.settings.showCroppedArea).help("H")
                Toggle("Auto Center Preview", isOn: $o.settings.autoCenter)
            }
            .disabled(o.settings.classic).padding(.leading, 16)
            Divider()
            Toggle("Enable Crop Shield", isOn: $o.settings.shield)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Color:")
                    Picker("", selection: Binding(get: { o.settings.shieldColor != nil }, set: { o.settings.shieldColor = $0 ? RGB(0, 0, 0) : nil })) {
                        Text("Match Canvas").tag(false); Text("Custom").tag(true)
                    }
                    .labelsHidden().fixedSize()
                    if o.settings.shieldColor != nil { ColorPicker("", selection: color, supportsOpacity: false).labelsHidden() }
                }
                HStack {
                    Text("Opacity:")
                    Slider(value: $o.settings.shieldOpacity, in: 0...1)
                    Text("\(Int((o.settings.shieldOpacity * 100).rounded()))%").monospacedDigit().frame(width: 36, alignment: .trailing)
                }
                Toggle("Auto Adjust Opacity", isOn: $o.settings.autoAdjustOpacity).help("Lighter while the box is being dragged")
            }
            .disabled(!o.settings.shield).padding(.leading, 16)
        }
        .toggleStyle(.checkbox).font(.system(size: 11))
    }
}

// MARK: - Preset dialogs

struct NewCropPresetView: View {
    let spec: CropSpec
    let close: () -> Void
    @State private var name = ""

    static func suggested(_ s: CropSpec) -> String {
        let w = s.width, h = s.height
        if s.mode == .ratio { return "\(w?.numberText ?? "–") : \(h?.numberText ?? "–")" }
        let size = [w?.text, h?.text].compactMap { $0 }.joined(separator: " x ")
        return [size, s.resolution.map { "\(Int($0.rounded())) ppi" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Crop Preset").font(.headline)
            HStack { Text("Name:"); TextField("", text: $name).frame(width: 240).onSubmit(save) }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("OK", action: save).keyboardShortcut(.defaultAction).disabled(clean.isEmpty)
            }
        }
        .onAppear { name = Self.suggested(spec) }
    }

    private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func save() {
        guard !clean.isEmpty else { return }
        CropToolOptions.shared.save(CropPreset(clean, spec))
        close()
    }
}

struct DeleteCropPresetView: View {
    let close: () -> Void
    private var o = CropToolOptions.shared
    @State private var name = ""

    init(close: @escaping () -> Void) { self.close = close }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete Crop Preset").font(.headline)
            HStack {
                Text("Preset:")
                Picker("", selection: $name) { ForEach(o.saved) { Text($0.name).tag($0.name) } }.labelsHidden().frame(width: 240)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Delete") { o.delete(name); close() }.keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }
        .onAppear { name = o.saved.first?.name ?? "" }
    }
}
