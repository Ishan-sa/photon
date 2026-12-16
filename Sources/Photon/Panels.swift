import PhotonCore
import SwiftUI

/// Right-hand editing panel: Basic, Transform, Crop.
struct EditPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let item = model.current {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.master.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                            if let s = model.source {
                                Text("\(Int(model.edit.workingSize(s.size).width)) × \(Int(model.edit.workingSize(s.size).height))\(item.isRAW ? "  ·  RAW" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Reset All") { model.resetAll() }.controlSize(.small).disabled(model.edit.isDefault)
                    }
                    LayersPanel(model: model)
                    if let layer = model.selectedLayer {
                        LayerProperties(model: model, layer: layer)
                    } else {
                        BasicSection(model: model)
                        TransformSection(model: model)
                        CropSection(model: model)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(0.8)
                Spacer()
                if let reset { Button("Reset", action: reset).buttonStyle(.link).font(.caption) }
            }
            content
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

    private var value: Double { model.edit[keyPath: key] }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { model.change { $0[keyPath: key] = defaultValue } }
                    .help("Double-click to reset")
                Spacer()
                TextField("", value: Binding(get: { value }, set: { v in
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
            HStack {
                Text("White Balance").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.estimatingWB ? "…" : "Auto") { model.autoWhiteBalance() }.controlSize(.small).disabled(model.estimatingWB)
                Button("As Shot") { model.change { $0.light.temperature = 0; $0.light.tint = 0 } }.controlSize(.small)
            }
            SliderRow(model: model, title: "Temperature", key: \.light.temperature, range: -100...100)
            SliderRow(model: model, title: "Tint", key: \.light.tint, range: -100...100)
            Divider()
            SliderRow(model: model, title: "Exposure", key: \.light.exposure, range: -5...5, step: 0.05, decimals: 2)
            SliderRow(model: model, title: "Contrast", key: \.light.contrast, range: -100...100)
            SliderRow(model: model, title: "Highlights", key: \.light.highlights, range: -100...100)
            SliderRow(model: model, title: "Shadows", key: \.light.shadows, range: -100...100)
            SliderRow(model: model, title: "Whites", key: \.light.whites, range: -100...100)
            SliderRow(model: model, title: "Blacks", key: \.light.blacks, range: -100...100)
            Divider()
            SliderRow(model: model, title: "Vibrance", key: \.light.vibrance, range: -100...100)
            SliderRow(model: model, title: "Saturation", key: \.light.saturation, range: -100...100)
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
