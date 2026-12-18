import AppKit
import PhotonCore
import SwiftUI

// Owner: styles agent. Layer ▸ Layer Style dialog (Blending Options + every style), fx menu,
// copy/paste/clear styles, global light. The panes and controls live in Photoshop/Styles/.

// MARK: - Document operations

/// Copy Layer Style's clipboard (app-wide, like Photoshop's): the styles and blending options.
@MainActor enum LayerStyleClipboard {
    struct Copied {
        var styles: [LayerStyle]
        var blend: PhotonCore.BlendMode
        var opacity: Double
        var fill: Double
        var blendIf: BlendIf?
        var advanced: AdvancedBlending?
    }
    static var copied: Copied?
}

extension DocumentModel {
    /// Photoshop: no styles on adjustment layers, the locked Background or fully locked layers.
    func canHaveStyles(_ l: DocLayer?) -> Bool {
        guard let l else { return false }
        if case .adjustment = l.content { return false }
        return !l.isBackground && !l.locks.all
    }

    var canStyleActiveLayer: Bool { canHaveStyles(activeLayer) }

    /// Opens the Layer Style dialog for `layer` (default: the active one) on `kind`'s pane (nil =
    /// Blending Options); a style the layer doesn't have yet is added with Photoshop's defaults.
    func openLayerStyle(_ kind: LayerStyleKind? = nil, layer: UUID? = nil, blending: Bool = false) {
        guard let id = layer ?? activeLayerID, canHaveStyles(document.layer(id)) else { NSSound.beep(); return }
        if layer != nil, activeLayerID != id { select([id]) }
        LayerStyleSheet.pending = blending ? .blending : kind.map { .kind($0) }
        DocumentSession.shared.sheet = .layerStyle(id)
    }

    /// The eye on one effect row.
    func toggleStyle(_ layerID: UUID, index: Int) {
        guard let l = document.layer(layerID), l.styles.indices.contains(index) else { return }
        let on = !l.styles[index].enabled
        change(label: on ? "Show Effect" : "Hide Effect") { $0.update(layerID) { $0.styles[index].enabled = on } }
    }

    /// The eye on the "Effects" row: all of the layer's effects off, or all back on.
    func toggleEffects(_ layerID: UUID) {
        guard let l = document.layer(layerID), !l.styles.isEmpty else { return }
        let on = !l.hasActiveStyles
        change(label: on ? "Show Effects" : "Hide Effects") {
            $0.update(layerID) { for i in $0.styles.indices { $0.styles[i].enabled = on } }
        }
    }

    /// Layer ▸ Layer Style ▸ Hide All Effects / Show All Effects (every layer).
    var anyEffectShowing: Bool { document.allLayers.contains { $0.hasActiveStyles } }
    var hasAnyEffects: Bool { document.allLayers.contains { !$0.styles.isEmpty } }

    func setAllEffects(visible: Bool) {
        let ids = document.allLayers.filter { !$0.styles.isEmpty }.map(\.id)
        change(label: visible ? "Show All Effects" : "Hide All Effects") { d in
            for id in ids { d.update(id) { for i in $0.styles.indices { $0.styles[i].enabled = visible } } }
        }
    }

    func copyLayerStyle() {
        guard let l = activeLayer else { return }
        LayerStyleClipboard.copied = .init(styles: l.styles, blend: l.blend, opacity: l.opacity, fill: l.fill, blendIf: l.blendIf,
                                           advanced: l.advancedBlending)
    }

    var canPasteLayerStyle: Bool { LayerStyleClipboard.copied != nil && selectedLayers.contains { canHaveStyles($0) } }

    /// Pastes the copied styles and blending options onto every selected layer that can have them.
    func pasteLayerStyle() {
        guard let c = LayerStyleClipboard.copied else { return }
        let ids = selectedLayers.filter { canHaveStyles($0) }.map(\.id)
        change(label: "Paste Layer Style") { d in
            for id in ids {
                d.update(id) { l in
                    l.styles = c.styles; l.blendIf = c.blendIf; l.fill = c.fill; l.opacity = c.opacity
                    l.advancedBlending = c.advanced
                    if !DocumentLayerOps.isPassThroughGroup(l) { l.blend = c.blend }
                }
            }
        }
    }

