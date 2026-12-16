import PhotonCore
import SwiftUI

/// Point Color: pick colours on the photo and shift them. STUB until implemented.
struct PointColorSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Point Color") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
