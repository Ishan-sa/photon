import AppKit
import PhotonCore
import SwiftUI

// Owner: artboards & slice agent. Artboards in Compose: Layer ▸ New ▸ Artboard… / Artboard from
// Group… / Artboard from Layers…, the Properties panel's artboard section, and the edits the
// Artboard tool, the Move tool and the canvas labels make. The model is PhotonCore's
// Artboards.swift; the canvas grows around the artboards and the view stays where it was.

extension DocumentModel {
    /// An artboard edit as one History step: the canvas grows around every artboard afterwards
    /// and the view keeps showing the same place.
    @discardableResult
    func artboardEdit<T>(_ label: String, _ body: (inout PhotonDocument) -> T) -> T {
        var result: T?
        var remap: CanvasRemap?
        let before = document.size
        change(label: label) { d in
            result = body(&d)
            remap = ArtboardOps.grow(&d)
        }
        if let remap { keepView(after: remap, oldSize: before) }
        return result!
    }

    /// Inside a gesture (a drag): grows the canvas now, as part of the same step.
    func growCanvasForArtboards() {
        var remap: CanvasRemap?
        let before = document.size
        live { remap = ArtboardOps.grow(&$0) }
        if let remap { keepView(after: remap, oldSize: before) }
    }

    /// After the canvas grew by `r`, the pan that keeps the old canvas where it was on screen.
    func keepView(after r: CanvasRemap, oldSize: CGSize) {
        guard zoom != nil else { return }                        // fitted: it refits anyway
        let k = viewScale
        let d = CGPoint(x: r.map.tx, y: r.map.ty)
        let shift = CGPoint(x: (r.newSize.width - oldSize.width) / 2 - d.x, y: (r.newSize.height - oldSize.height) / 2 - d.y)
        let v = ViewTransform.rotate(CGPoint(x: shift.x * k, y: shift.y * k), viewRotation)
        pan = CGSize(width: pan.width + v.x, height: pan.height + v.y)
    }

    // MARK: Which artboard

    /// The artboard the active layer is, or is in.
    var activeArtboardID: UUID? {
        guard let id = activeLayerID else { return nil }
        return document.artboard(containing: id)?.id
    }

    /// The selected artboards: selected artboard rows, and the artboards holding selected layers.
    var selectedArtboardIDs: [UUID] {
        var out: [UUID] = []
        for id in selectedLayerIDs { if let a = document.artboard(containing: id)?.id, !out.contains(a) { out.append(a) } }
        return out
    }

    // MARK: Layer ▸ New

    /// Layer ▸ New ▸ Artboard…: an empty artboard beside the others (the canvas's origin when it's
    /// the first). It becomes the active layer.
    func newArtboard(name: String, size: CGSize, preset: String? = nil, at rect: CGRect? = nil) {
        let r = rect ?? ArtboardOps.nextRect(size: size, in: document)
        let id = artboardEdit("New Artboard") { ArtboardOps.add(r, name: name, preset: preset, to: &$0, grow: false) }
        select([id])
    }

    /// Layer ▸ New ▸ Artboard from Group…: the active group becomes an artboard.
    func artboardFromGroup(name: String, size: CGSize?) {
        guard let g = activeLayer, g.isGroup, !g.isArtboard else { NSSound.beep(); return }
        let rect = size.map { s in
            let b = document.bounds(of: g) ?? document.canvasRect
            return CGRect(origin: b.integral.origin, size: s)
        }
        guard let id = artboardEdit("Artboard from Group", { ArtboardOps.fromGroup(g.id, name: name, rect: rect, in: &$0, grow: false) }) else { return }
        select([id])
    }

    /// Layer ▸ New ▸ Artboard from Layers…: the selected layers move into a new artboard.
    func artboardFromLayers(name: String, size: CGSize?) {
        let ids = selectedLayerIDs
        let rect = size.map { s in
            let b = document.bounds(of: ids) ?? document.canvasRect
            return CGRect(origin: b.integral.origin, size: s)
        }
        guard let id = artboardEdit("Artboard from Layers", { ArtboardOps.fromLayers(ids, name: name, rect: rect, in: &$0, grow: false) }) else {
            NSSound.beep(); return
        }
        select([id])
    }

    var canMakeArtboardFromGroup: Bool { activeLayer.map { $0.isGroup && !$0.isArtboard } ?? false }
    var canMakeArtboardFromLayers: Bool { selectedLayers.contains { !$0.isBackground } }

    // MARK: Editing artboards

    func setArtboardRect(_ id: UUID, _ rect: CGRect, label: String = "Resize Artboard") {
        artboardEdit(label) { ArtboardOps.resize(id, to: rect, in: &$0, grow: false) }
    }

    func setArtboardBackground(_ id: UUID, _ kind: ArtboardBackgroundKind, color: RGB? = nil) {
        change(label: "Artboard Background") { d in
            d.update(id) { l in
                l.artboard?.background = kind
                if let color { l.artboard?.color = color }
            }
        }
    }

