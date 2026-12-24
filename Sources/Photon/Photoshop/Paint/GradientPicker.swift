import PhotonCore
import SwiftUI

// The Gradient tool's gradient in the options bar, as in Photoshop: click it for the Gradient Editor,
// or the arrow beside it for the presets, the ones in the Gradients panel.

struct ToolGradientPicker: View {
    let session: DocumentSession
    let doc: DocumentModel?
    @Bindable var settings: PaintSettings
    @State private var editing = false
    @State private var picking = false

    private func shown(_ c: GradientChoice) -> GradientFill {
        let g = c.gradient(foreground: session.foreground, background: session.background)
        return doc.map { g.shown(in: $0.document.canvas.colorSpace) } ?? g
    }

    var body: some View {
        HStack(spacing: 2) {
            Button { editing = true } label: {
                GradientChip(gradient: shown(settings.gradient), width: 74, height: 18).equatable()
            }
            .buttonStyle(.plain)
            .help(settings.gradient.name + "  (click to edit)")
            .accessibilityLabel("Gradient: " + settings.gradient.name)
            .popover(isPresented: $editing) { ToolGradientEditor(session: session, settings: settings) }
            Button { GradientsPanelModel.shared.reload(); picking = true } label: {
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .suiteSpot("Gradient presets")
            .help("Gradient presets")
            .accessibilityLabel("Gradient presets")
            .popover(isPresented: $picking) { presets }
        }
    }

    /// The Gradients panel's folders, then the saved ones in none.
    private var folders: [(String, [GradientPreset])] {
        let model = GradientsPanelModel.shared
        let own = GradientPreset.builtIn(foreground: session.foreground, background: session.background)
        var out: [(String, [GradientPreset])] = []
        for g in GradientPreset.builtInGroups { out.append((g, own.filter { $0.group == g })) }
        for g in model.groups { out.append((g, model.saved.filter { $0.group == g })) }
        out.append(("Other", model.saved.filter { $0.group == nil }))
        return out
    }

    private var presets: some View {
        let folders = folders
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(folders.enumerated()), id: \.offset) { _, f in
                    if !f.1.isEmpty {
                        Text(f.0).font(.system(size: 11)).foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 5), count: 6), alignment: .leading, spacing: 5) {
                            ForEach(f.1) { p in tile(p) }
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 314).frame(maxHeight: 380)
        .environment(\.colorScheme, .dark)
    }

    private func tile(_ p: GradientPreset) -> some View {
        let c = GradientChoice(p)
        return Button { settings.gradient = c; picking = false } label: {
            GradientChip(gradient: shown(c), width: 44, height: 28).equatable()
                .overlay(Rectangle().strokeBorder(Color.white, lineWidth: settings.gradient == c ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .suiteSpot("Tool " + p.name)
        .help(p.name)
        .accessibilityLabel(p.name)
    }
}

/// The Gradient Editor on the tool's gradient. Looking at one that follows the colours, without
/// changing it, leaves it following them.
private struct ToolGradientEditor: View {
    let session: DocumentSession
    let settings: PaintSettings
    @State private var gradient: GradientFill

    init(session: DocumentSession, settings: PaintSettings) {
        self.session = session; self.settings = settings
        _gradient = State(initialValue: settings.gradient.gradient(foreground: session.foreground, background: session.background))
    }

    var body: some View {
        GradientEditorView(gradient: $gradient).onChange(of: gradient) { _, g in
            // on opening, the editor only writes the same gradient down its own way
            if g.looksLike(settings.gradient.gradient(foreground: session.foreground, background: session.background)) { return }
            settings.gradient = GradientChoice(edited: g, foreground: session.foreground, background: session.background)
        }
    }
}
