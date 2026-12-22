import PhotonCore
import SwiftUI

/// Photoshop-style layer stack: top layer first, Develop (the photo) at the bottom.
struct LayersPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Layers", accessory: blendPicker) {
            if let layer = model.selectedLayer {
                ParamSlider(model: model, title: "Opacity", value: Binding(
                    get: { layer.opacity * 100 }, set: { v in model.updateLayerLive(layer.id) { $0.opacity = v / 100 } }),
                    range: 0...100, defaultValue: 100, suffix: "%")
            }
            VStack(spacing: 1) {
                ForEach(Array(model.edit.layers.reversed())) { layer in
                    LayerRow(model: model, layer: layer)
                }
                DevelopRow(model: model)
            }
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 10) {
                Menu {
                    ForEach(Array(Adjustment.Kind.groups.enumerated()), id: \.offset) { i, group in
                        if i > 0 { Divider() }
                        ForEach(group, id: \.self) { k in
                            Button { model.addLayer(k) } label: { Label(k.label, systemImage: k.symbol) }
                        }
                    }
                } label: { Image(systemName: "circle.lefthalf.filled") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("New adjustment layer")
                maskMenu
                Spacer()
                Button { model.moveSelectedLayer(1) } label: { Image(systemName: "chevron.up") }
                    .help("Move layer up").disabled(model.selectedLayerIndex.map { $0 >= model.edit.layers.count - 1 } ?? true)
                Button { model.moveSelectedLayer(-1) } label: { Image(systemName: "chevron.down") }
                    .help("Move layer down").disabled(model.selectedLayerIndex.map { $0 == 0 } ?? true)
                Button { model.duplicateSelectedLayer() } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicate layer (⌘J)").disabled(model.selectedLayer == nil)
                Button { model.deleteSelectedLayer() } label: { Image(systemName: "trash") }
                    .help("Delete layer").disabled(model.selectedLayer == nil)
            }
            .buttonStyle(.borderless)
        }
    }

    /// The selected layer's blend mode, in the header like Photoshop's.
    private var blendPicker: AnyView? {
        guard let layer = model.selectedLayer else { return nil }
        return AnyView(
            Picker("", selection: Binding(get: { layer.blend }, set: { b in model.updateLayer(layer.id) { $0.blend = b } })) {
                BlendModePickerItems()
            }
            .labelsHidden().controlSize(.small).frame(maxWidth: 104)
            .help("Blend mode")
        )
    }

    private var maskMenu: some View {
        Menu {
            if let layer = model.selectedLayer {
                Button("Reveal All") { model.setMask(layer.id) { $0 = Mask(base: 1) } }
                Button("Hide All") { model.setMask(layer.id) { $0 = Mask(base: 0) } }
                Divider()
                Button("Select Subject") { model.selectSubject(nil, layer: layer.id) }
                Button("Add Subject") { model.selectSubject(.add, layer: layer.id) }
                Button("Subtract Subject") { model.selectSubject(.subtract, layer: layer.id) }
                Menu("Intersect Mask With") { IntersectMaskItems(model: model, layerID: layer.id) }.disabled(layer.mask == nil)
                Divider()
                Button("Add Luminance Range") {
                    model.setMask(layer.id) { m in
                        m.addRange(.luminance(lo: 0.6, hi: 1, feather: 0.3))
                    }
                }
                Button("Pick Color Range…") { model.tool = .eyedropper }
                Divider()
                Button("Invert Mask") { model.setMask(layer.id) { $0.invert.toggle() } }
                Button("Delete Mask") { model.removeMask(layer.id) }.disabled(layer.mask == nil)
            }
        } label: { Image(systemName: "circle.rectangle.dashed") }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(model.selectedLayer == nil)
        .help("Mask")
    }
}

private struct LayerRow: View {
    @Bindable var model: LibraryModel
    let layer: Layer
    /// Renaming in place (double-click the name, or right-click ▸ Rename…, as in Lightroom's masks).
    @State private var renaming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    private var selected: Bool { model.selectedLayerID == layer.id }

