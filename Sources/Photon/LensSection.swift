import PhotonCore
import SwiftUI

/// Lens Corrections panel. STUB until implemented.
struct LensSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Lens Corrections", reset: { model.change { $0.lens = LensParams() } }) {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
