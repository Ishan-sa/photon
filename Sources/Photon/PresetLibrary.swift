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

    /// PHOTON_PRESETS_DIR points automated checks at a scratch folder instead of the real one.
    init(store: PresetStore = PresetStore(folder: ProcessInfo.processInfo.environment["PHOTON_PRESETS_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PresetStore.defaultFolder)) {
        self.store = store
        reload()
    }

    func reload() { presets = store.list() }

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
        default: nil
        }
    }

    private func create() {
        guard !trimmed.isEmpty, !groups.isEmpty else { return }
        let p = Preset(name: trimmed, from: model.edit, groups: groups, id: replacing?.id ?? UUID())
        if let err = library.perform({ try $0.save(p) }) { model.alert = "Couldn't save the preset. \(err)" }
        dismiss()
    }
}