    var body: some View {
        HStack(spacing: 8) {
            Button { model.updateLayer(layer.id) { $0.visible.toggle() } } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .foregroundStyle(layer.visible ? .primary : .secondary).frame(width: 18)
            }
            .buttonStyle(.plain).help("Show / hide")
            Image(systemName: layer.adjustment.kind.symbol)
                .frame(width: 26, height: 22)
                .background(Color(white: 0.25), in: RoundedRectangle(cornerRadius: 3))
            if let mask = layer.mask {
                MaskChip(mask: mask)
                    .onTapGesture(count: 2) { model.showMaskOverlay.toggle() }
                    .help("Mask (double-click for overlay)")
            }
            if renaming {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder).controlSize(.small)
                    .focused($nameFocused)
                    .onAppear { name = layer.name; nameFocused = true }
                    .onSubmit { finishRename() }
                    .onExitCommand { renaming = false }
                    .onChange(of: nameFocused) { _, f in if !f { finishRename() } }
            } else {
                Text(layer.name).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(layer.visible ? .primary : .secondary)
                    .onTapGesture(count: 2) { model.selectedLayerID = layer.id; renaming = true }
                    .help("Double-click to rename")
            }
            Spacer(minLength: 0)
            if layer.blend != .normal || layer.opacity < 1 {
                Text(layer.opacity < 1 ? "\(Int((layer.opacity * 100).rounded()))%" : layer.blend.label)
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.selectedLayerID = layer.id })
        .lrContextMenu { LRContextMenu.layer(model, layer, rename: { renaming = true }) }
    }

    private func finishRename() {
        guard renaming else { return }
        renaming = false
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != layer.name else { return }
        model.updateLayer(layer.id) { $0.name = n }
    }
}

/// A tiny picture of what the mask is made of.
private struct MaskChip: View {
    let mask: Mask
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill((mask.base >= 1) != mask.invert ? Color.white : .black)
            if !mask.items.isEmpty {
                Image(systemName: mask.items.contains { if case .subject = $0.shape { return true }; return false } ? "person.fill" : "scribble")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.gray)
            }
        }
        .frame(width: 22, height: 22)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(white: 0.4), lineWidth: 1))
    }
}

private struct DevelopRow: View {
    @Bindable var model: LibraryModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye").foregroundStyle(.secondary).frame(width: 18)
            Image(systemName: "photo")
                .frame(width: 26, height: 22)
                .background(Color(white: 0.25), in: RoundedRectangle(cornerRadius: 3))
            Text("Develop").lineLimit(1)
            Spacer()
            Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(model.selectedLayerID == nil ? Color.accentColor.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedLayerID = nil }
        .help("The photo itself: RAW develop, Basic, Transform and Crop")
    }
}

/// A slider row bound to any value, with one undo step per drag.
struct ParamSlider: View {
    @Bindable var model: LibraryModel
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    var decimals = 0
    var defaultValue: Double = 0
    var suffix = ""
    /// The value while it's dragged: the view that made `value` waits (`PanelsWait`).
    @State private var dragged: Double?
    private var shown: Double { dragged ?? value.wrappedValue }

    private func drag(_ on: Bool) {
        PanelsWait.isOn = on
        if on { model.beginChange() } else { model.endChange(); dragged = nil }
    }
    private func live(_ v: Double) {
        if PanelsWait.isOn { dragged = v }
        value.wrappedValue = v
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { model.beginChange(); value.wrappedValue = defaultValue; model.endChange() }
                    .help("Double-click the name or the slider to reset")
                Spacer()
                ScrubbyValue(value: shown, range: range, step: step, format: .number.precision(.fractionLength(decimals)),
                             dimmed: shown == defaultValue,
                             begin: { drag(true) }, live: { live($0) }, end: { drag(false) },
                             commit: { v in model.beginChange(); value.wrappedValue = v; model.endChange() })
                if !suffix.isEmpty { Text(suffix).font(.caption).foregroundStyle(.secondary) }
            }
            Slider(value: Binding(get: { shown }, set: { v in
                guard abs(v - shown) > 1e-9 else { return }   // a layout echo, not a move
                live((v / step).rounded() * step)
            }),
                   in: range) { drag($0) }
                .controlSize(.small)
                .resetsOnDoubleClick { model.beginChange(); value.wrappedValue = defaultValue; model.endChange() }
        }
        .nudgesWithArrows { up, large in
            let v = SliderNudge.value(value.wrappedValue, range: range, step: step, up: up, large: large)
            if v != value.wrappedValue { model.beginChange(); value.wrappedValue = v; model.endChange() }
        }
        .onDisappear { if dragged != nil { PanelsWait.isOn = false } }
    }
}
