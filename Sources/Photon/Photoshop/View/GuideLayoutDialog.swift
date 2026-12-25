import AppKit
import PhotonCore
import SwiftUI

// View ▸ New Guide Layout… and New Guides From Shape.

extension DocumentModel {
    /// The selected layers' boxes, for the guides that go round them.
    fileprivate var shapeBoxes: [CGRect] {
        selectedLayerIDs.compactMap { id in
            document.layer(id).flatMap { $0.artboardRect ?? ($0.isBackground ? document.canvasRect : renderer.visibleBounds(of: $0, in: document)) }
        }
    }

    var canGuideShape: Bool { selectedLayerIDs.contains { id in document.layer(id).map { DocumentRenderer.mayHaveBounds($0, in: document) } ?? false } }

    func newGuidesFromShape() {
        let g = GuideLayout.round(shapeBoxes)
        guard !g.isEmpty else { NSSound.beep(); return }
        change(label: "New Guides From Shape") { GuideLayout.add(g, to: &$0) }
        PSViewOptions.shared.guides = true
        PSViewOptions.shared.extras = true
    }

    /// The areas the dialog's Target menu offers.
    fileprivate func areas(_ t: GuideLayoutView.Target) -> [CGRect] {
        switch t {
        case .canvas: [document.canvasRect]
        case .artboards: document.artboards.filter { selectedArtboardIDs.contains($0.id) }.compactMap(\.artboardRect)
        case .layers: shapeBoxes
        }
    }
}

@MainActor enum GuideLayoutDialog {
    static func present(_ doc: DocumentModel) {
        guard !doc.isInGesture else { NSSound.beep(); return }
        PSDialog.present { close in GuideLayoutView(doc: doc, close: close) }
    }
}

struct GuideLayoutView: View {
    enum Target: String, CaseIterable, Identifiable { case canvas = "Canvas", artboards = "Selected Artboards", layers = "Selected Layers"; var id: String { rawValue } }

    let doc: DocumentModel
    let close: () -> Void
    /// The dialog's fields as typed: blank ones are worked out.
    struct Fields: Equatable {
        var columns = true, number = "8", width = "", gutter = "20"
        var rows = false, rowNumber = "", height = "", rowGutter = ""
        var margin = false, top = "", left = "", bottom = "", right = ""
        var center = false, clear = false

        static func number(_ s: String) -> Double? {
            let t = s.lowercased().replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)
            return Double(t).flatMap { $0.isFinite ? $0 : nil }
        }
        var layout: GuideLayout {
            func n(_ s: String) -> Int? { Self.number(s).map { Int(min(max($0, 0), 1000)) } }
            return GuideLayout(columns: columns ? .init(number: n(number), size: Self.number(width), gutter: Self.number(gutter)) : nil,
                               rows: rows ? .init(number: n(rowNumber), size: Self.number(height), gutter: Self.number(rowGutter)) : nil,
                               margin: margin ? .init(top: Self.number(top), left: Self.number(left), bottom: Self.number(bottom), right: Self.number(right)) : nil,
                               centerColumns: center, clears: clear)
        }
        init() {}
        init(_ l: GuideLayout) {
            number = l.columns?.number.map(String.init) ?? ""
            gutter = l.columns?.gutter.map { PSViewExtrasOverlay.format($0) } ?? ""
        }
    }
    static var last = Fields()

    @State private var f = GuideLayoutView.last
    @State private var target = Target.canvas
    @State private var preview = true

    private var targets: [Target] { Target.allCases.filter { !doc.areas($0).isEmpty } }
    private var preset: String {
        var a = f, b = Fields()
        a.clear = false; b.clear = false
        if a == b { return "Default" }
        return GuideLayout.presets.dropFirst().first { Fields($0.layout) == a }?.name ?? "Custom"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Guide Layout").font(.headline)
            HStack {
                Text("Target:")
                Picker("", selection: $target) { ForEach(targets) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
                Spacer()
                Text("Preset:")
                Picker("", selection: Binding(get: { preset }, set: { n in if let l = GuideLayout.preset(n) { let c = f.clear; f = Fields(l); f.clear = c } })) {
                    if preset == "Custom" { Text("Custom").tag("Custom") }
                    ForEach(GuideLayout.presets.map(\.name), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            HStack(alignment: .top, spacing: 28) {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow { Toggle("Columns", isOn: $f.columns).toggleStyle(.checkbox).gridCellColumns(2) }
                    row("Number:", $f.number, f.columns, blank: ""); row("Width:", $f.width, f.columns); row("Gutter:", $f.gutter, f.columns)
                }
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow { Toggle("Rows", isOn: $f.rows).toggleStyle(.checkbox).gridCellColumns(2) }
                    row("Number:", $f.rowNumber, f.rows, blank: ""); row("Height:", $f.height, f.rows); row("Gutter:", $f.rowGutter, f.rows)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Margin", isOn: $f.margin).toggleStyle(.checkbox)
                HStack(spacing: 10) {
                    side("Top:", $f.top); side("Left:", $f.left); side("Bottom:", $f.bottom); side("Right:", $f.right)
                }
            }
            Toggle("Center Columns", isOn: $f.center).toggleStyle(.checkbox).disabled(!f.columns)
            Toggle("Clear Existing Guides", isOn: $f.clear).toggleStyle(.checkbox)
            HStack {
                Toggle("Preview", isOn: $preview).toggleStyle(.checkbox)
                Spacer()
                PSCancelButton(cancel: { show(false); doc.endGesture(); close() }, reset: { f = Self.last })
                Button("OK") {
                    show(true)
                    Self.last = f
                    doc.endGesture()
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 420)
        .onAppear {
            doc.beginGesture(label: "New Guide Layout")
            PSViewOptions.shared.guides = true
            PSViewOptions.shared.extras = true
            show(preview)
        }
        .onChange(of: f) { show(preview) }
        .onChange(of: target) { show(preview) }
        .onChange(of: preview) { show(preview) }
    }

    private func show(_ on: Bool) {
        let layout = f.layout, areas = doc.areas(target), had = before
        doc.live { d in
            d.guides = had
            if on { layout.apply(to: &d, over: areas) }
        }
    }
    @State private var before: [DocGuide]

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        _before = State(initialValue: doc.document.guides)
        _target = State(initialValue: doc.selectedArtboardIDs.isEmpty ? .canvas : .artboards)
    }

    private func row(_ label: String, _ text: Binding<String>, _ on: Bool, blank: String = "px") -> some View {
        GridRow {
            Text(label).foregroundStyle(on ? .primary : .secondary)
            TextField("", text: text, prompt: Text(blank)).frame(width: 80).disabled(!on)
        }
    }
    private func side(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(f.margin ? .primary : .secondary)
            TextField("", text: text, prompt: Text("px")).frame(width: 80).disabled(!f.margin)
        }
    }
}
