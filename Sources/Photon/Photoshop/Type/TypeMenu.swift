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
        for t in [PSTool.type, .verticalType] {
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
        Menu("Panels") {
            Button("Character Panel") { TypeMenuActions.showPanel(PanelID.character) }
            Button("Paragraph Panel") { TypeMenuActions.showPanel(PanelID.paragraph) }
        }
        Divider()
        Menu("Anti-Alias") {
            ForEach(TextAntiAlias.allCases, id: \.self) { aa in
                Toggle(TypeMenuActions.label(aa), isOn: Binding(get: { text?.antiAlias == aa }, set: { _ in
                    editor.applyParagraph("Anti-Alias") { $0.antiAlias = aa }
                }))
            }
        }
        .disabled(text == nil)
        Menu("Orientation") {
            Toggle("Horizontal", isOn: Binding(get: { text?.orientation == .horizontal }, set: { _ in
                editor.applyParagraph("Orientation") { $0.orientation = .horizontal }
            }))
            Toggle("Vertical", isOn: Binding(get: { text?.orientation == .vertical }, set: { _ in
                editor.applyParagraph("Orientation") { $0.orientation = .vertical }
            }))
        }
        .disabled(text == nil)
        Divider()
        Button(text?.isParagraph == true ? "Convert to Point Text" : "Convert to Paragraph Text") { doc?.toggleParagraphText() }
            .disabled(text == nil)
        Divider()
        Button("Create Work Path") { doc?.createWorkPathFromType() }.disabled(text == nil)
        Button("Convert to Shape") { doc?.convertTypeToShape() }.disabled(text == nil)
        Divider()
        Button("Rasterize Type Layer") { doc?.rasterizeTypeLayer() }.disabled(text == nil)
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
        WorkspaceController.shared.update(animated: false) { l in
            if !l.isShowing(id) { l.show(id) }
            if l.collapsed.contains(id) { l.toggleCollapsed(id) }
        }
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
        guard let (l, t) = typeTarget() else { return }
        let ppi = document.canvas.ppi
        let u = t.isParagraph ? t.toPoint(ppi: ppi) : t.toParagraph(ppi: ppi)
        change(label: t.isParagraph ? "Convert to Point Text" : "Convert to Paragraph Text") { d in
            d.update(l.id) { $0.content = .text(u) }
        }
    }

    /// The text's outlines on the canvas (canvas px).
    private func typeOutline(_ t: TextContent) -> VectorPath {
        let lay = TypeLayout(t, ppi: document.canvas.ppi)
        return lay.outline().applying(t.transform.affine(content: lay.size))
    }

    /// Type ▸ Create Work Path: the glyph outlines become the Work Path (the text stays).
    func createWorkPathFromType() {
        guard let (_, t) = typeTarget() else { return }
        let p = typeOutline(t)
        guard !p.isEmpty else { return }
        change(label: "Create Work Path") { $0.workPath = p }
        selectPath(.work)
    }

    /// Type ▸ Convert to Shape: the layer becomes a shape layer filled with the text colour.
    func convertTypeToShape() {
        guard let (l, t) = typeTarget() else { return }
        let lay = TypeLayout(t, ppi: document.canvas.ppi)
        let local = lay.outline()
        guard !local.isEmpty else { return }
        let b = local.bounds
        let path = local.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
        let tr = TextContent.moving(t.transform, contentPoint: b.origin, size: lay.size, to: .zero, size: b.size)
        let colour = TypeLayout.baseRun(t).color
        let shape = ShapeContent(path: path, fill: FillContent(.solid(colour)), transform: tr)
        change(label: "Convert to Shape") { d in d.update(l.id) { $0.content = .shape(shape) } }
    }

    /// Type ▸ Rasterize Type Layer: the text becomes pixels in an embedded bitmap on a pixel
    /// layer, keeping the layer's opacity, blending, masks and styles.
    func rasterizeTypeLayer() {
        guard let (l, _) = typeTarget() else { return }
        var solo = l
        solo.opacity = 1; solo.fill = 1; solo.blend = .normal; solo.mask = nil; solo.vectorMask = nil
        solo.styles = []; solo.clipped = false; solo.visible = true
        let alone = PhotonDocument(canvas: document.canvas, layers: [solo])
        let img = renderer.render(alone, scale: 1).cropped(to: CGRect(x: 0, y: 0, width: document.canvas.width, height: document.canvas.height))
        guard let cg = renderer.cgImage(img, format: document.canvas.pixelFormat) else { NSSound.beep(); return }
        do {
            let asset = try package.addAsset(image: cg, format: document.canvas.pixelFormat)
            let paint = PaintContent(width: document.canvas.width, height: document.canvas.height,
                                     transform: .centred(in: document.canvas), bitmapAssetID: asset)
            change(label: "Rasterize Type Layer") { d in d.update(l.id) { $0.content = .paint(paint) } }
        } catch {
            DocumentSession.shared.alert = error.localizedDescription
        }
    }
}
