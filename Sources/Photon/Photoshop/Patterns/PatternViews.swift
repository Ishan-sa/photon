import AppKit
import PhotonCore
import SwiftUI

// Owner: patterns agent. The Patterns panel, the pattern picker, the Pattern Fill dialog and
// Properties section, Define Pattern, and the pattern controls other features show (the Paint
// Bucket's source, Edit ▸ Fill's contents, the Layers panel swatch).

/// One pattern swatch.
struct PatternSwatch: View {
    let pattern: PatternFill
    var assets: URL? = nil
    var size: CGFloat = 40
    @Bindable private var ui = PatternUI.shared

    var body: some View {
        let _ = ui.revision
        Group {
            if let img = ui.thumbnail(pattern, assets: assets, size: size) {
                Image(nsImage: img).resizable().interpolation(.none)
            } else {
                Rectangle().fill(Color.gray.opacity(0.3)).overlay(Image(systemName: "questionmark").font(.system(size: size / 3)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

/// The library as a grid of swatches; click picks one. Defined patterns can be renamed and deleted.
struct PatternGrid: View {
    @Binding var selection: PatternFill
    var size: CGFloat = 40
    var columns = 6
    var editable = false
    @Bindable private var ui = PatternUI.shared
    @State private var renaming: PatternEntry?
    @State private var newName = ""

    var body: some View {
        let items = ui.patterns
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 6), count: columns), spacing: 6) {
            ForEach(items, id: \.patternID) { p in
                let on = p.patternID == selection.patternID
                PatternSwatch(pattern: p, size: size)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(on ? PSLook.accent : Color.white.opacity(0.15), lineWidth: on ? 2 : 1))
                    .help(p.name)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        var n = p
                        n.scale = selection.scale; n.angle = selection.angle
                        n.offsetX = selection.offsetX; n.offsetY = selection.offsetY; n.linked = selection.linked
                        selection = n
                    }
                    .contextMenu {
                        if editable, let e = ui.defined.first(where: { $0.id == p.patternID }) {
                            Button("Rename Pattern…") { renaming = e; newName = e.name }
                            Button("Delete Pattern") { ui.delete(e.id) }
                        } else {
                            Text(p.name)
                        }
                    }
            }
        }
        .popover(item: $renaming) { e in
            VStack(alignment: .leading, spacing: 8) {
                Text("Pattern Name").font(.headline)
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 200)
                    .onSubmit { ui.rename(e.id, to: newName); renaming = nil }
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil }
                    Button("OK") { ui.rename(e.id, to: newName); renaming = nil }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
    }
}

/// A swatch that opens the pattern picker (options bars, sheets).
struct PatternPickerButton: View {
    @Binding var selection: PatternFill
    var size: CGFloat = 20
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                PatternSwatch(pattern: selection, size: size)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.3), lineWidth: 1))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(selection.name)
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 8) {
                Text(selection.name).font(.callout.weight(.medium))
                PatternGrid(selection: $selection, size: 40, columns: 6)
            }
            .padding(12)
        }
    }
}

/// Scale, Angle, Snap to Origin and Link with Layer (the Pattern Fill dialog and Properties).
struct PatternSettingsControls: View {
    @Binding var pattern: PatternFill
    var begin: () -> Void = {}
    var end: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ScrubbyField(label: "Angle:", value: pattern.angle, range: -180...180, suffix: "°", fieldWidth: 40, pointsPerUnit: 1,
                             showsSlider: false, begin: begin, set: { pattern.angle = $0 }, end: end)
                Spacer()
            }
            HStack {
                ScrubbyField(label: "Scale:", value: pattern.scale, range: 1...1000, suffix: "%", fieldWidth: 44,
                             begin: begin, set: { pattern.scale = max(1, $0) }, end: end)
            }
            HStack {
                Toggle("Link with Layer", isOn: $pattern.linked).toggleStyle(.checkbox).controlSize(.small)
                Spacer()
                Button("Snap to Origin") { pattern.snapToOrigin() }.controlSize(.small)
                    .disabled(pattern.offsetX == 0 && pattern.offsetY == 0)
                    .help("Start the tiling at the canvas's top-left corner")
            }
        }
    }
}

