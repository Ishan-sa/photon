import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// File ▸ Automate ▸ PDF Presentation…
@MainActor @Observable final class PDFPresentationModel {
    var p: PDFPresentation
    let opening: PDFPresentation
    let files = BatchFiles()
    let work = BatchWork()

    static let key = "ps.pdfPresentation"
    static var current: PDFPresentationModel?

    init() { let v = BatchMemory.load(Self.key, PDFPresentation()); p = v; opening = v }

    var canRun: Bool { !files.looking && !files.items.isEmpty && p.problem == nil }

    /// Save…: asks where, then makes it.
    func save(close: @escaping () -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Untitled.pdf"
        guard panel.runModal() == .OK, let u = panel.url else { return }
        run(to: u, close: close)
    }

    func run(to url: URL, close: @escaping () -> Void) {
        guard canRun else { return }
        BatchMemory.save(Self.key, p)
        let sources = files.sources, p = p
        work.start(sources.count) { try p.run(sources, to: url, progress: $0) } then: { r in
            close()
            switch r {
            case .failure(let e): if !(e is CancellationError) { DocumentSession.shared.alert = e.localizedDescription }
            case .success(let made): if let t = BatchWork.say(made.failed, "read and \(made.failed.count == 1 ? "isn't" : "aren't") in the PDF") { DocumentSession.shared.alert = t }
            }
        }
    }
}

struct PDFPresentationDialog: View {
    @Bindable var model: PDFPresentationModel
    let close: () -> Void

    static func present() {
        let m = PDFPresentationModel()
        if PSDialog.present({ close in PDFPresentationDialog(model: m) { PDFPresentationModel.current = nil; close() } }) { PDFPresentationModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PDF Presentation").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Source Files") { BatchFilesList(files: model.files, height: 130).frame(maxWidth: .infinity, alignment: .leading) }
                output
                slides
            }
            .disabled(model.work.isRunning)
            if let e = model.p.problem { Text(e).font(.caption).foregroundStyle(.orange) }
            BatchButtons(work: model.work, ok: "Save…", canRun: model.canRun, cancel: close, reset: { model.p = model.opening }) { model.save(close: close) }
        }
        .frame(width: 470)
    }

    private var output: some View {
        GroupBox("Output Options") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Save As:")
                    Picker("", selection: $model.p.presentation) { Text("Multi-Page Document").tag(false); Text("Presentation").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                }
                Picker("Background:", selection: $model.p.background) { ForEach(PDFPresentation.Background.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 190)
                HStack(alignment: .top) {
                    Text("Include:")
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                        GridRow { box(.filename); box(.title); box(.author); box(.exif) }
                        GridRow { box(.extension); box(.description); box(.copyright) }
                    }
                }
                HStack {
                    Text("Font Size:")
                    TextField("", value: $model.p.fontSize, format: .number.precision(.fractionLength(0...1)).grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 50)
                    Text("pt").foregroundStyle(.secondary)
                }
                .disabled(model.p.include.isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var slides: some View {
        GroupBox("Presentation Options") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Advance Every", isOn: Binding(get: { model.p.advance != nil }, set: { model.p.advance = $0 ? 5 : nil }))
                    TextField("", value: Binding(get: { model.p.advance ?? 5 }, set: { model.p.advance = $0 }), format: .number.precision(.fractionLength(0...1)).grouping(.never))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(width: 50).disabled(model.p.advance == nil)
                    Text("Seconds")
                }
                Picker("Transition:", selection: $model.p.transition) { ForEach(PDFPresentation.Transition.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 260)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!model.p.presentation)
    }

    private func box(_ i: PDFPresentation.Include) -> some View {
        Toggle(i.label, isOn: Binding(get: { model.p.include.contains(i) }, set: { if $0 { model.p.include.insert(i) } else { model.p.include.remove(i) } }))
    }
}
