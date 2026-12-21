import PhotonCore
import SwiftUI

/// Snapshots: named versions of this photo's full settings, saved with it (in its sidecar).
/// + saves the current settings; a click puts a snapshot back (one undo step); right-click to
/// rename, update or delete.
struct SnapshotsSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        // the list is its own view: it changes with the photo, the panel round it doesn't
        PanelSection(title: "Snapshots") { SnapshotsList(model: model) }
    }
}

/// The photo's snapshots under the + button.
private struct SnapshotsList: View {
    @Bindable var model: LibraryModel
    @State private var name = ""
    @State private var deleting: Snapshot?
    @FocusState private var nameFocused: Bool

    var body: some View {
        let list = model.currentID.map { model.snapshots(for: $0) } ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(list.isEmpty ? "Save the current settings to come back to them later." : "\(list.count) saved with this photo")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { model.newSnapshot() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("New Snapshot (⌥⌘N)")
            }
            if !list.isEmpty {
                VStack(spacing: 0) {
                    ForEach(list) { snap in
                        if model.renamingSnapshot == snap.id {
                            TextField("Name", text: $name)
                                .textFieldStyle(.roundedBorder).controlSize(.small)
                                .focused($nameFocused)
                                .onAppear { name = snap.name; nameFocused = true }
                                .onSubmit { finishRename(snap.id) }
                                .onExitCommand { model.renamingSnapshot = nil }
                                .onChange(of: nameFocused) { _, f in if !f { finishRename(snap.id) } }
                        } else {
                            SnapshotRow(name: snap.name, date: snap.date, isCurrent: snap.settings == model.edit) {
                                model.applySnapshot(snap.id)
                            }
                            .lrContextMenu { LRContextMenu.snapshot(model, snap.id, delete: { deleting = snap }) }
                        }
                    }
                }
                .padding(.horizontal, -6)
            }
        }
        .alert("Delete the snapshot “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) { if let d = deleting { model.deleteSnapshot(d.id) }; deleting = nil }
        } message: {
            Text("The photo keeps its current settings.")
        }
    }

    private func finishRename(_ id: UUID) {
        guard model.renamingSnapshot == id else { return }
        model.renameSnapshot(id, to: name)
        model.renamingSnapshot = nil
    }
}

private struct SnapshotRow: View {
    let name: String
    let date: Date
    let isCurrent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(name).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if isCurrent { Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Saved \(date.formatted(date: .abbreviated, time: .shortened)). Click to apply; right-click for more.")
    }
}
