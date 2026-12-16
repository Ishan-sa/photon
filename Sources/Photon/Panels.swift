import PhotonCore
import SwiftUI

/// Right-hand editing panel: histogram, Presets, Basic, HSL / Color, Detail, Lens Corrections,
/// Transform, Effects, Crop (Lightroom's order).
struct EditPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let item = model.current {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.master.lastPathComponent + (item.copyLabel.map { "  ·  " + $0 } ?? ""))
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                            if let s = model.source {
                                Text("\(Int(model.edit.workingSize(s.size).width)) × \(Int(model.edit.workingSize(s.size).height))\(item.isRAW ? "  ·  RAW" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Reset All") { model.resetAll() }.controlSize(.small).disabled(model.edit.isDefault)
                    }
                    HistogramPanel(model: model)
                    LayersPanel(model: model)
                    if let layer = model.selectedLayer {
                        LayerProperties(model: model, layer: layer)
                    } else {
                        PresetsSection(model: model)
                        BasicSection(model: model)
                        ToneCurveSection(model: model)
                        HSLSection(model: model)
                        PointColorSection(model: model)
                        ColorGradingSection(model: model)
                        DetailSection(model: model)
                        LensSection(model: model)
                        TransformSection(model: model)
                        EffectsSection(model: model)
                        CalibrationSection(model: model)
                        CropSection(model: model)
                        SnapshotsSection(model: model)
                        HistorySection(model: model)
                    }
                } else {
                    Text("No photo selected").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(14)
        }
        .frame(width: 320)
        .background(Color(white: 0.15))
        .disabled(model.source == nil)
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    var reset: (() -> Void)?
    @ViewBuilder var content: Content
    /// Click the title to fold a section away; remembered between launches.
    @AppStorage private var collapsed: Bool

    init(title: String, reset: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.reset = reset
        self.content = content()
        _collapsed = AppStorage(wrappedValue: false, "panel.collapsed.\(title)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { collapsed.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                        Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8)
                    }
                    .foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if let reset, !collapsed { Button("Reset", action: reset).buttonStyle(.link).font(.caption) }
            }
            if !collapsed { content }
        }
        .padding(12)
        .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SliderRow: View {
    @Bindable var model: LibraryModel
    let title: String
    let key: WritableKeyPath<EditSettings, Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    var decimals = 0
    var defaultValue: Double = 0
    /// A colour chip before the name (HSL bands).
    var dot: Color?

    private var value: Double { model.edit[keyPath: key] }

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 9, height: 9) }
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { model.change { $0[keyPath: key] = defaultValue } }
                    .help("Double-click to reset")
                Spacer()
                TextField("", value: Binding(get: { value + 0 }, set: { v in
                    model.change { $0[keyPath: key] = min(max(v, range.lowerBound), range.upperBound) }
                }), format: .number.precision(.fractionLength(decimals)))
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.plain)
                .font(.callout.monospacedDigit())
                .frame(width: 52)
                .foregroundStyle(value == defaultValue ? .secondary : .primary)
            }
            Slider(value: Binding(get: { value }, set: { v in
                var e = model.edit
                e[keyPath: key] = (v / step).rounded() * step
                model.edit = e
            }), in: range) { editing in editing ? model.beginChange() : model.endChange() }
            .controlSize(.small)
        }
    }
}

struct BasicSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Basic", reset: { model.change { $0.light = LightParams() } }) {
            ProfileControls(model: model)
            Divider()
            WhiteBalanceControls(model: model)
            Divider()
            HStack {
                Text("Tone").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Auto") { model.autoTone() }.controlSize(.small).help("Set the tone sliders for this photo")
            }
            SliderRow(model: model, title: "Exposure", key: \.light.exposure, range: -5...5, step: 0.05, decimals: 2)
            SliderRow(model: model, title: "Contrast", key: \.light.contrast, range: -100...100)
            SliderRow(model: model, title: "Highlights", key: \.light.highlights, range: -100...100)
            SliderRow(model: model, title: "Shadows", key: \.light.shadows, range: -100...100)
            SliderRow(model: model, title: "Whites", key: \.light.whites, range: -100...100)
            SliderRow(model: model, title: "Blacks", key: \.light.blacks, range: -100...100)
            Divider()
            SliderRow(model: model, title: "Texture", key: \.light.texture, range: -100...100)
            SliderRow(model: model, title: "Clarity", key: \.light.clarity, range: -100...100)
            SliderRow(model: model, title: "Dehaze", key: \.light.dehaze, range: -100...100)
            Divider()
            Group {
                SliderRow(model: model, title: "Vibrance", key: \.light.vibrance, range: -100...100)
                SliderRow(model: model, title: "Saturation", key: \.light.saturation, range: -100...100)
            }
            .disabled(model.edit.light.isMonochrome)          // no colour to change in Black & White
        }
    }
}