    var canClearLayerStyle: Bool { selectedLayers.contains { !$0.styles.isEmpty || $0.blendIf != nil || $0.advancedBlending != nil } }

    func clearLayerStyle() {
        let ids = selectedLayerIDs
        change(label: "Clear Layer Style") { d in
            for id in ids { d.update(id) { $0.styles = []; $0.blendIf = nil; $0.advancedBlending = nil } }
        }
    }

    /// Layers panel: the fx icon or an effect row dragged onto another layer moves its effects
    /// (all, or the one at `index`); ⌥ copies them. One History step.
    func transferStyles(from source: UUID, to target: UUID, index: Int? = nil, copy: Bool) {
        guard let t = document.layer(target), canHaveStyles(t), source != target else { NSSound.beep(); return }
        var trial = document
        do { try StyleTransfer.transfer(from: source, to: target, index: index, copy: copy, in: &trial) } catch { NSSound.beep(); return }
        change(label: StyleTransfer.label(copy: copy, one: index != nil)) { d in
            try? StyleTransfer.transfer(from: source, to: target, index: index, copy: copy, in: &d)
        }
    }

    /// Layer ▸ Layer Style ▸ Global Light… and the angle controls with Use Global Light on.
    func setGlobalLight(angle: Double, altitude: Double) {
        change(label: "Global Light") { $0.globalLightAngle = angle; $0.globalLightAltitude = altitude }
    }

    /// Library patterns the styles use, copied into the document so it renders anywhere.
    func embedStylePatterns(_ styles: [LayerStyle]) -> [LayerStyle] {
        styles.contains { !$0.patterns.isEmpty } ? PatternLibrary.shared.embed(styles, into: package) : styles
    }

    /// Styles panel: a click applies the style to every selected layer that can have styles
    /// (replacing theirs; `add`, ⇧-click, adds to them).
    func applyStylePreset(_ p: StylePreset, add: Bool = false) {
        let ids = selectedLayers.filter { canHaveStyles($0) }.map(\.id)
        guard !ids.isEmpty else { NSSound.beep(); return }
        var preset = p
        preset.styles = embedStylePatterns(p.styles)
        change(label: "Apply Style") { d in
            for id in ids { d.update(id) { preset.apply(to: &$0, add: add) } }
        }
    }

    /// New Style…: the active layer's styles (and blending options) saved to the Styles panel.
    @discardableResult
    func saveStylePreset(name: String, effects: Bool = true, blending: Bool = true) -> StylePreset? {
        guard let l = activeLayer else { return nil }
        let n = name.trimmingCharacters(in: .whitespaces)
        let p = StylePreset(name: n.isEmpty ? "Style \(StylePresetLibrary.shared.saved.count + 1)" : n, from: l, effects: effects, blending: blending)
        do { try StylePresetLibrary.shared.add(p) } catch { DocumentSession.shared.alert = error.localizedDescription; return nil }
        StylesPanelModel.shared.reload()
        return p
    }

    var canCreateStyleLayers: Bool { activeLayer?.hasActiveStyles == true && canStyleActiveLayer }

    /// Layer ▸ Layer Style ▸ Create Layers: each effect as its own pixel layer.
    func createLayersFromStyles() {
        guard let id = activeLayerID, canCreateStyleLayers else { NSSound.beep(); return }
        var failure: Error?
        change(label: "Create Layers") { d in
            do { try LayerStyleLayers.createLayers(id, in: &d, renderer: renderer) } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = failure.localizedDescription }
    }
}

// MARK: - The Layer Style dialog

/// Live editing for the dialog: every change shows on the canvas at once; OK makes one History
/// step ("Layer Style"), Cancel puts everything back.
@MainActor @Observable
final class LayerStyleEditor {
    enum Pane: Hashable { case blending, style(Int) }

    let doc: DocumentModel
    let layerID: UUID
    private let original: DocLayer
    private let originalLight: (angle: Double, altitude: Double)
    /// The working copy: styles in the dialog (unchecked ones too), blending options.
    var work: DocLayer
    var lightAngle: Double
    var lightAltitude: Double
    var pane: Pane = .blending
    var preview = true { didSet { push() } }
    private var finished = false
    /// How many styles the layer had when the dialog opened (later ones are new in this session).
    private let originalKinds: Set<Int>

