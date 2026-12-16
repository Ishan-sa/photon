import PhotonCore
import SwiftUI

/// Before/After, Reference, Compare and Survey views (`model.viewLayout` ≠ .single).
/// STUB until implemented.
struct ComparisonArea: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 10) {
            Text(model.viewLayout.label).font(.title3)
            Text("Coming soon").foregroundStyle(.secondary)
            Button("Back to Loupe") { model.viewLayout = .single }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.09, green: 0.09, blue: 0.1))
    }
}
