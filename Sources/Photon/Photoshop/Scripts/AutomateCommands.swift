import AppKit
import PhotonCore
import SwiftUI

// File ▸ Automate's commands for the document in front. The work is in PhotonCore/Scripts.

extension DocumentModel {
    /// File ▸ Automate ▸ Fit Image. Photoshop's History says Image Size too: that's what it does.
    func fit(_ f: FitImage) {
        guard f.problem == nil, let (w, h) = f.size(for: document.canvas) else { return }
        resizeImage(width: w, height: h)
    }

    /// File ▸ Automate ▸ Conditional Mode Change; nothing happens in a mode that isn't a source mode.
    func change(_ c: ConditionalMode) {
        guard c.applies(to: document.canvas) else { return }
        if transformState.isActive { commitTransform() }
        var d = document
        do { try c.run(on: &d, renderer: renderer) } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        let made = d
        change(label: "Conditional Mode Change") { $0 = made }
        let kept = selectedLayerIDs.filter { made.layer($0) != nil }
        if kept.count != selectedLayerIDs.count { selectedLayerIDs = kept.isEmpty ? made.layers.last.map { [$0.id] } ?? [] : kept }
    }
}

/// File ▸ Automate ▸ Fit Image…
struct FitImageDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var f: FitImage

    static let key = "ps.fitImage"

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        _f = State(initialValue: Self.start(doc))
    }

    /// Opens with the document's own size, as Photoshop's does; Don't Enlarge is remembered.
    private static func start(_ doc: DocumentModel) -> FitImage {
        FitImage(width: doc.document.canvas.width, height: doc.document.canvas.height, dontEnlarge: BatchMemory.load(key, false))
    }

    static func present(_ doc: DocumentModel) { PSDialog.present { close in FitImageDialog(doc: doc, close: close) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fit Image").font(.headline)
            GroupBox("Constrain Within") {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow { Text("Width:").gridColumnAlignment(.trailing); field($f.width); Text("pixels").foregroundStyle(.secondary) }
                    GridRow { Text("Height:"); field($f.height); Text("pixels").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("Don't Enlarge", isOn: $f.dontEnlarge)
            Text(note).font(.caption).foregroundStyle(f.problem == nil ? Color.secondary : .orange)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { f = Self.start(doc) })
                Button("OK") { BatchMemory.save(Self.key, f.dontEnlarge); close(); doc.fit(f) }.keyboardShortcut(.defaultAction).disabled(f.problem != nil)
            }
        }
        .frame(width: 300)
    }

    private var note: String {
        if let p = f.problem { return p }
        guard let (w, h) = f.size(for: doc.document.canvas) else { return "The document stays \(doc.document.canvas.width) × \(doc.document.canvas.height) pixels." }
        return "The document becomes \(w) × \(h) pixels."
    }
    private func field(_ v: Binding<Int>) -> some View {
        TextField("", value: v, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
    }
}

/// File ▸ Automate ▸ Conditional Mode Change…
struct ConditionalModeDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var c: ConditionalMode

    static let key = "ps.conditionalMode"

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        _c = State(initialValue: Self.start(doc))
    }

    private static func start(_ doc: DocumentModel) -> ConditionalMode {
        BatchMemory.load(key, ConditionalMode(sources: [ConditionalMode.Mode(doc.document.canvas)], target: .rgb))
    }

    static func present(_ doc: DocumentModel) { PSDialog.present { close in ConditionalModeDialog(doc: doc, close: close) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Conditional Mode Change").font(.headline)
            GroupBox("Source Mode") {
                HStack(alignment: .top, spacing: 18) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        let m = ConditionalMode.Mode.allCases
                        ForEach(0..<4, id: \.self) { r in GridRow { box(m[r]); box(m[r + 4]) } }
                    }
                    VStack(spacing: 6) {
                        Button("All") { c.sources = Set(ConditionalMode.Mode.allCases) }
                        Button("None") { c.sources = [] }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Target Mode") {
                Picker("Mode:", selection: $c.target) { ForEach(ConditionalMode.Mode.targets, id: \.self) { Text($0.label).tag($0) } }
                    .frame(width: 220).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(c.applies(to: doc.document.canvas) ? "This document changes from \(ConditionalMode.Mode(doc.document.canvas).label) to \(c.target.label)."
                 : "This document is \(ConditionalMode.Mode(doc.document.canvas).label) and stays as it is.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { c = Self.start(doc) })
                Button("OK") { BatchMemory.save(Self.key, c); close(); doc.change(c) }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 400)
    }

    private func box(_ m: ConditionalMode.Mode) -> some View {
        Toggle(m.label, isOn: Binding(get: { c.sources.contains(m) }, set: { if $0 { c.sources.insert(m) } else { c.sources.remove(m) } }))
    }
}
