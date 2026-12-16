import PhotonCore
import SwiftUI

/// Effects panel: post-crop vignette and grain. STUB until implemented.
struct EffectsSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Effects", reset: { model.change { $0.effects = EffectsParams() } }) {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
