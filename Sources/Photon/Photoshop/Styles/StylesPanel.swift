import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Styles panel: the style presets as swatches (each drawn with the style on a rounded
// square). Click applies the style to the selected layers, ⇧-click adds it to theirs; the + makes
// a New Style… from the active layer; saved styles can be renamed and deleted.

@MainActor @Observable
final class StylesPanelModel {
    static let shared = StylesPanelModel()
    private(set) var presets: [StylePreset] = StylePresetLibrary.shared.all
    private var thumbs: [String: CGImage] = [:]
    @ObservationIgnored private lazy var renderer: DocumentRenderer = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhotonStyleThumbs.photon", isDirectory: true)
        let p = DocumentPackage(directory: dir)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        return DocumentRenderer(package: p)
    }()

    func reload() {
        presets = StylePresetLibrary.shared.all
        thumbs = thumbs.filter { k, _ in presets.contains { key($0) == k } }
    }

    private func key(_ p: StylePreset) -> String {
        var h = Hasher(); h.combine(p.styles); h.combine(p.fill); return "\(p.id)-\(h.finalize())"
    }

    /// The preset drawn on the dialog's preview square (cached).
    func thumbnail(_ p: StylePreset) -> CGImage? {
        let k = key(p)
        if let t = thumbs[k] { return t }
        var styles = p.styles
        if p.fill != nil, styles.isEmpty { styles = [] }
        let img = StylePreviewSwatch.render(styles, light: (120, 30), with: renderer, fill: p.fill ?? 1)
        thumbs[k] = img
        return img
    }

    func delete(_ p: StylePreset) {
        try? StylePresetLibrary.shared.remove(p.id)
        reload()
    }

    func rename(_ p: StylePreset, to name: String) {
        try? StylePresetLibrary.shared.rename(p.id, to: name)
        reload()
    }
}

struct StylesPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = StylesPanelModel.shared
    @State private var naming = false
    @State private var renaming: StylePreset?
    @State private var newName = ""

    var body: some View {
        PanelSection(title: "Styles", accessory: AnyView(
            Button { naming = true } label: { Image(systemName: "plus.square") }
                .buttonStyle(.plain)
                .help("New Style… from the active layer's styles")
                .disabled(session.active?.activeLayer.map { $0.styles.isEmpty } ?? true)
                .popover(isPresented: $naming) {
                    NewStylePrompt { name, effects, blending in
                        naming = false
                        if let name { session.active?.saveStylePreset(name: name, effects: effects, blending: blending) }
                    }
                }
        )) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 6), alignment: .leading, spacing: 6) {
                ForEach(model.presets) { p in
                    swatch(p)
                }
            }
            .popover(item: $renaming) { p in
                VStack(alignment: .leading, spacing: 8) {
                    Text("Style Name").font(.headline)
                    TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 200)
                        .onSubmit { model.rename(p, to: newName); renaming = nil }
                    HStack {
                        Spacer()
                        Button("Cancel") { renaming = nil }
                        Button("OK") { model.rename(p, to: newName); renaming = nil }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(12)
            }
        }
    }

    private func swatch(_ p: StylePreset) -> some View {
        ZStack {
            Checkerboard(cell: 4)
            if p.styles.isEmpty {
                // Default Style (None): Photoshop's red slash
                Path { q in q.move(to: CGPoint(x: 4, y: 32)); q.addLine(to: CGPoint(x: 32, y: 4)) }.stroke(Color.red, lineWidth: 2)
            } else if let img = model.thumbnail(p) {
                Image(decorative: img, scale: 2).resizable()
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.15)))
        .help(p.name + "  (click: apply, ⇧-click: add)")
        .contentShape(Rectangle())
        .onTapGesture {
            guard let d = session.active else { NSSound.beep(); return }
            d.applyStylePreset(p, add: NSEvent.modifierFlags.contains(.shift))
        }
        .contextMenu {
            Text(p.name)
            if !p.isBuiltIn {
                Button("Rename Style…") { renaming = p; newName = p.name }
                Button("Delete Style") { model.delete(p) }
            }
        }
    }
}

/// New Style…: name, Include Layer Effects, Include Layer Blending Options.
struct NewStylePrompt: View {
    let done: (String?, Bool, Bool) -> Void
    @State private var name = "Style \(StylePresetLibrary.shared.saved.count + 1)"
    @State private var effects = true
    @State private var blending = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New Style").font(.headline)
            HStack {
                Text("Name:")
                TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 200)
                    .onSubmit { done(name, effects, blending) }
            }
            Toggle("Include Layer Effects", isOn: $effects).toggleStyle(.checkbox)
            Toggle("Include Layer Blending Options", isOn: $blending).toggleStyle(.checkbox)
            HStack {
                Spacer()
                PSCancelButton(cancel: { done(nil, effects, blending) }, reset: {
                    name = "Style \(StylePresetLibrary.shared.saved.count + 1)"; effects = true; blending = true
                })
                Button("OK") { done(name, effects, blending) }.keyboardShortcut(.defaultAction).disabled(!effects && !blending)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
