import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// File ▸ Import ▸ Variable Data Sets… and File ▸ Export ▸ Data Sets as Files….

struct ImportDataSetsDialog: View {
    struct Options: Codable, Equatable {
        var encoding: DataSetText.Encoding = .automatic
        var firstColumn = false
        var replace = false
    }

    let doc: DocumentModel
    /// The Variables dialog, when it's the one that asks: its data sets, not the document's yet.
    let model: VariablesModel?
    let close: () -> Void
    @State private var file: URL?
    @State private var o = BatchMemory.load(Self.key, Options())
    @State private var problem: String?

    static let key = "ps.importDataSets"

    static func present(_ doc: DocumentModel) { PSDialog.present { close in ImportDataSetsDialog(doc: doc, model: nil, close: close) } }
    static func present(into m: VariablesModel) { PSDialog.present { close in ImportDataSetsDialog(doc: m.doc, model: m, close: close) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Data Set").font(.headline)
            HStack {
                Button("Select File…") { choose() }
                Text(file?.lastPathComponent ?? "No file selected").foregroundStyle(file == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle).frame(width: 250, alignment: .leading)
            }
            HStack {
                Text("Encoding:")
                Picker("", selection: $o.encoding) { ForEach(DataSetText.Encoding.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 220, alignment: .leading)
            }
            Toggle("Use First Column For Data Set Names", isOn: $o.firstColumn)
            Toggle("Replace Existing Data Sets", isOn: $o.replace)
            Text(problem ?? "A comma- or tab-delimited text file: the variables' names in its first line, a data set in each line after it.")
                .font(.caption).foregroundStyle(problem == nil ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { o = BatchMemory.load(Self.key, Options()); file = nil; problem = nil })
                Button("OK") { run() }.keyboardShortcut(.defaultAction).disabled(file == nil)
            }
        }
        .frame(width: 400)
        .onChange(of: file) { problem = nil }
        .onAppear { if let f = Self.offered { file = f; Self.offered = nil } }
    }

    /// A file for the dialog to open with (the harness).
    static var offered: URL?

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText, .text]
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
        if p.runModal() == .OK { file = p.url }
    }

    private func run() {
        guard let file else { return }
        if let model {
            var d = model.work
            do { try d.importDataSets(file, encoding: o.encoding, firstColumn: o.firstColumn, replacing: o.replace) } catch { problem = error.localizedDescription; return }
            model.add(d)
        } else if let e = doc.importDataSets(file, o) { problem = e; return }
        BatchMemory.save(Self.key, o)
        close()
    }
}

struct DataSetsAsFilesDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var folder: URL?
    @State private var set: UUID?
    @State private var e: DataSetExport
    @State private var work = BatchWork()
    @State private var problem: String?

    static let key = "ps.dataSetsAsFiles"

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        _e = State(initialValue: Self.start())
        _folder = State(initialValue: DocumentSession.shared.defaultDirectory(for: doc))
    }

    /// Six fields, as Photoshop has; the empty ones say nothing.
    private static func start() -> DataSetExport {
        var e = BatchMemory.load(key, DataSetExport())
        e.naming = Array((e.naming + Array(repeating: "", count: 6)).prefix(6))
        return e
    }

    static func present(_ doc: DocumentModel) { PSDialog.present { close in DataSetsAsFilesDialog(doc: doc, close: close) } }

    private var sets: [DataSet] { doc.document.dataSets }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Data Sets as Files").font(.headline)
            GroupBox("Save Options") {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Button("Select Folder…") { browse() }
                        Text(folder?.path ?? "No folder selected").foregroundStyle(folder == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle).frame(width: 370, alignment: .leading)
                    }
                    GridRow {
                        Text("Data Set:").gridColumnAlignment(.trailing)
                        Picker("", selection: $set) {
                            Text("All Data Sets").tag(UUID?.none)
                            Divider()
                            ForEach(sets) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().frame(width: 220, alignment: .leading)
                    }
                    GridRow { Text("Save As:"); Text(PSDExport.needsLarge(doc.document.canvas) ? "Large Document Format (PSB)" : "Photoshop (PSD)") }
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("File Naming") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Example: \(example)").lineLimit(1).truncationMode(.middle)
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(0..<2, id: \.self) { r in
                            GridRow { ForEach(0..<3, id: \.self) { c in part(r * 3 + c); Text(r * 3 + c < 5 ? "+" : "").foregroundStyle(.secondary) } }
                        }
                    }
                    HStack {
                        Text("Starting serial#:")
                        TextField("", value: $e.startingSerial, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 60)
                    }
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let p = problem ?? e.problem(sets) { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            BatchButtons(work: work, canRun: folder != nil && e.problem(sets) == nil, cancel: close, reset: { e = Self.start(); set = nil }, run: run)
        }
        .frame(width: 540)
    }

    private var example: String {
        let i = sets.firstIndex { $0.id == set } ?? 0
        guard sets.indices.contains(i) else { return "" }
        return e.name(document: Self.stem(doc), set: sets[i], index: i, turn: 0) + (PSDExport.needsLarge(doc.document.canvas) ? ".psb" : ".psd")
    }
    private static func stem(_ doc: DocumentModel) -> String { (doc.title as NSString).deletingPathExtension }

    /// One of the six: typed text, or a part from the menu.
    private func part(_ n: Int) -> some View {
        HStack(spacing: 2) {
            TextField("", text: Binding(get: { e.naming.indices.contains(n) ? e.naming[n] : "" }, set: { e.naming[n] = $0; problem = nil })).labelsHidden().frame(width: 130, alignment: .leading)
            Menu("") {
                ForEach(DataSetExport.parts, id: \.self) { p in Button(p) { e.naming[n] = p } }
                Divider()
                Button("None") { e.naming[n] = "" }
            }
            .menuStyle(.borderlessButton).frame(width: 18)
        }
    }

    private func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = folder
        if p.runModal() == .OK, let u = p.url { folder = u }
    }

    private func run() {
        guard let folder else { return }
        BatchMemory.save(Self.key, e)
        Self.export(doc, e, set: set, to: folder, work: work) { r in
            switch r {
            case .success(let m):
                if !m.failed.isEmpty { problem = m.failed.prefix(4).map { "\($0.name): \($0.why)" }.joined(separator: "\n") } else { close() }
            case .failure(let x): if !(x is CancellationError) { problem = x.localizedDescription }
            }
        }
    }

    static func export(_ doc: DocumentModel, _ e: DataSetExport, set: UUID?, to folder: URL, work: BatchWork, then: @escaping @MainActor (Result<DataSetExport.Made, Error>) -> Void) {
        let s = ContactSheet.Source(doc.document, in: doc.package, name: stem(doc)), ids = set.map { [$0] } ?? []
        work.start(ids.isEmpty ? doc.document.dataSets.count : 1, { p in try e.run(s, sets: ids, to: folder, progress: p) }, then: then)
    }
}