    init?(doc: DocumentModel, layerID: UUID) {
        guard let l = doc.document.layer(layerID) else { return nil }
        self.doc = doc; self.layerID = layerID
        original = l; work = l
        originalLight = (doc.document.globalLightAngle, doc.document.globalLightAltitude)
        lightAngle = originalLight.angle; lightAltitude = originalLight.altitude
        originalKinds = Set(l.styles.indices)
        doc.beginGesture(label: "Layer Style")
    }

    var styles: [LayerStyle] { work.styles }

    /// Writes the working copy to the document (or the original while Preview is off).
    func push() {
        guard !finished else { return }
        let l = preview ? work : original
        let a = preview ? lightAngle : originalLight.angle, h = preview ? lightAltitude : originalLight.altitude
        doc.live { d in
            d.update(layerID) { $0 = l }
            d.globalLightAngle = a; d.globalLightAltitude = h
        }
    }

    func setStyle(_ i: Int, _ s: LayerStyle) {
        guard work.styles.indices.contains(i), work.styles[i] != s else { return }
        work.styles[i] = s
        push()
    }

    /// Selects a style's pane; a kind the layer doesn't have yet is added (checked), as clicking
    /// its name in Photoshop does.
    func select(_ kind: LayerStyleKind) {
        if let i = work.styles.firstIndex(where: { $0.kind == kind }) {
            pane = .style(i)
        } else {
            add(kind)
        }
    }

    func add(_ kind: LayerStyleKind) {
        work.styles.append(kind.defaultStyle)
        pane = .style(work.styles.count - 1)
        push()
    }

    /// The checkbox: on/off for an existing style, add for a missing one.
    func toggle(_ kind: LayerStyleKind, index: Int?) {
        if let i = index {
            work.styles[i].enabled.toggle()
            pane = .style(i)
            push()
        } else {
            add(kind)
        }
    }

    func delete(_ i: Int) {
        guard work.styles.indices.contains(i) else { return }
        work.styles.remove(at: i)
        pane = .blending
        push()
    }

    func resetToDefault(_ i: Int) {
        guard work.styles.indices.contains(i) else { return }
        var s = work.styles[i].kind.defaultStyle
        s.enabled = work.styles[i].enabled
        setStyle(i, s)
    }

    func setLight(angle: Double? = nil, altitude: Double? = nil) {
        if let angle { lightAngle = Self.wrap(angle) }
        if let altitude { lightAltitude = min(max(altitude, 0), 90) }
        push()
    }

    static func wrap(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x <= -180 { x += 360 }
        return x
    }

    /// ⌥ Reset: the styles, blending options and global light as the dialog opened (it stays open).
    func reset() {
        guard !finished else { return }
        work = original
        lightAngle = originalLight.angle; lightAltitude = originalLight.altitude
        if case .style(let i) = pane, !work.styles.indices.contains(i) { pane = .blending }
        push()
    }

    func ok() {
        // styles only looked at in this session (added, then unchecked) don't stay
        let keep = work.styles.indices.filter { work.styles[$0].enabled || originalKinds.contains($0) }
        work.styles = doc.embedStylePatterns(keep.map { work.styles[$0] })
        preview = true
        push()
        finished = true
        doc.endGesture(label: "Layer Style")
    }

    func cancel() {
        guard !finished else { return }
        doc.live { d in
            d.update(layerID) { $0 = original }
            d.globalLightAngle = originalLight.angle; d.globalLightAltitude = originalLight.altitude
        }
        finished = true
        doc.endGesture(label: "Layer Style")
    }
}

/// Layer Style dialog for one layer, in Photoshop's layout: the styles list on the left with
/// Blending Options at the top, the selected one's settings, then OK / Cancel / Preview.
struct LayerStyleSheet: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editor: LayerStyleEditor?

    enum Pending { case blending, kind(LayerStyleKind) }
    /// The pane to open on (set by `openLayerStyle` just before the sheet shows).
    static var pending: Pending?
    /// The open dialog's editor (for the harness).
    static weak var current: LayerStyleEditor?

    var body: some View {
        Group {
            if let editor {
                LayerStyleDialog(editor: editor, done: { ok in
                    if ok { editor.ok() } else { editor.cancel() }
                    dismiss()
                })
            } else {
                Color.clear
            }
        }
        .frame(width: 900, height: 620)
        .onAppear {
            guard editor == nil, let e = LayerStyleEditor(doc: doc, layerID: layerID) else { return }
            switch Self.pending {
            case .kind(let k)?: e.select(k)
            case .blending?, nil: if let i = e.styles.indices.first, Self.pending == nil { e.pane = .style(i) }
            }
            Self.pending = nil
            editor = e
            Self.current = e
        }
        .onDisappear { editor?.cancel() }   // closed some other way: nothing was OK'd
    }
}