    func applyArtboardPreset(_ id: UUID, _ p: ArtboardPreset) {
        guard let a = document.layer(id)?.artboard else { return }
        let s = p.pixels(ppi: document.canvas.ppi)
        artboardEdit("Resize Artboard") { d in
            ArtboardOps.resize(id, to: CGRect(origin: a.rect.origin, size: s), in: &d, grow: false)
            d.update(id) { $0.artboard?.presetName = p.name }
        }
    }

    /// Make Portrait / Make Landscape (the options bar).
    func orientArtboard(_ id: UUID, portrait: Bool) {
        guard let a = document.layer(id)?.artboard else { return }
        let r = a.rect
        guard (r.height >= r.width) != portrait else { return }
        setArtboardRect(id, CGRect(x: r.minX, y: r.minY, width: r.height, height: r.width))
    }

    /// The "+" beside the selected artboard (⌥: a copy with its layers).
    func addArtboardBeside(_ id: UUID, side: ArtboardOps.Side, duplicate: Bool) {
        guard let n = artboardEdit(duplicate ? "Duplicate Artboard" : "New Artboard", {
            ArtboardOps.addAdjacent(to: id, side: side, duplicate: duplicate, in: &$0, grow: false)
        }) else { return }
        select([n])
    }
}

// MARK: - New Artboard dialog

@MainActor enum NewArtboardDialog {
    enum Mode { case new, fromGroup, fromLayers }

    static func present(_ doc: DocumentModel, mode: Mode) {
        switch mode {
        case .fromGroup: guard doc.canMakeArtboardFromGroup else { NSSound.beep(); return }
        case .fromLayers: guard doc.canMakeArtboardFromLayers else { NSSound.beep(); return }
        case .new: break
        }
        let start = defaultSize(doc, mode: mode)
        PSDialog.present { close in
            NewArtboardView(title: title(mode), name: ArtboardOps.nextName(in: doc.document), size: start, ppi: doc.document.canvas.ppi,
                            close: close) { name, size, preset in
                run(doc, mode: mode, name: name, size: size, preset: preset)
            }
        }
    }

    static func title(_ m: Mode) -> String {
        switch m {
        case .new: "New Artboard"
        case .fromGroup: "Artboard from Group"
        case .fromLayers: "Artboard from Layers"
        }
    }

    /// Photoshop fills in the layers' bounds (from group / layers) or the last artboard's size.
    static func defaultSize(_ doc: DocumentModel, mode: Mode) -> CGSize {
        switch mode {
        case .new:
            return doc.document.artboards.last?.artboardRect?.size ?? doc.document.size
        case .fromGroup:
            return doc.activeLayer.flatMap { doc.document.bounds(of: $0) }?.integral.size ?? doc.document.size
        case .fromLayers:
            return doc.document.bounds(of: doc.selectedLayerIDs)?.integral.size ?? doc.document.size
        }
    }

    static func run(_ doc: DocumentModel, mode: Mode, name: String, size: CGSize, preset: String?) {
        switch mode {
        case .new: doc.newArtboard(name: name, size: size, preset: preset)
        case .fromGroup: doc.artboardFromGroup(name: name, size: size == defaultSize(doc, mode: mode) ? nil : size)
        case .fromLayers: doc.artboardFromLayers(name: name, size: size == defaultSize(doc, mode: mode) ? nil : size)
        }
    }
}

/// Photoshop's New Artboard dialog: Name, Set Artboard to Preset, Width, Height.
struct NewArtboardView: View {
    let title: String
    @State var name: String
    let start: CGSize
    let ppi: Double
    let close: () -> Void
    let ok: (String, CGSize, String?) -> Void
    @State private var width: Double
    @State private var height: Double
    @State private var preset = ""
    @State private var opening: (name: String, w: Double, h: Double)?

    init(title: String, name: String, size: CGSize, ppi: Double, close: @escaping () -> Void, ok: @escaping (String, CGSize, String?) -> Void) {
        self.title = title; _name = State(initialValue: name); start = size; self.ppi = ppi; self.close = close; self.ok = ok
        _width = State(initialValue: Double(size.width)); _height = State(initialValue: Double(size.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Name:")
                    TextField("", text: $name).frame(width: 220)
                }
                GridRow {
                    Text("Set Artboard to Preset:")
                    Picker("", selection: $preset) {
                        Text("Custom").tag("")
                        ForEach(ArtboardPreset.groups, id: \.self) { g in
                            Section(g) { ForEach(ArtboardPreset.all.filter { $0.group == g }) { p in Text("\(p.name)  (\(p.sizeLabel))").tag(p.name) } }
                        }
                    }
                    .labelsHidden().frame(width: 220)
                    .onChange(of: preset) { _, n in
                        guard let p = ArtboardPreset.named(n) else { return }
                        let s = p.pixels(ppi: ppi)
                        width = Double(s.width); height = Double(s.height)
                    }
                }
                GridRow {
                    Text("Width:")
                    HStack { TextField("", value: $width, format: .number.grouping(.never)).frame(width: 80); Text("px").foregroundStyle(.secondary) }
                }
                GridRow {
                    Text("Height:")
                    HStack { TextField("", value: $height, format: .number.grouping(.never)).frame(width: 80); Text("px").foregroundStyle(.secondary) }
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { name = o.name; width = o.w; height = o.h; preset = "" } })
                Button("OK") {
                    ok(name.isEmpty ? "Artboard" : name, CGSize(width: max(1, width.rounded()), height: max(1, height.rounded())), preset.isEmpty ? nil : preset)
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 400)
        .onAppear { if opening == nil { opening = (name, width, height) } }
    }
}

