import AppKit
import PhotonCore
import SwiftUI

// Owner: type agent. The Type menu and its commands: Panels, Anti-Alias, Orientation,
// Convert to Paragraph/Point Text, Rasterize Type Layer, Create Work Path, Convert to Shape,
// Font Preview Size.

/// Registers the Type tools' options bar (once).
@MainActor enum TypeTools {
    private static var done = false
    static func install() {
        guard !done else { return }
        done = true
        for t in PSTool.type.group {
            PSOptionsBar.register(t) { s, d in AnyView(TypeOptionsBar(session: s, doc: d)) }
        }
    }
}

/// Font Preview Size (Type menu): how big the font menus draw each family's name.
enum FontPreviewSize: String, CaseIterable {
    case none, small, medium, large, extraLarge, huge
    var label: String {
        switch self {
        case .none: "None"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        case .huge: "Huge"
        }
    }
    var points: CGFloat? {
        switch self {
        case .none: nil
        case .small: 11
        case .medium: 13
        case .large: 16
        case .extraLarge: 20
        case .huge: 26
        }
    }
    @MainActor static var current: FontPreviewSize {
        get { FontPreviewSize(rawValue: UserDefaults.standard.string(forKey: "PhotonFontPreviewSize") ?? "") ?? .medium }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "PhotonFontPreviewSize") }
    }
}

/// The Type menu's items (inside `CommandMenu("Type")`).
struct TypeMenuItems: View {
    @Bindable var session: DocumentSession
    @Bindable var editor = TypeEditor.shared
    @State private var preview = FontPreviewSize.current

    private var doc: DocumentModel? { session.active }
    private var text: TextContent? {
        if let t = editor.content { return t }
        if case .text(let t) = doc?.activeLayer?.content { return t }
        return nil
    }

    var body: some View {
        let _ = TypeTools.install()
        CommandSubmenu("Panels") {
            PSMenuItem(id: "type.characterPanel")
            PSMenuItem(id: "type.paragraphPanel")
            PSMenuItem(id: "type.glyphsPanel")
            PSMenuItem(id: "type.characterStylesPanel")
            PSMenuItem(id: "type.paragraphStylesPanel")
        }
        Divider()
        CommandSubmenu("Anti-Alias") {
            ForEach(TextAntiAlias.allCases, id: \.self) { aa in
                Toggle(isOn: Binding(get: { text?.antiAlias == aa }, set: { _ in
                    editor.applyParagraph("Anti-Alias") { $0.antiAlias = aa }
                })) { MenuLabel("type.aa.\(aa.rawValue)", TypeMenuActions.label(aa)) }
                .psKey("type.aa.\(aa.rawValue)")
            }
        }
        .disabled(text == nil)
        CommandSubmenu("Orientation") {
            Toggle(isOn: Binding(get: { text?.orientation == .horizontal }, set: { _ in
                editor.applyParagraph("Orientation") { $0.orientation = .horizontal }
            })) { MenuLabel("type.horizontal", "Horizontal") }
            .psKey("type.horizontal")
            Toggle(isOn: Binding(get: { text?.orientation == .vertical }, set: { _ in
                editor.applyParagraph("Orientation") { $0.orientation = .vertical }
            })) { MenuLabel("type.vertical", "Vertical") }
            .psKey("type.vertical")
        }
        .disabled(text == nil)
        CommandSubmenu("OpenType") {
            let st = editor.currentStyles(doc: doc)
            ForEach(TypeFeature.menu, id: \.self) { f in
                Toggle(isOn: Binding(get: { uniform(st) { $0.has(f) } == true }, set: { _ in editor.toggleFeature(f, styles: st) })) { MenuLabel("type.openType.\(f.rawValue)", f.label) }
                    .disabled(!st.contains { TypeFontInfo.of($0.font).has(f) })
                    .psKey("type.openType.\(f.rawValue)")
            }
        }
        .disabled(text == nil)
        Divider()
        PSMenuItem(id: "type.toggleParagraph", title: text?.isParagraph == true ? "Convert to Point Text" : "Convert to Paragraph Text")
        Divider()
        PSMenuItems(["type.workPath", "type.convertToShape"])
        Divider()
        PSMenuItem(id: "type.rasterize")
        Divider()
        PSMenuItem(id: "type.matchFont")
        PSMenuItems(["type.loadDefaultStyles", "type.saveDefaultStyles"])
        Divider()
        PSMenuItems(["type.updateAll", "type.missingFonts", "type.loremIpsum"])
        Divider()
        Menu("Font Preview Size") {
            ForEach(FontPreviewSize.allCases, id: \.self) { s in
                Toggle(s.label, isOn: Binding(get: { preview == s }, set: { _ in FontPreviewSize.current = s; preview = s }))
            }
        }
    }
}

@MainActor enum TypeMenuActions {
    static func label(_ aa: TextAntiAlias) -> String {
        switch aa {
        case .none: "None"
        case .sharp: "Sharp"
        case .crisp: "Crisp"
        case .strong: "Strong"
        case .smooth: "Smooth"
        }
    }

    /// Opens a panel in the dock, expanded.
    static func showPanel(_ id: String) {
        WorkspaceController.shared.reveal(id)
    }
}

// MARK: - Type commands on the document

extension DocumentModel {
    /// The text layer the Type commands act on: the edited one (committed first) or the active one.
    private func typeTarget() -> (DocLayer, TextContent)? {
        if TypeEditor.shared.isEditing(self) { TypeEditor.shared.commit() }
        guard let l = activeLayer, case .text(let t) = l.content else { return nil }
        return (l, t)
    }

    /// Type ▸ Convert to Paragraph Text / Convert to Point Text.
    func toggleParagraphText() {
        guard let (l, t) = typeTarget(), !t.isOnPath else { return }
        let ppi = document.canvas.ppi
        let u = t.isParagraph ? t.toPoint(ppi: ppi) : t.toParagraph(ppi: ppi)
        change(label: t.isParagraph ? "Convert to Point Text" : "Convert to Paragraph Text") { d in
            d.update(l.id) { $0.content = .text(u) }
        }
    }

    /// Type ▸ Create Work Path: the glyph outlines become the Work Path (the text stays).
    func createWorkPathFromType() {
        guard let (_, t) = typeTarget() else { return }
        let p = TypeConvert.outline(t, ppi: document.canvas.ppi)
        guard !p.isEmpty else { return }
        change(label: "Create Work Path") { $0.workPath = p }
        selectPath(.work)
    }

    /// Type ▸ Convert to Shape: the layer becomes a shape layer filled with the text colour.
    func convertTypeToShape() {
        guard let (l, t) = typeTarget(), let shape = TypeConvert.shape(t, ppi: document.canvas.ppi) else { return }
        change(label: "Convert to Shape") { d in ShapeGeometry.replaceContent(of: l.id, with: .shape(shape), in: &d, package: package) }
    }

    /// Type ▸ Rasterize Type Layer: the text becomes pixels in an embedded bitmap on a pixel
    /// layer, keeping the layer's opacity, blending, masks and styles.
    func rasterizeTypeLayer() {
        guard let (l, _) = typeTarget() else { return }
        var d = document
        do { try LayerRasterize.content(l.id, in: &d, renderer: renderer) } catch {
            DocumentSession.shared.alert = error.localizedDescription
            return
        }
        let result = d
        change(label: "Rasterize Type Layer") { $0 = result }
    }
}