extension LayerStyleSheet.Pending: Equatable {}

struct LayerStyleDialog: View {
    @Bindable var editor: LayerStyleEditor
    let done: (Bool) -> Void
    @State private var naming = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            list
                .frame(width: 200)
            Divider()
            ScrollView {
                pane
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            Divider()
            side
                .frame(width: 130)
        }
        .background(PSLook.card)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Left: Styles

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Styles").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 8)
            row(selected: editor.pane == .blending) {
                Text("Blending Options").font(.system(size: 12, weight: editor.pane == .blending ? .semibold : .regular))
                    .padding(.leading, 8)
            } tap: { editor.pane = .blending }
            Divider().padding(.vertical, 4)
            ForEach(LayerStyleKind.allCases) { kind in
                let idx = editor.styles.indices.filter { editor.styles[$0].kind == kind }
                if idx.isEmpty {
                    styleRow(kind, index: nil)
                } else {
                    ForEach(idx, id: \.self) { i in
                        styleRow(kind, index: i, showPlus: i == idx.first)
                        if kind == .bevel { bevelSubRows(i) }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Spacer()
                Button {
                    if case .style(let i) = editor.pane { editor.delete(i) }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .disabled({ if case .style = editor.pane { return false }; return true }())
                    .help("Delete effect")
            }
            .padding(8)
        }
        .background(Color(white: 0.17))
    }

    private static let multiple: Set<LayerStyleKind> = [.stroke, .innerShadow, .colorOverlay, .gradientOverlay, .dropShadow]

    private func styleRow(_ kind: LayerStyleKind, index: Int?, showPlus: Bool = true) -> some View {
        let on = index.map { editor.styles[$0].enabled } ?? false
        let selected = index.map { editor.pane == .style($0) } ?? false
        return row(selected: selected) {
            HStack(spacing: 6) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    .onTapGesture { editor.toggle(kind, index: index) }
                Text(kind.label).font(.system(size: 12, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if Self.multiple.contains(kind), index != nil, showPlus {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        .onTapGesture { editor.add(kind) }
                        .help("Add another \(kind.label)")
                }
            }
            .padding(.leading, 8)
        } tap: {
            if let index { editor.pane = .style(index) } else { editor.add(kind) }
        }
    }

    /// Bevel & Emboss's Contour and Texture, indented under it as in Photoshop.
    @ViewBuilder private func bevelSubRows(_ i: Int) -> some View {
        if case .bevel(let b) = editor.styles[i] {
            ForEach([("Contour", b.contourEnabled), ("Texture", b.textureEnabled)], id: \.0) { name, on in
                row(selected: false) {
                    HStack(spacing: 6) {
                        Image(systemName: on ? "checkmark.square.fill" : "square")
                            .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        Text(name).font(.system(size: 11))
                    }
                    .padding(.leading, 26)
                } tap: {
                    guard case .bevel(var x) = editor.styles[i] else { return }
                    if name == "Contour" { x.contourEnabled.toggle() } else { x.textureEnabled.toggle() }
                    var st = LayerStyle.bevel(x); st.enabled = editor.styles[i].enabled
                    editor.setStyle(i, st)
                    editor.pane = .style(i)
                }
            }
        }
    }

    private func row(selected: Bool, @ViewBuilder _ content: () -> some View, tap: @escaping () -> Void) -> some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .padding(.trailing, 8)
            .background(selected ? DocLayerRow.selection : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(perform: tap)
    }

    // MARK: Middle: the selected pane

    @ViewBuilder private var pane: some View {
        switch editor.pane {
        case .blending:
            BlendingOptionsPane(editor: editor)
        case .style(let i):
            if editor.styles.indices.contains(i) {
                StylePane(editor: editor, index: i)
            }
        }
    }

    // MARK: Right: OK / Cancel / Preview

    private var side: some View {
        VStack(spacing: 10) {
            Button("OK") { done(true) }.keyboardShortcut(.defaultAction).frame(maxWidth: .infinity)
            PSCancelButton(cancel: { done(false) }, reset: { editor.reset() }).frame(maxWidth: .infinity)
            Button("New Style…") { naming = true }.frame(maxWidth: .infinity)
                .popover(isPresented: $naming) {
                    NewStylePrompt { name, effects, blending in
                        naming = false
                        guard let name else { return }
                        var l = editor.work
                        l.styles = editor.doc.embedStylePatterns(l.styles.filter(\.enabled))
                        let p = StylePreset(name: name.isEmpty ? "Style \(StylePresetLibrary.shared.saved.count + 1)" : name,
                                            from: l, effects: effects, blending: blending)
                        try? StylePresetLibrary.shared.add(p)
                        StylesPanelModel.shared.reload()
                    }
                }
            Toggle("Preview", isOn: $editor.preview).toggleStyle(.checkbox).font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            StylePreviewSwatch(editor: editor)
                .frame(width: 80, height: 80)
                .padding(.top, 6)
            Spacer()
        }
        .controlSize(.regular)
        .padding(12)
    }
}

/// The square in the dialog's corner showing the styles on a plain shape.
struct StylePreviewSwatch: View {
    let editor: LayerStyleEditor

    var body: some View {
        let img = Self.render(editor.styles.filter(\.enabled), light: (editor.lightAngle, editor.lightAltitude), with: editor.doc.renderer)
        ZStack {
            Checkerboard(cell: 5)
            if let img { Image(decorative: img, scale: 2).resizable() }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(white: 0.3)))
    }

    static func render(_ styles: [LayerStyle], light: (Double, Double), with renderer: DocumentRenderer, fill: Double = 1) -> CGImage? {
        var d = PhotonDocument(canvas: DocCanvas(width: 160, height: 160))
        d.globalLightAngle = light.0; d.globalLightAltitude = light.1
        var sq = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 90, height: 90), radii: [10, 10, 10, 10]),
                                             fill: FillContent(.solid(RGB(0.62, 0.62, 0.62))), transform: LayerTransform(x: 80, y: 80))))
        // the swatch is small: scale styles down so they read like they do on a layer
        sq.styles = styles.map { $0.scaled(by: 0.6) }
        sq.fill = fill
        d.layers = [sq]
        return renderer.cgImage(renderer.render(d, scale: 1), colorSpace: .sRGB)
    }
}

