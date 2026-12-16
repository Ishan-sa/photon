import PhotonCore
import SwiftUI

/// Develop presets: Photon's built-in looks and the user's own. A click applies one as a
/// single undo step; a check marks the presets the photo is currently wearing.
struct PresetsSection: View {
    @Bindable var model: LibraryModel
    private var library = PresetLibrary.shared
    @State private var creating = false
    @State private var renaming: Preset?
    @State private var newName = ""
    @State private var deleting: Preset?

    init(model: LibraryModel) { self.model = model }

    var body: some View {
        PanelSection(title: "Presets") {
            heading("Photon")
            VStack(spacing: 0) {
                ForEach(Preset.builtIns) { row($0) }
            }
            .padding(.horizontal, -6)
            Divider()
            HStack {
                heading("My Presets")
                Spacer()
                Button { creating = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("Create a preset from the current settings")
            }
            if library.presets.isEmpty {
                Text("Click + to save the current settings as a preset.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(library.presets) { p in
                        row(p).contextMenu {
                            Button("Update with Current Settings") { update(p) }
                            Button("Rename…") { newName = p.name; renaming = p }
                            Divider()
                            Button("Delete…", role: .destructive) { deleting = p }
                        }
                    }
                }
                .padding(.horizontal, -6)
            }
        }
        .onAppear { library.reload() }
        .sheet(isPresented: $creating) { NewPresetSheet(model: model, library: library) }
        .alert("Rename Preset", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { rename() }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) { delete() }
        } message: {
            Text("The preset is removed for good. Photos it was applied to keep their settings.")
        }
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }

    private func row(_ p: Preset) -> some View {
        PresetRow(name: p.name, applied: p.isApplied(to: model.edit)) {
            model.change { $0 = p.apply(to: $0) }
        }
    }

    private func update(_ p: Preset) {
        let updated = Preset(name: p.name, from: model.edit, groups: p.groups, id: p.id)
        if let err = library.perform({ try $0.update(updated) }) { model.alert = "Couldn't update the preset. \(err)" }
    }

    private func rename() {
        guard let p = renaming else { return }
        renaming = nil
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != p.name else { return }
        if let err = library.perform({ try $0.rename(p.id, to: name) }) { model.alert = "Couldn't rename the preset. \(err)" }
    }

    private func delete() {
        guard let p = deleting else { return }
        deleting = nil
        if let err = library.perform({ try $0.delete(p.id) }) { model.alert = "Couldn't delete the preset. \(err)" }
    }
}

private struct PresetRow: View {
    let name: String
    let applied: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(name).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if applied { Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