// MARK: - Dialogs

/// Layer ▸ New Fill Layer ▸ Pattern… (and double-clicking a pattern fill's thumbnail): the layer
/// updates live; Cancel takes the new layer away (or the changes back).
struct PatternFillDialog: View {
    let doc: DocumentModel
    let layerID: UUID
    /// The document and layer selection before the dialog (Cancel goes back to them).
    let before: PhotonDocument
    let selectionBefore: [UUID]
    let close: () -> Void
    @State private var pattern: PatternFill
    /// The pattern and settings the dialog opened with (⌥ Reset).
    private let opening: PatternFill

    init(doc: DocumentModel, layerID: UUID, pattern: PatternFill, before: PhotonDocument, selectionBefore: [UUID], close: @escaping () -> Void) {
        self.doc = doc; self.layerID = layerID; self.before = before; self.selectionBefore = selectionBefore; self.close = close
        _pattern = State(initialValue: pattern)
        opening = pattern
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pattern Fill").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                PatternSwatch(pattern: pattern, assets: doc.package.assetsDirectory, size: 72)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.25)))
                VStack(alignment: .leading, spacing: 6) {
                    Text(pattern.name).font(.callout.weight(.medium))
                    PatternGrid(selection: $pattern, size: 32, columns: 7)
                }
            }
            PatternSettingsControls(pattern: $pattern)
            HStack {
                Spacer()
                PSCancelButton(cancel: {
                    let b = before
                    doc.live { $0 = b }
                    doc.endGesture()
                    doc.selectedLayerIDs = selectionBefore
                    close()
                }, reset: { pattern = opening })
                Button("OK") {
                    doc.endGesture()
                    PatternUI.shared.current = pattern
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 400)
        .onChange(of: pattern) { _, p in doc.setPattern(layerID, p, live: true) }
    }

    /// Opens the dialog for a new pattern fill layer (the layer and the dialog's changes are one step).
    @MainActor static func newLayer(in doc: DocumentModel) {
        if doc.transformState.isActive { doc.commitTransform() }
        let before = doc.document, sel = doc.selectedLayerIDs
        doc.beginGesture(label: "New Pattern Fill Layer")
        guard let id = doc.newPatternFillLayer(PatternUI.shared.current),
              case .fill(let f)? = doc.document.layer(id)?.content, case .pattern(let embedded) = f.kind else { doc.endGesture(); return }
        let shown = PSDialog.present { close in
            PatternFillDialog(doc: doc, layerID: id, pattern: embedded, before: before, selectionBefore: sel, close: close)
        }
        if !shown { doc.endGesture() }
    }

    /// Opens the dialog on an existing pattern fill layer.
    @MainActor static func edit(_ id: UUID, in doc: DocumentModel) {
        guard case .fill(let f)? = doc.document.layer(id)?.content, case .pattern(let p) = f.kind else { NSSound.beep(); return }
        let before = doc.document, sel = doc.selectedLayerIDs
        doc.beginGesture(label: "Modify Pattern Fill Layer")
        if !PSDialog.present({ close in PatternFillDialog(doc: doc, layerID: id, pattern: p, before: before, selectionBefore: sel, close: close) }) {
            doc.endGesture()
        }
    }
}

/// Edit ▸ Define Pattern…: names the pattern made from the selection's bounds (or the canvas).
struct DefinePatternDialog: View {
    let image: CGImage
    let close: () -> Void
    @State private var name: String
    private let opening: String