// MARK: - Menus

/// Layer ▸ Layer Style ▸ …
struct LayerStyleMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        let can = doc?.canStyleActiveLayer == true
        Button("Blending Options…") { doc?.openLayerStyle(blending: true) }.disabled(!can)
        Divider()
        ForEach(LayerStyleKind.allCases) { k in
            Button(k.label + "…") { doc?.openLayerStyle(k) }.disabled(!can)
        }
        Divider()
        Button("Copy Layer Style") { doc?.copyLayerStyle() }
            .disabled(doc?.activeLayer.map { $0.styles.isEmpty && $0.blendIf == nil && $0.advancedBlending == nil } ?? true)
        Button("Paste Layer Style") { doc?.pasteLayerStyle() }.disabled(doc?.canPasteLayerStyle != true)
        Button("Clear Layer Style") { doc?.clearLayerStyle() }.disabled(doc?.canClearLayerStyle != true)
        Divider()
        Button("Global Light…") { if let doc { GlobalLightPanel.present(doc) } }.disabled(doc == nil)
        Button("Create Layers") { doc?.createLayersFromStyles() }.disabled(doc?.canCreateStyleLayers != true)
        Divider()
        let showing = doc?.anyEffectShowing == true
        Button(showing || doc?.hasAnyEffects != true ? "Hide All Effects" : "Show All Effects") { doc?.setAllEffects(visible: !showing) }
            .disabled(doc?.hasAnyEffects != true)
    }
}

/// The Layers panel's fx button: Blending Options and each style (opens the dialog on it).
struct LayerStyleFXMenu: View {
    let doc: DocumentModel

