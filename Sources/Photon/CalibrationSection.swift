import PhotonCore
import SwiftUI

/// Calibration: shadow tint and primaries. STUB until implemented.
struct CalibrationSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Calibration") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
