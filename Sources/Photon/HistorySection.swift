import PhotonCore
import SwiftUI

/// History: every step of this photo's edits; click one to go back to it. STUB until implemented.
struct HistorySection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "History") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
