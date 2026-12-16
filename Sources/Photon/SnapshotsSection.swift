import PhotonCore
import SwiftUI

/// Snapshots: named versions of this photo's settings. STUB until implemented.
struct SnapshotsSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Snapshots") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
