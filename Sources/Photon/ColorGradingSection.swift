import PhotonCore
import SwiftUI

/// Color Grading: shadows, midtones, highlights and global wheels. STUB until implemented.
struct ColorGradingSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Color Grading") {
            Text("Coming soon").font(.caption).foregroundStyle(.secondary)
        }
    }
}
