import PhotonCore
import SwiftUI

/// Develop presets: save the current look, apply one in a click. STUB until implemented.
struct PresetsSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Presets") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