    var body: some View {
        Menu {
            Button("Blending Options…") { doc.openLayerStyle(blending: true) }
            Divider()
            ForEach(LayerStyleKind.allCases) { k in Button(k.label + "…") { doc.openLayerStyle(k) } }
        } label: {
            Image(systemName: "fx")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!doc.canStyleActiveLayer)
        .help("Add a layer style")
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-style kind[:k=v,…]      add a style to the active layer (kind: dropShadow, inner-glow,
    ///                               bevel…; keys as `doc style`), repeatable
    /// --ps-style-demo              add a text layer and a rounded-rectangle shape layer
    /// --ps-style-select <name>     make a layer active (before --ps-style)
    /// --ps-global-light a[,alt]    the document's Global Light
    /// --ps-blend-if ch:this|under:bl,bh,wl,wh   Blend If on the active layer (ch gray/red/green/blue)
    /// --ps-style-copy-to <name>    Copy Layer Style from the active layer, paste onto <name>
    /// --ps-blending k=v[,k=v…]     Blending Options on the active layer (keys as `doc set`:
    ///                               channels, knockout, blend-interior, blend-clipped,
    ///                               transparency-shapes, mask-hides-effects, vector-mask-hides-effects;
    ///                               and fill, opacity, blend as --ps-layer-set)
    /// --ps-style-drag from>to[>copy][>n]  drag layer from's fx icon (or its effect n, from 1)
    ///                               onto layer to, as in the Layers panel (copy: ⌥ held)
    /// --ps-hide-effects            Hide All Effects
    /// --ps-style-sheet [kind|blending]  open the Layer Style dialog at the end (the snapshot shows it);
    ///   then --ps-style-edit k=v (on its style, repeatable), --ps-style-edit-light <angle>,
    ///   --ps-style-ok | --ps-style-cancel
    /// Flags run in the order given.
    static func styles(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active else { return }
        var i = 0
        var sheet: String??
        func next() -> String? { i + 1 < a.count && !a[i + 1].hasPrefix("--") ? a[i + 1] : nil }
        while i < a.count {
            let flag = a[i], v = next()
            switch flag {
            case "--ps-style-demo": styleDemo(doc)
            case "--ps-style-select":
                if let v, let l = doc.document.allLayers.last(where: { $0.name == v }) { doc.select([l.id]) }
            case "--ps-global-light":
                let p = (v ?? "").split(separator: ",").compactMap { Double($0) }
                if let ang = p.first { doc.setGlobalLight(angle: ang, altitude: p.count > 1 ? p[1] : doc.document.globalLightAltitude) }
            case "--ps-style":
                guard let v, let id = doc.activeLayerID else { break }
                let parts = v.split(separator: ":", maxSplits: 1).map(String.init)
                guard let kind = LayerStyleKind.named(parts[0]) else { print("ps-style: unknown kind \(parts[0])"); break }
                do {
                    let st = try LayerStyleParams.make(kind, parts.count > 1 ? try LayerStyleParams.pairs([parts[1]]) : [])
                    doc.change(label: "Layer Style") { $0.update(id) { $0.styles.append(st) } }
                } catch { print("ps-style:", error) }
            case "--ps-blend-if":
                // gray:under:128,160,255,255
                let p = (v ?? "").split(separator: ":").map(String.init)
                guard p.count == 3, let ch = BlendIfChannel(rawValue: p[0]), let id = doc.activeLayerID else { break }
                let n = p[2].split(separator: ",").compactMap { Double($0) }
                guard n.count == 4 else { break }
                doc.change(label: "Blending Options") {
                    $0.update(id) { l in
                        var b = l.blendIf ?? BlendIf()
                        if p[1].hasPrefix("this") { b[ch].this = BlendIfRange(n[0], n[1], n[2], n[3]) } else { b[ch].underlying = BlendIfRange(n[0], n[1], n[2], n[3]) }
                        l.blendIf = b
                    }
                }
            case "--ps-style-copy-to":
                if let v, let target = doc.document.allLayers.last(where: { $0.name == v }) {
                    doc.copyLayerStyle()
                    let keep = doc.selectedLayerIDs
                    doc.select([target.id]); doc.pasteLayerStyle(); doc.select(keep)
                }
            case "--ps-blending":
                // Advanced Blending keys, or any layer key (fill=0.3, blend=hardMix…) as --ps-layer-set takes
                guard let v, let id = doc.activeLayerID, var l = doc.document.layer(id) else { break }
                for kv in v.split(separator: ",") {
                    let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                    guard p.count == 2 else { continue }
                    do {
                        if AdvancedBlending.key(p[0]) != nil { try l.blending.set(p[0], p[1]) } else { try DocumentLayerOps.set(p[0], p[1], on: &l) }
                    } catch { print("ps-blending:", error) }
                }
                let nl = l
                doc.change(label: "Blending Options") { $0.update(id) { $0 = nl } }
            case "--ps-style-drag":
                let p = (v ?? "").split(separator: ">").map(String.init)
                guard p.count >= 2, let from = doc.document.allLayers.last(where: { $0.name == p[0] }),
                      let to = doc.document.allLayers.last(where: { $0.name == p[1] }) else { break }
                let copy = p.dropFirst(2).contains("copy")
                let n = p.dropFirst(2).compactMap { Int($0) }.first.map { $0 - 1 }
                doc.transferStyles(from: from.id, to: to.id, index: n, copy: copy)
            case "--ps-hide-effects": doc.setAllEffects(visible: false)
            case "--ps-style-sheet": sheet = .some(v)
            default: break
            }
            i += 1
        }
        if let arg = sheet {
            if arg == "blending" { doc.openLayerStyle(blending: true) } else { doc.openLayerStyle(arg.flatMap(LayerStyleKind.named)) }
            try? await Task.sleep(for: .milliseconds(800))
            if let e = LayerStyleSheet.current {
                // drive the open dialog: edit the shown style, then OK or Cancel
                for kv in values(a, "--ps-style-edit") {
                    if case .style(let i) = e.pane, let st = try? LayerStyleParams.apply(try LayerStyleParams.pairs([kv]), to: e.styles[i]) { e.setStyle(i, st) }
                }
                if let ang = value(a, "--ps-style-edit-light").flatMap(Double.init) { e.setLight(angle: ang) }
                try? await Task.sleep(for: .milliseconds(300))
                if a.contains("--ps-style-ok") || a.contains("--ps-style-cancel") {
                    if a.contains("--ps-style-ok") { e.ok() } else { e.cancel() }
                    session.sheet = nil
                    try? await Task.sleep(for: .milliseconds(300))
                    print("ps-styles: dialog", a.contains("--ps-style-ok") ? "OK" : "Cancel", "history:", doc.historyLabels)
                }
            }
        }
        for l in doc.document.allLayers where !l.styles.isEmpty || l.blendIf != nil || l.advancedBlending != nil {
            print("ps-styles:", l.name, l.styles.map { "\($0.kind.rawValue)\($0.enabled ? "" : "(off)")" }, l.blendIf == nil ? "" : "blendIf",
                  l.advancedBlending.map { b in b.described.map { "\($0.0)=\($0.1)" }.joined(separator: " ") } ?? "")
        }
        print("ps-styles: global light", doc.document.globalLightAngle, doc.document.globalLightAltitude, "history:", doc.undoLabel ?? "-")
    }

    /// A text layer and a shape layer to try styles on (the Type and Shape tools come with their
    /// own agents; the compositor already draws both kinds).
    static func styleDemo(_ doc: DocumentModel) {
        let c = doc.document.canvas
        let w = Double(c.width), h = Double(c.height)
        var run = TextRun("Photon")
        run.font = "HelveticaNeue-Bold"
        run.size = 0.16 * w * 72 / c.ppi / 3.2          // about 30% of the width tall… roughly
        run.color = RGB(0.95, 0.75, 0.2)
        let text = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: w * 0.5, y: h * 0.3))), name: "Photon")
        let rw = w * 0.42, rh = h * 0.22
        let shape = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: rw, height: rh), radii: [rh * 0.2, rh * 0.2, rh * 0.2, rh * 0.2]),
                                                 live: .rectangle(width: rw, height: rh, radii: [rh * 0.2, rh * 0.2, rh * 0.2, rh * 0.2]),
                                                 fill: FillContent(.solid(RGB(0.2, 0.45, 0.85))),
                                                 transform: LayerTransform(x: w * 0.5, y: h * 0.72))), name: "Badge")
        doc.change(label: "New Layers") { d in d.layers.append(shape); d.layers.append(text) }
        doc.select([text.id])
    }
}
