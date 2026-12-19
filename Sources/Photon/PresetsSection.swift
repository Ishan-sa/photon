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
    @State private var newGroup = false
    @State private var renamingGroup: String?
    @State private var groupName = ""
    @State private var deletingGroup: String?
    @State private var managing = false
    /// Folded groups (Lightroom's triangles), remembered.
    @State private var folded = Set(UserDefaults.standard.stringArray(forKey: "presets.foldedGroups") ?? [])

    init(model: LibraryModel) { self.model = model }

    var body: some View {
        PanelSection(title: "Presets", accessory: AnyView(addMenu)) {
            VStack(spacing: 0) {
                ForEach(library.sections(), id: \.name) { section in
                    groupHeader(section.name, builtIn: section.builtIn, count: section.presets.count)
                    if !folded.contains(section.name) {
                        if section.presets.isEmpty {
                            Text(section.builtIn ? "" : "Empty")
                                .font(.caption).foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.vertical, 2)
                        }
                        ForEach(section.presets) { p in row(p).padding(.leading, 12).lrContextMenu { menu(p) } }
                    }
                }
            }
            .padding(.horizontal, -6)
            if !library.folders.hidden.isEmpty {
                Text("\(library.folders.hidden.count) hidden group\(library.folders.hidden.count == 1 ? "" : "s"): Manage Presets… shows \(library.folders.hidden.count == 1 ? "it" : "them")")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .onAppear { library.reload() }
        .sheet(isPresented: $creating) { NewPresetSheet(model: model, library: library) }
        .sheet(isPresented: $managing) { ManagePresetsSheet(library: library) }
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
        .alert("New Group", isPresented: $newGroup) {
            TextField("Group name", text: $groupName)
            Button("Cancel", role: .cancel) { groupName = "" }
            Button("Create") {
                if let err = library.perform({ try $0.newFolder(groupName) }) { model.alert = "Couldn't make the group. \(err)" }
                groupName = ""
            }
        }
        .alert("Rename Group", isPresented: Binding(get: { renamingGroup != nil }, set: { if !$0 { renamingGroup = nil } })) {
            TextField("Name", text: $groupName)
            Button("Cancel", role: .cancel) { renamingGroup = nil }
            Button("Rename") {
                if let old = renamingGroup, let err = library.perform({ try $0.renameFolder(old, to: groupName) }) {
                    model.alert = "Couldn't rename the group. \(err)"
                }
                renamingGroup = nil
            }
        }
        .alert("Delete the group “\(deletingGroup ?? "")”?", isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } })) {
            Button("Cancel", role: .cancel) { deletingGroup = nil }
            Button("Delete", role: .destructive) {
                if let g = deletingGroup, let err = library.perform({ try $0.deleteFolder(g) }) { model.alert = "Couldn't delete the group. \(err)" }
                deletingGroup = nil
            }
        } message: {
            Text("The group and the presets in it are removed for good. Photos they were applied to keep their settings.")
        }
    }

    /// Lightroom's + in the Presets header.
    private var addMenu: some View {
        Menu {
            Button("Create Preset…") { creating = true }
            Button("Create Group…") { groupName = ""; newGroup = true }
            Divider()
            Button("Manage Presets…") { managing = true }
        } label: { Image(systemName: "plus") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Create a preset from the current settings, make a group, or show and hide groups")
    }

    private func groupHeader(_ name: String, builtIn: Bool, count: Int) -> some View {
        let open = !folded.contains(name)
        return Button {
            if open { folded.insert(name) } else { folded.remove(name) }
            UserDefaults.standard.set(Array(folded), forKey: "presets.foldedGroups")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(name).font(.caption.weight(.medium))
                Spacer()
                if !open { Text("\(count)").font(.caption2).foregroundStyle(.tertiary) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .lrContextMenu {
            LRContextMenu.presetGroup(model, name, builtIn: builtIn,
                                      rename: { groupName = name; renamingGroup = name },
                                      delete: { deletingGroup = name },
                                      manage: { managing = true })
        }
    }

    private func row(_ p: Preset) -> some View {
        PresetRow(name: p.name, applied: p.isApplied(to: model.edit),
                  hover: { on in model.hoverPreset(on ? p : nil) }) {
            model.hoverPreset(nil)
            model.change { $0 = p.apply(to: $0) }
        }
    }

    /// Lightroom's right-click on a preset (LRContextMenus.swift).
    private func menu(_ p: Preset) -> [LRMenuItem] {
        LRContextMenu.preset(model, p, rename: { newName = p.name; renaming = p }, delete: { deleting = p })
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

/// Lightroom's Manage Presets: a check box per group; unchecked groups leave the Presets panel.
struct ManagePresetsSheet: View {
    var library: PresetLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manage Presets").font(.headline)
            Text("Groups with a check mark show in the Presets panel.").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(library.sections(all: true), id: \.name) { s in
                        Toggle(isOn: Binding(get: { !library.folders.hidden.contains(s.name) },
                                             set: { on in library.perform { try $0.setFolder(s.name, hidden: !on) } })) {
                            HStack {
                                Text(s.name)
                                Text("\(s.presets.count)").foregroundStyle(.tertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 300)
            HStack {
                Button("Show All") { for s in library.sections(all: true) { library.perform { try $0.setFolder(s.name, hidden: false) } } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

private struct PresetRow: View {
    let name: String
    let applied: Bool
    /// The pointer came onto (true) or left (false) the preset: Lightroom previews its look.
    var hover: (Bool) -> Void = { _ in }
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
        .onHover { hovering = $0; hover($0) }
    }
}