// MARK: - Properties: an artboard

/// The Properties panel for an artboard (Photoshop's): W, H, X, Y, the preset and orientation,
/// and Artboard Background Color.
struct ArtboardProperties: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer

    var body: some View {
        if let a = layer.artboard {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Set to Preset", selection: Binding(get: { a.presetName ?? "" }, set: { n in
                    if let p = ArtboardPreset.named(n) { doc.applyArtboardPreset(layer.id, p) }
                })) {
                    Text("Custom").tag("")
                    ForEach(ArtboardPreset.all) { Text($0.name).tag($0.name) }
                }
                .controlSize(.small)
                HStack(spacing: 8) {
                    field("W", a.width) { v in doc.setArtboardRect(layer.id, CGRect(x: a.x, y: a.y, width: v, height: a.height)) }
                    field("H", a.height) { v in doc.setArtboardRect(layer.id, CGRect(x: a.x, y: a.y, width: a.width, height: v)) }
                    Button { doc.orientArtboard(layer.id, portrait: true) } label: { Image(systemName: "rectangle.portrait") }
                        .buttonStyle(.borderless).help("Make Portrait")
                    Button { doc.orientArtboard(layer.id, portrait: false) } label: { Image(systemName: "rectangle") }
                        .buttonStyle(.borderless).help("Make Landscape")
                }
                HStack(spacing: 8) {
                    field("X", a.x) { v in doc.artboardEdit("Move Artboard") { ArtboardOps.move(layer.id, dx: v - a.x, dy: 0, in: &$0, grow: false) } }
                    field("Y", a.y) { v in doc.artboardEdit("Move Artboard") { ArtboardOps.move(layer.id, dx: 0, dy: v - a.y, in: &$0, grow: false) } }
                }
                Divider()
                Text("Artboard Background Color").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Picker("", selection: Binding(get: { a.background }, set: { doc.setArtboardBackground(layer.id, $0) })) {
                        ForEach(ArtboardBackgroundKind.allCases, id: \.self) { Text($0 == .other ? "Other" : $0.label).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).frame(width: 120)
                    if a.background == .other {
                        ColorPicker("", selection: Binding(get: { Color(.sRGB, red: a.color.r, green: a.color.g, blue: a.color.b) }, set: { c in
                            let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
                            doc.coalescedChange("Artboard Background") { d in
                                d.update(layer.id) { $0.artboard?.color = RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)) }
                            }
                        }), supportsOpacity: false).labelsHidden()
                    }
                }
                Text("\(layer.children.count) layer\(layer.children.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ label: String, _ v: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label + ":").foregroundStyle(.secondary)
            TextField("", value: Binding(get: { v }, set: { if $0 != v { set($0) } }), format: .number.precision(.fractionLength(0)).grouping(.never))
                .frame(width: 56).controlSize(.small)
            Text("px").foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
    }
}

// MARK: - Menus

/// Layer ▸ New's artboard items.
struct ArtboardNewMenuItems: View {
    let doc: DocumentModel?
    var body: some View {
        Button("Artboard…") { if let d = doc { NewArtboardDialog.present(d, mode: .new) } }.disabled(doc == nil)
        Button("Artboard from Group…") { if let d = doc { NewArtboardDialog.present(d, mode: .fromGroup) } }
            .disabled(doc?.canMakeArtboardFromGroup != true)
        Button("Artboard from Layers…") { if let d = doc { NewArtboardDialog.present(d, mode: .fromLayers) } }
            .disabled(doc?.canMakeArtboardFromLayers != true)
    }
}

/// The Layers panel's right-click items for artboards (Photoshop shows them after Group from Layers).
struct ArtboardLayerMenuItems: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    var body: some View {
        let l = doc.document.layer(layerID)
        let select = { if !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) } }
        if l?.isGroup == true, l?.isArtboard == false {
            Button("Artboard from Group…") { select(); NewArtboardDialog.present(doc, mode: .fromGroup) }
        }
        Button("Artboard from Layers…") { select(); NewArtboardDialog.present(doc, mode: .fromLayers) }
            .disabled(l?.isBackground == true)
    }
}
