import PhotonCore
import SwiftUI

/// Lightroom's Point Color: pick colours on the photo with the eyedropper, then shift the hue,
/// saturation and luminance of colours near each one.
struct PointColorSection: View {
    @Bindable var model: LibraryModel
    /// The swatch the sliders edit. Falls back to the last swatch when it's gone (undo, another photo).
    @State private var selectedID: UUID?

    private static let prompt = "Click a colour to adjust"

    private var swatches: [PointColorSwatch] { model.edit.pointColor.swatches }
    private var selected: PointColorSwatch? { swatches.first { $0.id == selectedID } ?? swatches.last }
    private var full: Bool { swatches.count >= PointColorParams.maxSwatches }
    private var picking: Bool { model.pendingPick?.prompt == Self.prompt }

    var body: some View {
        PanelSection(title: "Point Color", reset: { model.change { $0.pointColor = PointColorParams() } }) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { picking }, set: { $0 ? startPick() : (model.pendingPick = nil) })) {
                    Label("Pick a colour", systemImage: "eyedropper")
                }
                .toggleStyle(.button).controlSize(.small)
                .disabled(full && !picking)
                .help(full ? "Up to \(PointColorParams.maxSwatches) colours: remove one to pick another"
                           : "Click a colour on the photo to adjust it")
                Spacer()
                Button { removeSelected() } label: { Image(systemName: "minus") }
                    .controlSize(.small).disabled(selected == nil).help("Remove the selected colour")
            }
            if swatches.isEmpty {
                Text("Pick a colour on the photo, then shift its hue, saturation and luminance.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                chips
                if let s = selected {
                    ParamSlider(model: model, title: "Hue Shift", value: binding(\.hueShift, s.id), range: -100...100)
                    ParamSlider(model: model, title: "Saturation Shift", value: binding(\.saturationShift, s.id), range: -100...100)
                    ParamSlider(model: model, title: "Luminance Shift", value: binding(\.luminanceShift, s.id), range: -100...100)
                    ParamSlider(model: model, title: "Range", value: binding(\.range, s.id), range: 0...100, defaultValue: 50)
                }
            }
        }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(swatches) { s in
                let isSelected = s.id == selected?.id
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: s.color.r, green: s.color.g, blue: s.color.b))
                    .frame(width: 24, height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(isSelected ? Color.white : Color.white.opacity(0.15),
                                                                     lineWidth: isSelected ? 2 : 1))
                    .padding(2)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                    .contentShape(Rectangle())
                    .onTapGesture { selectedID = s.id }
                    .lrContextMenu {
                        [.action("Delete Swatch") { selectedID = s.id; removeSelected() }]
                    }
            }
            Spacer(minLength: 0)
        }
    }

    /// One field of a swatch, found by id so a swatch removed by undo never breaks the sliders.
    /// Plain writes; the slider wraps a drag in beginChange()/endChange() for one undo step.
    private func binding(_ key: WritableKeyPath<PointColorSwatch, Double>, _ id: UUID) -> Binding<Double> {
        Binding(get: { model.edit.pointColor.swatches.first { $0.id == id }?[keyPath: key] ?? 0 },
                set: { v in
                    guard let i = model.edit.pointColor.swatches.firstIndex(where: { $0.id == id }) else { return }
                    var e = model.edit
                    e.pointColor.swatches[i][keyPath: key] = v
                    model.edit = e
                })
    }

    /// Asks the canvas for a click, samples the colour Point Color sees there and adds a swatch.
    private func startPick() {
        guard !full else { return }
        let photo = model.currentID
        model.pendingPick = .point(prompt: Self.prompt) { [model] p in
            guard model.currentID == photo, let src = model.source, src.url == model.current?.master,
                  (0...1).contains(p.x), (0...1).contains(p.y),
                  model.edit.pointColor.swatches.count < PointColorParams.maxSwatches else { return }
            // the preview's proxy size, so a raster photo reuses its cached proxy (a few ms)
            let color = PointColor.sampleColor(src, model.edit, at: p, maxDimension: LibraryModel.proxyEdge)
            let swatch = PointColorSwatch(color: color)
            model.change { $0.pointColor.swatches.append(swatch) }
            selectedID = swatch.id
        }
    }

    private func removeSelected() {
        guard let s = selected, let i = swatches.firstIndex(where: { $0.id == s.id }) else { return }
        model.change { $0.pointColor.swatches.removeAll { $0.id == s.id } }
        let rest = model.edit.pointColor.swatches
        selectedID = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
    }
}