struct TransformSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Transform", reset: { model.change { $0.transform = TransformParams(); $0.guides = [] } }) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { model.mode == .guides }, set: { model.mode = $0 ? .guides : .normal })) {
                    Label("Draw Guides", systemImage: "line.diagonal")
                }
                .toggleStyle(.button).controlSize(.small)
                Button("Straighten") { model.straighten() }
                    .controlSize(.small)
                    .disabled(model.edit.guides.isEmpty)
                Button { model.rotate(clockwise: false) } label: { Image(systemName: "rotate.left") }
                    .controlSize(.small).help("Rotate left 90°  (⌘[)")
                Button { model.rotate(clockwise: true) } label: { Image(systemName: "rotate.right") }
                    .controlSize(.small).help("Rotate right 90°  (⌘])")
                Spacer()
                Button {
                    model.change { $0.guides = [] }
                    model.selectedGuide = nil
                } label: { Image(systemName: "trash") }
                .controlSize(.small).disabled(model.edit.guides.isEmpty).help("Remove all guides")
            }
            if model.mode == .guides {
                Text("Drag along edges that should be straight (2 verticals fixes leaning walls). Click a guide and press ⌫ to remove it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SliderRow(model: model, title: "Vertical", key: \.transform.vertical, range: -100...100, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Horizontal", key: \.transform.horizontal, range: -100...100, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Rotate", key: \.transform.rotate, range: -10...10, step: 0.01, decimals: 2)
            SliderRow(model: model, title: "Aspect", key: \.transform.aspect, range: -50...50)
            SliderRow(model: model, title: "Scale", key: \.transform.scale, range: 50...150, defaultValue: 100)
            SliderRow(model: model, title: "Offset X", key: \.transform.offsetX, range: -30...30, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Offset Y", key: \.transform.offsetY, range: -30...30, step: 0.1, decimals: 1)
            Toggle("Constrain crop", isOn: Binding(get: { model.edit.transform.constrainCrop },
                                                   set: { v in model.change { $0.transform.constrainCrop = v } }))
                .controlSize(.small)
            HStack {
                Toggle("Grid", isOn: $model.showGrid).controlSize(.small)
                Spacer()
                Stepper("\(model.gridLines) lines", value: $model.gridLines, in: 4...30, step: 2)
                    .controlSize(.small).font(.caption).disabled(!model.showGrid)
            }
        }
    }
}

struct CropSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Crop", reset: { model.change { $0.crop = CropRect() } }) {
            HStack {
                Toggle(isOn: Binding(get: { model.mode == .crop }, set: { model.mode = $0 ? .crop : .normal })) {
                    Label(model.mode == .crop ? "Done" : "Crop", systemImage: "crop")
                }
                .toggleStyle(.button).controlSize(.small)
                Spacer()
                Picker("", selection: Binding(get: { model.edit.crop.ratio }, set: { r in
                    guard let s = model.source, s.url == model.current?.master else { return }
                    model.change { $0.crop = CropGeometry.applyRatio($0.crop, ratio: r, imageSize: $0.workingSize(s.size)) }
                })) {
                    ForEach(CropRatio.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 110).controlSize(.small)
            }
            if model.mode == .crop {
                Text("Drag the corners or the box. Press Return when done.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension ColorBand {
    var swatch: Color {
        switch self {
        case .red: Color(red: 0.93, green: 0.22, blue: 0.2)
        case .orange: Color(red: 0.97, green: 0.55, blue: 0.15)
        case .yellow: Color(red: 0.96, green: 0.84, blue: 0.2)
        case .green: Color(red: 0.3, green: 0.75, blue: 0.3)
        case .aqua: Color(red: 0.2, green: 0.8, blue: 0.82)
        case .blue: Color(red: 0.22, green: 0.42, blue: 0.95)
        case .purple: Color(red: 0.58, green: 0.32, blue: 0.9)
        case .magenta: Color(red: 0.88, green: 0.28, blue: 0.75)
        }
    }
}

/// Lightroom's HSL / Color mixer: eight colour bands, shown one property at a time.
struct HSLSection: View {
    @Bindable var model: LibraryModel
    @AppStorage("panel.hsl.tab") private var tab = 0

    private let tabs = ["Hue", "Saturation", "Luminance"]

    var body: some View {
        // In Black & White, Lightroom's HSL / Color panel becomes the B&W Mix.
        if model.edit.light.isMonochrome {
            PanelSection(title: "B&W", reset: { model.change { $0.light.treatment.mix = [Double](repeating: 0, count: 8) } }) {
                BWMixControls(model: model)
            }
        } else {
            colorMixer
        }
    }

    private var colorMixer: some View {
        PanelSection(title: "HSL / Color", reset: { model.change { $0.hsl = HSLParams() } }) {
            Picker("", selection: $tab) {
                ForEach(tabs.indices, id: \.self) { Text(tabs[$0]).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            ForEach(ColorBand.allCases) { band in
                SliderRow(model: model, title: band.label, key: key(band), range: -100...100, dot: band.swatch)
            }
        }
    }

    private func key(_ band: ColorBand) -> WritableKeyPath<EditSettings, Double> {
        switch tab {
        case 1: \.hsl.saturation[band.rawValue]
        case 2: \.hsl.luminance[band.rawValue]
        default: \.hsl.hue[band.rawValue]
        }
    }
}

/// Lightroom's Detail panel: sharpening and noise reduction.
struct DetailSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Detail", reset: { model.change { $0.detail = DetailParams() } }) {
            if model.zoom == nil || model.effectiveZoom < 0.99, !model.edit.detail.isDefault {
                Label("Zoom to 100% (⌘1) to judge sharpening and noise.", systemImage: "magnifyingglass")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Sharpening").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            SliderRow(model: model, title: "Amount", key: \.detail.sharpenAmount, range: 0...150)
            SliderRow(model: model, title: "Radius", key: \.detail.sharpenRadius, range: 0.5...3, step: 0.1, decimals: 1, defaultValue: 1)
            SliderRow(model: model, title: "Detail", key: \.detail.sharpenDetail, range: 0...100, defaultValue: 25)
            SliderRow(model: model, title: "Masking", key: \.detail.sharpenMasking, range: 0...100)
            Divider()
            Text("Noise Reduction").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            SliderRow(model: model, title: "Luminance", key: \.detail.noiseLuminance, range: 0...100)
            SliderRow(model: model, title: "Color", key: \.detail.noiseColor, range: 0...100)
        }
    }
}