    init(image: CGImage, close: @escaping () -> Void) {
        self.image = image; self.close = close
        opening = "Pattern \(PatternLibrary.shared.entries.count + 1)"
        _name = State(initialValue: opening)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pattern Name").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSImage(cgImage: image, size: fit(CGSize(width: image.width, height: image.height), 96)))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.25)))
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 220)
                    Text("\(image.width) × \(image.height) px").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { name = opening })
                Button("OK") { _ = PatternUI.shared.define(name: name, image: image); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 360)
    }

    private func fit(_ s: CGSize, _ m: CGFloat) -> NSSize {
        let k = min(1, m / max(s.width, s.height, 1))
        return NSSize(width: max(1, s.width * k), height: max(1, s.height * k))
    }

    @MainActor static func run(_ doc: DocumentModel?) {
        guard let doc, let img = doc.definePatternImage() else { NSSound.beep(); return }
        guard img.width <= 4000, img.height <= 4000 else {
            DocumentSession.shared.alert = "A pattern can be at most 4000 × 4000 px. Select a smaller area first."
            return
        }
        PSDialog.present { close in DefinePatternDialog(image: img, close: close) }
    }
}

// MARK: - Properties ▸ Pattern Fill

struct PatternFillEditor: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    let pattern: PatternFill

    var body: some View {
        let bind = Binding<PatternFill>(get: { pattern }, set: { doc.setPattern(layer.id, $0) })
        HStack(spacing: 10) {
            PatternPickerButton(selection: bind, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(pattern.name).font(.callout)
                Button("Pattern Fill…") { PatternFillDialog.edit(layer.id, in: doc) }.controlSize(.small)
            }
        }
        PatternSettingsControls(pattern: bind, begin: { doc.beginGesture(label: "Modify Pattern Fill Layer") }, end: { doc.endGesture() })
    }
}

// MARK: - The Patterns panel

/// Window ▸ Patterns: the library. Click picks the pattern new fills use; double-click makes a
/// Pattern fill layer with it (or applies it to the selected pattern fill layer).
struct PatternsPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var ui = PatternUI.shared

    var body: some View {
        PanelSection(title: "Patterns", accessory: AnyView(
            HStack(spacing: 8) {
                Button { DefinePatternDialog.run(session.active) } label: { Image(systemName: "plus.square") }
                    .buttonStyle(.plain).help("Define Pattern from the selection (or the canvas)")
                    .disabled(session.active == nil)
                Button { if let d = session.active { apply(ui.current, to: d) } } label: { Image(systemName: "square.fill.on.square") }
                    .buttonStyle(.plain).help("New Pattern fill layer with the selected pattern")
                    .disabled(session.active == nil)
            }
        )) {
            VStack(alignment: .leading, spacing: 6) {
                PatternGrid(selection: Binding(get: { ui.current }, set: { p in
                    ui.current = p
                    // a selected pattern fill layer takes the clicked pattern, keeping its scale and angle
                    if let d = session.active, let l = d.activeLayer, case .fill(let f) = l.content, case .pattern(var old) = f.kind {
                        old.patternID = p.patternID; old.name = p.name; old.assetID = nil
                        d.setPattern(l.id, old, label: "Modify Pattern Fill Layer")
                    }
                }), size: 34, columns: 7, editable: true)
                Text(ui.current.name).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func apply(_ p: PatternFill, to d: DocumentModel) { d.newPatternFillLayer(p) }
}

// MARK: - Other features' controls

/// Paint Bucket ▸ Source: Foreground or Pattern (shown in the painting agent's options bar).
struct BucketSourcePicker: View {
    @Bindable var session: DocumentSession
    @Bindable private var ui = PatternUI.shared

    var body: some View {
        Text("Source:").foregroundStyle(.secondary)
        Picker("", selection: $ui.bucketUsesPattern) {
            Text("Foreground").tag(false)
            Text("Pattern").tag(true)
        }
        .labelsHidden().controlSize(.small).fixedSize()
        if ui.bucketUsesPattern {
            PatternPickerButton(selection: $ui.bucketPattern, size: 18)
        } else {
            PSColorChip(session: session)
        }
    }
}

/// Edit ▸ Fill ▸ Contents: Pattern — the custom pattern picker (shown in the selections agent's sheet).
struct FillPatternRow: View {
    @Bindable private var ui = PatternUI.shared

    var body: some View {
        HStack(spacing: 8) {
            Text("Custom Pattern:")
            PatternPickerButton(selection: $ui.fillPattern, size: 28)
            Text(ui.fillPattern.name).foregroundStyle(.secondary)
        }
    }
}
