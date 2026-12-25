import AppKit
import PhotonCore
import SwiftUI

// What the Swatches and Gradients panels share: the panel menu, folders, tiles, the name prompt,
// and dragging a preset within its panel or onto the canvas.

/// The menu in a panel's header (Photoshop's three lines).
struct PresetPanelMenu<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Menu { content } label: { Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Panel menu")
    }
}

/// How the presets are shown (the panel menu).
enum PresetLook: String, CaseIterable {
    case smallThumbnail, largeThumbnail, smallList, largeList
    var title: String {
        switch self {
        case .smallThumbnail: "Small Thumbnail"
        case .largeThumbnail: "Large Thumbnail"
        case .smallList: "Small List"
        case .largeList: "Large List"
        }
    }
    var isList: Bool { self == .smallList || self == .largeList }
    var isLarge: Bool { self == .largeThumbnail || self == .largeList }

    /// The one kept under `key` (a harness run keeps none).
    static func saved(_ key: String) -> PresetLook {
        CommandLine.arguments.contains("--harness") ? .smallThumbnail : UserDefaults.standard.string(forKey: key).flatMap(PresetLook.init) ?? .smallThumbnail
    }
    func save(_ key: String) { if !CommandLine.arguments.contains("--harness") { UserDefaults.standard.set(rawValue, forKey: key) } }
}

struct PresetLookItems: View {
    @Binding var look: PresetLook
    var body: some View {
        ForEach(PresetLook.allCases, id: \.self) { l in Toggle(l.title, isOn: Binding(get: { look == l }, set: { _ in look = l })) }
    }
}

/// Asks for a name: New Swatch, New Group, Rename.
struct PresetNamePrompt: View {
    let title: String
    @State var name: String
    let done: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            HStack {
                Text("Name:")
                TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 200).onSubmit { done(name) }
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction).suiteSpot("Cancel")
                Button("OK") { done(name) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }
}

/// A folder's row: click opens or closes it, double-click renames it.
struct PresetFolderRow: View {
    let name: String
    let open: Bool
    let selected: Bool
    let click: () -> Void
    let rename: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 9)
            Image(systemName: "folder.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            Text(name).font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 20).padding(.horizontal, 4)
        .background(selected ? DocLayerRow.selection : .clear, in: RoundedRectangle(cornerRadius: 3))
        .suiteSpot(name)
        .contentShape(Rectangle())
        .onTapGesture { if NSApp.currentEvent?.clickCount == 2 { rename() } else { click() } }
        .accessibilityAddTraits(.isButton)
    }
}

/// The search field above the presets.
struct PresetSearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 11)).onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }.buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A button along the bottom of the panel.
struct PresetPanelButton: View {
    let icon: String, help: String
    var off = false
    let act: () -> Void
    var body: some View {
        Button(action: act) { Image(systemName: icon).frame(minWidth: 16, minHeight: 18).suiteSpot(help).contentShape(Rectangle()) }
            .buttonStyle(.borderless).help(help).accessibilityLabel(help).disabled(off)
    }
}

@MainActor enum PresetAlert {
    static func deletesGroup(_ name: String) -> Bool {
        if CommandLine.arguments.contains("--harness") { return true }
        let a = NSAlert()
        a.messageText = "Delete the group “\(name)” and its contents?"
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Dragging

/// A preset on its way from a panel. Drags stay inside Photon, so what is dragged is kept here and
/// the pasteboard only says that there is one.
@MainActor enum PresetDrag {
    enum Item: Equatable { case swatch(UUID), color(RGB), swatchGroup(UUID), gradient(GradientPreset), brush(UUID) }
    static var item: Item?
    nonisolated static let type = "com.photon.compose.preset"

    static func start(_ i: Item) -> NSItemProvider {
        item = i
        let p = NSItemProvider()
        p.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { done in done(Data([1]), nil); return nil }
        return p
    }

    /// What lands on the canvas: a colour or a gradient.
    static func take() -> FillContent.Kind? {
        defer { item = nil }
        switch item {
        case .swatch(let id): return SwatchesPanelModel.shared.sheet.swatch(id).map { .solid($0.color) }
        case .color(let c): return .solid(c)
        case .gradient(let p): return .gradient(p.gradient)
        case .swatchGroup, .brush, nil: return nil
        }
    }
}

extension DocCanvasNSView {
    /// Photos dropped on the canvas are SwiftUI's; this takes only the panels' own presets.
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        switch PresetDrag.item { case nil, .swatchGroup, .brush: []; default: .copy }
    }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { draggingEntered(s) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let doc, let k = PresetDrag.take() else { return false }
        doc.dropPreset(k, at: mapping.toCanvas(convert(s.draggingLocation, from: nil)))
        return true
    }
}

// MARK: - Presets on layers

extension DocumentModel {
    /// A swatch or gradient dropped on the canvas: the shape, type or fill layer there takes it,
    /// anywhere else it becomes a new fill layer.
    func dropPreset(_ k: FillContent.Kind, at p: CGPoint) {
        if let id = layerHit(p), let l = document.layer(id), takesPresets(l) { applyPreset(k, to: [id]) } else { newFillLayer(shown(k)) }
    }

