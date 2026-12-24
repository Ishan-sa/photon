import AppKit
import PhotonCore
import SwiftUI

/// A Generative Layer in Properties: its variations, the prompt, and Generate for more of them.
struct GenerativeProperties: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    /// The words being edited; what the shown variation was asked for until they're touched.
    @State private var typed: String?
    @Bindable private var ui = GenerativeUI.shared

    private var working: Bool { ui.busyLayer == layer.id }

    var body: some View {
        if let g = layer.generative, let shown = layer.variationIndex {
            let isImage = g.kind == .image, able = isImage ? ui.drawer != nil : true, takes = isImage ? able : ui.engine.acceptsPrompt
            let prompt = typed ?? layer.variation?.prompt ?? ""
            VStack(alignment: .leading, spacing: 8) {
                GenerativePromptField(prompt: Binding(get: { prompt }, set: { typed = $0 }), placeholder: takes ? "Prompt" : "This engine takes no prompt", enabled: takes)
                    .disabled(working)
                HStack(spacing: 6) {
                    Button("Generate") { doc.generateMore(layer.id, prompt: takes ? prompt : "") }
                        .disabled(ui.busy != nil || !able || (isImage && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        .help("Makes more variations, from what's under the layer now")
                    Button("Generate Similar") { doc.generateMore(layer.id, prompt: prompt, similar: true) }
                        .disabled(ui.busy != nil || !ui.engine.acceptsPrompt)
                        .help(ui.engine.acceptsPrompt ? "Makes more like the variation that shows" : "Needs an engine that takes a prompt")
                }
                .controlSize(.small)
                HStack(spacing: 6) {
                    Picker("", selection: Binding(get: { isImage ? ui.drawer?.id ?? "" : ui.engine.id }, set: { ui.engineID = $0 })) {
                        if isImage { ForEach(ui.drawing, id: \.id) { Text($0.name).tag($0.id) } } else { ForEach(ui.engines, id: \.id) { Text($0.name).tag($0.id) } }
                    }
                    .labelsHidden().controlSize(.small).disabled(!able)
                    GenerativeCount(limit: GenerativeEngines.limit(ui.engine)).controlSize(.small)
                }
                Text(sends(isImage)).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(ui.busy ?? "").font(.caption)
                        Spacer()
                        Button("Cancel") { ui.cancel() }.controlSize(.small)
                    }
                } else if ui.busy == nil, let e = ui.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Variation \(shown + 1) of \(g.variations.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button { step(-1, shown, g) } label: { Image(systemName: "chevron.left") }.help("The one before")
                    Button { step(1, shown, g) } label: { Image(systemName: "chevron.right") }.help("The next one")
                    Button { doc.deleteVariation(shown, of: layer.id) } label: { Image(systemName: "trash") }.disabled(g.variations.count < 2)
                        .help("Delete this variation")
                }
                .buttonStyle(.borderless)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], spacing: 6) {
                    ForEach(Array(g.variations.enumerated()), id: \.element.id) { i, v in
                        VariationThumb(url: doc.package.assetURL(v.assetID), on: i == shown)
                            .onTapGesture { typed = nil; doc.selectVariation(i, of: layer.id) }
                            .help(v.prompt ?? "Without a prompt")
                            .accessibilityLabel("Variation \(i + 1)")
                    }
                }
            }
            .onChange(of: layer.id) { typed = nil; ui.error = nil }
            .onChange(of: layer.variation?.id) { typed = nil }          // another one shows: its own words
            Divider()
        }
    }

    private func step(_ by: Int, _ shown: Int, _ g: GenerativeLayer) {
        let n = g.variations.count
        typed = nil
        if n > 1 { doc.selectVariation((shown + by + n) % n, of: layer.id) }
    }

    private func sends(_ isImage: Bool) -> String {
        if isImage, ui.drawer == nil { return "Nothing set up here makes pictures from words: see Settings ▸ AI & Remove." }
        guard let to = isImage ? ui.drawer.flatMap({ GenerativeEngines.destination($0) }) : GenerativeEngines.destination(ui.engine) else { return "Made on this Mac: nothing is sent." }
        return isImage ? "Generate sends your words to \(to); Generate Similar sends the picture too. Charged per variation."
            : "Generate sends this area and the picture around it to \(to). Charged per variation."
    }
}

/// A variation, small. Read off the main thread, once.
private struct VariationThumb: View {
    let url: URL
    let on: Bool
    @State private var image: NSImage?
    @MainActor private static let kept = NSCache<NSString, NSImage>()

    var body: some View {
        ZStack {
            Color(white: 0.2)
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }        // all of it: Expand's new parts are at its ends
        }
        .frame(width: 68, height: 68).clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? Color.accentColor : Color(white: 0.35), lineWidth: on ? 2.5 : 0.5))
        .contentShape(Rectangle())
        .task(id: url) {
            let key = url.path as NSString, from = url
            if let hit = Self.kept.object(forKey: key) { image = hit; return }
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let s = CGImageSourceCreateWithURL(from as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary)
            }.value
            guard let cg else { return }
            let made = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            Self.kept.setObject(made, forKey: key)
            image = made
        }
    }
}
