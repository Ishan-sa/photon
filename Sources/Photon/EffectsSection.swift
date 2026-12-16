import PhotonCore
import SwiftUI

/// Lightroom's Effects panel: post-crop vignetting (Highlight Priority) and film grain.
struct EffectsSection: View {
    @Bindable var model: LibraryModel

    private var fx: EffectsParams { model.edit.effects }

    var body: some View {
        PanelSection(title: "Effects", reset: { model.change { $0.effects = EffectsParams() } }) {
            Text("Post-Crop Vignetting").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            SliderRow(model: model, title: "Amount", key: \.effects.vignetteAmount, range: -100...100)
            Group {
                SliderRow(model: model, title: "Midpoint", key: \.effects.vignetteMidpoint, range: 0...100, defaultValue: 50)
                SliderRow(model: model, title: "Roundness", key: \.effects.vignetteRoundness, range: -100...100)
                SliderRow(model: model, title: "Feather", key: \.effects.vignetteFeather, range: 0...100, defaultValue: 50)
            }
            .disabled(fx.vignetteAmount == 0)
            SliderRow(model: model, title: "Highlights", key: \.effects.vignetteHighlights, range: 0...100)
                .disabled(fx.vignetteAmount >= 0)
                .help("Keeps bright areas bright under a darkening vignette")
            Divider()
            Text("Grain").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            SliderRow(model: model, title: "Amount", key: \.effects.grainAmount, range: 0...100)
            Group {
                SliderRow(model: model, title: "Size", key: \.effects.grainSize, range: 0...100, defaultValue: 25)
                SliderRow(model: model, title: "Roughness", key: \.effects.grainRoughness, range: 0...100, defaultValue: 50)
            }
            .disabled(fx.grainAmount == 0)
        }
    }
}