    /// The Gradients panel's click: the selected shape, type and fill layers take the gradient; with
    /// none of them it's a new Gradient Fill layer.
    func applyGradientPreset(_ g: GradientFill) {
        let ids = selectedLayers.filter(takesPresets).map(\.id)
        if ids.isEmpty { newFillLayer(shown(.gradient(g))) } else { applyPreset(.gradient(g), to: ids) }
    }

    /// Whether a click in the panels changes the selected layers (else it makes a new one).
    var selectionTakesPresets: Bool { selectedLayers.contains(where: takesPresets) }

    private func takesPresets(_ l: DocLayer) -> Bool {
        if l.locks.all || l.isBackground { return false }           // a new document's Background is a white fill; in Photoshop it's pixels
        switch l.content {
        case .fill, .shape, .text: return true
        default: return false
        }
    }

    /// A preset's colours as the document can show them (greys in a Grayscale one).
    private func shown(_ k: FillContent.Kind) -> FillContent.Kind {
        let s = document.canvas.colorSpace
        guard !s.isRGB else { return k }
        switch k {
        case .solid(let c): return .solid(DocumentPixels.shown(c, in: s))
        case .gradient(let g): return .gradient(g.shown(in: s))
        default: return k
        }
    }

    private func applyPreset(_ preset: FillContent.Kind, to ids: [UUID]) {
        let k = shown(preset)
        /// The new colours laid out as the layer's gradient is.
        func over(_ old: GradientFill?) -> FillContent.Kind {
            guard case .gradient(var g) = k, let old else { return k }
            g.style = old.style; g.angle = old.angle; g.scale = old.scale; g.reverse = old.reverse
            return .gradient(g)
        }
        func gradient(_ f: FillContent?) -> GradientFill? { if case .gradient(let g) = f?.kind { g } else { nil } }
        let label = switch ids.first.flatMap({ document.layer($0)?.content }) {
        case .shape: "Change Fill"
        case .text: k.isGradient ? "Gradient Overlay" : "Character Color"
        default: k.isGradient ? "Modify Gradient Fill Layer" : "Modify Color Fill Layer"
        }
        change(label: label) { d in
            for id in ids {
                switch d.layer(id)?.content {
                case .fill(let f): d.update(id) { $0.content = .fill(FillContent(over(gradient(f)))) }
                case .shape: ShapeGeometry.update(id, in: &d) { $0.fill = FillContent(over(gradient($0.fill))) }
                case .text(var t):
                    if case .solid(let c) = k {
                        for i in t.runs.indices { t.runs[i].color = c }
                        d.update(id) { $0.content = .text(t) }
                    } else {
                        // type has no gradient of its own: the Gradient Overlay effect
                        d.update(id) { l in
                            let i = l.styles.firstIndex { $0.kind == .gradientOverlay }
                            var o = StyleGradientOverlay()
                            if let i, case .gradientOverlay(let was) = l.styles[i] { o = was }
                            if case .gradient(let g) = over(i == nil ? nil : o.gradient) { o.gradient = g }
                            o.enabled = true
                            if let i { l.styles[i] = .gradientOverlay(o) } else { l.styles.append(.gradientOverlay(o)) }
                        }
                    }
                default: break
                }
            }
        }
    }
}
