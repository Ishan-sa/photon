import PhotonCore
import SwiftUI

/// Select People: pick the people and parts to mask. STUB until implemented.
struct PeopleMaskSheet: View {
    @Bindable var model: LibraryModel
    let layerID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Select People").font(.headline)
            Text("Coming soon").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Select Everyone") { model.selectPeople(PeopleSelection(), nil, layer: layerID); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
    }
}
