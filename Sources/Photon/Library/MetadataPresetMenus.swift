import PhotonCore
import SwiftUI

/// Lightroom's metadata presets in the app: the Metadata panel's Preset menu, the photos' right-click menu,
/// the Painter and Import. One list for all of them, read again after a change.
@MainActor @Observable final class MetadataPresetList {
    static let shared = MetadataPresetList()
    private(set) var presets = MetadataPresetStore().list()
    /// Edit Metadata Presets…
    var editing = false

    func reload() {
        let now = MetadataPresetStore().list()
        if now != presets { presets = now }
    }
    func named(_ name: String?) -> MetadataPreset? { name.flatMap { n in presets.first { $0.id == n.lowercased() } } }
}

extension LibraryModel {
    /// Puts a metadata preset on the selected photos, as one step. Its keywords join the Keyword List.
    func applyMetadataPreset(_ p: MetadataPreset) { applyLibrary(.metadataPreset(ready(p))) }

    /// The preset with its keywords as the Keyword List has them ("Places > Dubai" nests).
    func ready(_ p: MetadataPreset) -> MetadataPreset {
        guard !p.keywords.isEmpty else { return p }
        var p = p
        p.keywords = keywords.take(p.keywords.joined(separator: ", "), model: self)
        return p
    }
}

/// A pop-up of the presets with None and Edit Presets…
struct MetadataPresetPicker: View {
    var title = ""
    @Binding var chosen: String?
    /// What stands for no preset.
    var none = "None"
    @State private var editing = false
    private static let edit = "\u{1}"

    var body: some View {
        let l = MetadataPresetList.shared
        Picker(title, selection: Binding(get: { l.named(chosen)?.name ?? "" }, set: { if $0 == Self.edit { editing = true } else { chosen = $0.isEmpty ? nil : $0 } })) {
            Text(none).tag("")
            ForEach(l.presets) { Text($0.name).tag($0.name) }
            Divider()
            Text("Edit Presets…").tag(Self.edit)
        }
        .onAppear { l.reload() }
        .sheet(isPresented: $editing) { MetadataPresetsSheet(chosen: $chosen) }
    }
}

/// The Metadata panel's Preset: the one the photo has all of, else None; choosing one puts it on the selected photos.
struct MetadataPresetRow: View {
    let model: LibraryModel
    let item: PhotoItem

    var body: some View {
        let l = MetadataPresetList.shared, m = model.metadata(item.id), t = model.texts(item)
        GridRow(alignment: .firstTextBaseline) {
            Text("Preset").font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Menu(l.presets.first { $0.isOn(m, texts: t) }?.name ?? "None") {
                ForEach(l.presets) { p in Button(p.name) { model.applyMetadataPreset(p) } }
                Divider()
                Button("Edit Presets…") { l.editing = true }
            }
            .menuStyle(.borderlessButton).controlSize(.small).font(.caption).fixedSize()
            .help("Puts a metadata preset on the selected photos")
        }
        .onAppear { l.reload() }
    }
}
