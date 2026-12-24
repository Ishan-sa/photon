import Foundation
import Observation
import PhotonCore
import SwiftUI

/// The user's Develop presets as the app sees them (Photon's built-ins live in `Preset.builtIns`).
@MainActor @Observable
final class PresetLibrary {
    static let shared = PresetLibrary()

    let store: PresetStore
    private(set) var presets: [Preset] = []
    /// The panel's groups and which ones Manage Presets hides.
    private(set) var folders = PresetFolders()

    /// PHOTON_PRESETS_DIR points automated checks at a scratch folder instead of the real one.
    init(store: PresetStore = PresetStore(folder: ProcessInfo.processInfo.environment["PHOTON_PRESETS_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PresetStore.defaultFolder)) {
        self.store = store
        reload()
    }

    func reload() { presets = store.list(); folders = store.folders() }

    /// The groups the Presets panel shows, in order: Photon's built-ins, then the user's (A–Z),
    /// each with its presets; hidden ones left out unless `all`.
    func sections(all: Bool = false) -> [(name: String, presets: [Preset], builtIn: Bool)] {
        var out: [(String, [Preset], Bool)] = [(PresetFolders.builtIn, Preset.builtIns, true)]
        for n in folders.names { out.append((n, presets.filter { ($0.folder ?? PresetFolders.userPresets) == n }, false)) }
        return all ? out : out.filter { !folders.hidden.contains($0.0) }
    }

    /// Groups a preset can be filed in.
    var userGroups: [String] { folders.names }

    /// A user preset with this name (ignoring case and surrounding spaces), if there is one.
    func existing(named name: String) -> Preset? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return presets.first { $0.name.compare(n, options: .caseInsensitive) == .orderedSame }
    }

    /// Runs a store change and reloads; returns the error message to show, if any.
    @discardableResult
    func perform(_ body: (PresetStore) throws -> Void) -> String? {
        defer { reload() }
        do { try body(store); return nil } catch { return error.localizedDescription }
    }
}

/// "+" in the Presets panel: name the preset and choose which settings it carries.
struct NewPresetSheet: View {
    @Bindable var model: LibraryModel
    var library: PresetLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var groups = PresetGroup.defaultSelection
    @State private var folder = PresetFolders.userPresets
    @State private var newGroupName = ""
    @State private var askingGroup = false
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var replacing: Preset? { library.existing(named: trimmed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Preset").font(.headline)
            TextField("Preset name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(create)
            // Lightroom's New Develop Preset: Group, with New Group… at the bottom
            Picker("Group", selection: Binding(get: { folder }, set: { v in if v == "\u{0}new" { askingGroup = true } else { folder = v } })) {
                ForEach(Array(Set(library.userGroups + [folder])).sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { Text($0).tag($0) }
                Divider()
                Text("New Group…").tag("\u{0}new")
            }
            .alert("New Group", isPresented: $askingGroup) {
                TextField("Group name", text: $newGroupName)
                Button("Cancel", role: .cancel) { newGroupName = "" }
                Button("Create") {
                    let n = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty { folder = n }
                    newGroupName = ""
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Include").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button("All") { groups = Set(PresetGroup.allCases) }.buttonStyle(.link).font(.caption)
                    Button("None") { groups = [] }.buttonStyle(.link).font(.caption)
                }
                ForEach(PresetGroup.allCases) { g in
                    Toggle(isOn: Binding(get: { groups.contains(g) },
                                         set: { if $0 { groups.insert(g) } else { groups.remove(g) } })) {
                        HStack(spacing: 4) {
                            Text(g.label)
                            if let hint = hint(g) { Text(hint).foregroundStyle(.secondary) }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if let r = replacing {
                Text("Replaces your preset “\(r.name)”.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replacing == nil ? "Create" : "Replace", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || groups.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { nameFocused = true }
    }

    private func hint(_ g: PresetGroup) -> String? {
        switch g {
        case .light: "tone, presence, color"
        case .detail: "sharpening, noise"
        case .effects: "vignette, grain"
        case .profile: "look, B&W"
        case .colorGrading: "wheels"
        case .lensBlur: "without its brushes"
        case .hdr: "limit, look on SDR screens"
        default: nil
        }
    }

    private func create() {
        guard !trimmed.isEmpty, !groups.isEmpty else { return }
        let p = Preset(name: trimmed, from: model.edit, groups: groups, id: replacing?.id ?? UUID(),
                       folder: folder == PresetFolders.userPresets ? nil : folder)
        if let err = library.perform({ try $0.save(p); try $0.newFolder(folder) }) { model.alert = "Couldn't save the preset. \(err)" }
        dismiss()
    }
}
