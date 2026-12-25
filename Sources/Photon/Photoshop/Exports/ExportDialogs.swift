import AppKit
import PhotonCore
import SwiftUI

// File ▸ Export ▸ Layers to Files…, Artboards to PDF…, Paths to Illustrator…, Color Lookup Tables…,
// Zoomify… and File ▸ Package….

/// What these dialogs share: where the files go, their name, the work off the main thread and what it had to say.
@MainActor @Observable final class DialogExport {
    /// The dialog that is open (the harness).
    private(set) static weak var current: DialogExport?

    let doc: DocumentModel
    var folder: URL?
    var name: String
    let work = BatchWork()
    var problem: String? { didSet { if problem != nil { notes = [] } } }
    private(set) var notes: [String] = []
    private(set) var files: [URL] = []
    /// Everything is written, and there is something to read before the dialog goes.
    var isOver: Bool { !notes.isEmpty }

    init(_ doc: DocumentModel) {
        self.doc = doc
        name = doc.title
        folder = DocumentSession.shared.defaultDirectory(for: doc)
        Self.current = self
    }

    struct Made: Sendable { var files: [URL], notes: [String] = [], say: String? = nil }

    /// Runs `make` and closes the dialog, unless something went wrong or was left out.
    func start(_ count: Int, close: @escaping () -> Void, then: @escaping (Made) -> Void = { _ in }, _ make: @escaping @Sendable (_ folder: URL, _ progress: @escaping (Int) -> Bool) throws -> Made) {
        guard let folder else { browse(); return }
        problem = nil; files = []
        work.start(count, { try make(folder, $0) }, then: { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let m):
                files = m.files; notes = m.notes
                DocumentSession.shared.showNotice(m.say ?? "\(m.files.count) file\(m.files.count == 1 ? "" : "s") written to “\(folder.lastPathComponent)”.")
                then(m)
                if m.notes.isEmpty { close() }
            case .failure(let e): if !(e is CancellationError) { problem = e.localizedDescription }
            }
        })
    }

    func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = folder
        if p.runModal() == .OK, let u = p.url { folder = u; problem = nil }
    }

    /// `make` writes in a hidden folder, and the files move to `folder` once all of them are there. A name that's
    /// taken gets a number: nothing is written over.
    nonisolated static func deliver(to folder: URL, _ make: (URL) throws -> Made) throws -> Made {
        let fm = FileManager.default, tmp = folder.appendingPathComponent(".photon-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        var m = try make(tmp)
        m.files = try m.files.map { u in
            let stem = u.deletingPathExtension().lastPathComponent
            var to = folder.appendingPathComponent(u.lastPathComponent), n = 2
            while fm.fileExists(atPath: to.path) { to = folder.appendingPathComponent("\(stem)-\(n)").appendingPathExtension(u.pathExtension); n += 1 }
            try fm.moveItem(at: u, to: to)
            return to
        }
        return m
    }
}

/// The dialogs' frame: title, Destination and name, the options, what went wrong, and the buttons.
struct ExportShell<Options: View>: View {
    let title: String
    @Bindable var run: DialogExport
    var nameLabel: String? = "File Name:"
    var ok = "Run"
    var width: CGFloat = 460
    var canRun = true
    let close: () -> Void
    let reset: () -> Void
    let start: () -> Void
    @ViewBuilder let options: Options

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Group {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Destination:").gridColumnAlignment(.trailing)
                        HStack {
                            Text(run.folder?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle).foregroundStyle(run.folder == nil ? .secondary : .primary)
                                .frame(width: width - 215, alignment: .leading).help(run.folder?.path ?? "")
                            Button("Browse…") { run.browse() }.fixedSize()
                        }
                    }
                    if let nameLabel { GridRow { Text(nameLabel); TextField("", text: $run.name).labelsHidden().frame(width: 220) } }
                }
                options
            }
            .disabled(run.work.isRunning || run.isOver)
            if let p = run.problem { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if run.isOver {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Done, with this left out or changed:").font(.caption.bold())
                    ForEach(Array(run.notes.prefix(8).enumerated()), id: \.offset) { Text($0.element).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if run.notes.count > 8 { Text("and \(run.notes.count - 8) more").font(.caption).foregroundStyle(.secondary) }
                }
                HStack { Spacer(); Button("Done") { close() }.keyboardShortcut(.defaultAction) }
            } else {
                BatchButtons(work: run.work, ok: ok, canRun: canRun, cancel: close, reset: { run.problem = nil; reset() }, run: start)
            }
        }
        .frame(width: width)
    }
}

/// JPEG's 0–12 with its slider.
struct ExportQuality: View {
    @Binding var quality: Int
    var body: some View {
        HStack {
            Slider(value: Binding(get: { Double(quality) }, set: { quality = Int($0.rounded()) }), in: 0...12, step: 1).frame(width: 160)
            Text("\(quality)").monospacedDigit().frame(width: 24, alignment: .leading)
            Text(quality < 5 ? "Low" : quality < 8 ? "Medium" : quality < 10 ? "High" : "Maximum").foregroundStyle(.secondary).fixedSize()
        }
    }
}

// MARK: - Layers to Files

@MainActor @Observable final class LayersToFilesModel {
    static let key = "ps.layersToFiles"
    let run: DialogExport
    var o = BatchMemory.load(key, LayersToFiles())
    init(_ doc: DocumentModel) { run = DialogExport(doc) }

    var count: Int { o.layers(run.doc.document).count }

    func start(close: @escaping () -> Void) {
        var o = o
        o.prefix = run.name
        BatchMemory.save(Self.key, o)
        let d = run.doc.document, r = run.doc.renderer
        run.start(count, close: close) { [o] folder, progress in
            try DialogExport.deliver(to: folder) { let m = try o.run(d, renderer: r, to: $0, progress: progress); return .init(files: m.files, notes: m.notes) }
        }
    }
}

struct LayersToFilesDialog: View {
    @Bindable var model: LayersToFilesModel
    let close: () -> Void
    private(set) static weak var current: LayersToFilesModel?

    static func present(_ doc: DocumentModel) {
        let m = LayersToFilesModel(doc)
        if PSDialog.present({ close in LayersToFilesDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        ExportShell(title: "Export Layers to Files", run: model.run, nameLabel: "File Name Prefix:", canRun: model.count > 0, close: close,
                    reset: { model.o = LayersToFiles(); model.run.name = model.run.doc.title }, start: { model.start(close: close) }) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Visible Layers Only", isOn: $model.o.visibleOnly)
                Toggle("Trim Layers", isOn: $model.o.trim)
            }
            GroupBox("File Type") { LayerFileOptionsView(o: $model.o.file).padding(4).frame(maxWidth: .infinity, alignment: .leading) }
            Text("\(model.count) layer\(model.count == 1 ? "" : "s"), a file each, numbered from the top.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LayerFileOptionsView: View {
    @Binding var o: LayerFileOptions
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $o.kind) { ForEach(LayerFileOptions.Kind.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 130, alignment: .leading)
            if o.kind.holdsProfile { Toggle("Include ICC Profile", isOn: $o.includeICC) }
            switch o.kind {
            case .jpeg: HStack { Text("Quality:"); ExportQuality(quality: $o.quality) }
            case .pdf:
                Picker("Encoding:", selection: $o.pdfJPEG) { Text("ZIP").tag(false); Text("JPEG").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout()
                if o.pdfJPEG { HStack { Text("Quality:"); ExportQuality(quality: $o.quality) } }
            case .tiff:
                Picker("Image Compression:", selection: $o.compression) { ForEach(LayerFileOptions.Compression.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 220)
            case .psd: Toggle("Maximize Compatibility", isOn: $o.maximizeCompatibility)
            default: EmptyView()
            }
            if o.kind.holdsTransparency, o.kind != .pdf || !o.pdfJPEG { Toggle("Transparency", isOn: $o.transparency) }
            if o.kind == .png8 || o.kind == .png24 { Toggle("Interlaced", isOn: $o.interlaced) }
        }
    }
}

// MARK: - Artboards to PDF

@MainActor @Observable final class ArtboardsToPDFModel {
    static let key = "ps.artboardsToPDF"
    let run: DialogExport
    var o = BatchMemory.load(key, ArtboardsToPDF())
    var selectedOnly = false
    /// The selected artboards, or those the selected layers are in.
    let selected: [UUID]

    init(_ doc: DocumentModel) {
        run = DialogExport(doc)
        selected = doc.selectedArtboardIDs
    }

    func start(close: @escaping () -> Void) {
        BatchMemory.save(Self.key, o)
        let d = run.doc.document, r = run.doc.renderer, o = o, name = run.name, ids = selectedOnly ? selected : []
        run.start(ids.isEmpty ? d.artboards.count : ids.count, close: close) { folder, progress in
            try DialogExport.deliver(to: folder) { .init(files: try o.run(d, ids: ids, renderer: r, to: $0, name: name, progress: progress)) }
        }
    }
}

struct ArtboardsToPDFDialog: View {
    @Bindable var model: ArtboardsToPDFModel
    let close: () -> Void
    private(set) static weak var current: ArtboardsToPDFModel?

    static func present(_ doc: DocumentModel) {
        let m = ArtboardsToPDFModel(doc)
        if PSDialog.present({ close in ArtboardsToPDFDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        ExportShell(title: "Artboards to PDF", run: model.run, canRun: !model.run.name.isEmpty, close: close, reset: { model.o = ArtboardsToPDF(); model.selectedOnly = false },
                    start: { model.start(close: close) }) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Export Selected Artboards", isOn: $model.selectedOnly).disabled(model.selected.isEmpty)
                    Picker("", selection: $model.o.includeOverlapping) { Text("Include Overlapping Areas").tag(true); Text("Artboard Content Only").tag(false) }.labelsHidden().pickerStyle(.radioGroup)
                    Picker("", selection: $model.o.multiPage) { Text("Multi-Page Document").tag(true); Text("Document Per Artboard").tag(false) }.labelsHidden().pickerStyle(.radioGroup).padding(.top, 4)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Include Background", isOn: $model.o.includeBackground)
                    Toggle("Reverse Page Order", isOn: $model.o.reverseOrder).disabled(!model.o.multiPage)
                    Toggle("Include ICC Profile", isOn: $model.o.includeICC)
                }
            }
            HStack {
                Picker("Encoding:", selection: $model.o.jpeg) { Text("ZIP").tag(false); Text("JPEG").tag(true) }.pickerStyle(.radioGroup).horizontalRadioGroupLayout()
                if model.o.jpeg { ExportQuality(quality: $model.o.quality) }
            }
            Toggle("Include Artboard Name", isOn: $model.o.includeNames)
            if model.o.includeNames {
                HStack {
                    Text("Size:")
                    TextField("", value: $model.o.nameSize, format: .number).labelsHidden().multilineTextAlignment(.trailing).frame(width: 46)
                    Text("pt").foregroundStyle(.secondary)
                    ColorPicker("Color:", selection: color($model.o.nameColor), supportsOpacity: false)
                    ColorPicker("Canvas Extension Color:", selection: color($model.o.paper), supportsOpacity: false)
                }
                .padding(.leading, 20)
            }
        }
    }

    private func color(_ c: Binding<RGB>) -> Binding<Color> {
        Binding(get: { Color(.sRGB, red: c.wrappedValue.r, green: c.wrappedValue.g, blue: c.wrappedValue.b) }, set: { n in
            if let x = NSColor(n).usingColorSpace(.sRGB) { c.wrappedValue = RGB(x.redComponent, x.greenComponent, x.blueComponent) }
        })
    }
}

// MARK: - Paths to Illustrator

@MainActor @Observable final class PathsToIllustratorModel {
    let run: DialogExport
    var choice: PathsToIllustrator.Choice
    init(_ doc: DocumentModel) {
        run = DialogExport(doc)
        choice = PathsToIllustrator.choices(doc.document).first?.choice ?? .bounds
        if let id = doc.activePathID { choice = .saved(id) }
    }

    func start(close: @escaping () -> Void) {
        let d = run.doc.document, x = PathsToIllustrator(choice), name = ArtboardOps.fileName(run.name)
        run.start(1, close: close) { folder, _ in
            try DialogExport.deliver(to: folder) { let u = $0.appendingPathComponent(name + ".ai"); try x.write(d, to: u); return .init(files: [u]) }
        }
    }
}

struct PathsToIllustratorDialog: View {
    @Bindable var model: PathsToIllustratorModel
    let close: () -> Void
    private(set) static weak var current: PathsToIllustratorModel?

    static func present(_ doc: DocumentModel) {
        let m = PathsToIllustratorModel(doc)
        if PSDialog.present({ close in PathsToIllustratorDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        ExportShell(title: "Export Paths to File", run: model.run, ok: "OK", canRun: !model.run.name.isEmpty, close: close, reset: {}, start: { model.start(close: close) }) {
            Picker("Paths:", selection: $model.choice) { ForEach(PathsToIllustrator.choices(model.run.doc.document), id: \.choice) { Text($0.title).tag($0.choice) } }.frame(width: 300)
            Text("An .ai file as big as the document prints, that Illustrator and programs that read PDF open. Each path has a thin black line, so that it can be seen.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Color Lookup Tables

@MainActor @Observable final class LookupTablesModel {
    static let key = "ps.lookupTables"
    let run: DialogExport
    var o = BatchMemory.load(key, ColorLUTExport())
    init(_ doc: DocumentModel) { run = DialogExport(doc); o.description = doc.title }

    var problem: String? {
        ColorLUTExport.problem(run.doc.document) ?? (ColorLUTExport.gridRange.contains(o.gridPoints) ? nil : "Grid points: 2 to 256.") ?? (o.formats.isEmpty ? "Choose at least one format." : nil)
    }

    func start(close: @escaping () -> Void) {
        BatchMemory.save(Self.key, o)
        let d = run.doc.document, r = run.doc.renderer, o = o, name = run.name
        run.start(o.formats.count, close: close) { folder, progress in
            try DialogExport.deliver(to: folder) { let m = try o.run(d, renderer: r, to: $0, name: name, progress: progress)
                return .init(files: m.files, notes: m.notes)
            }
        }
    }
}

struct LookupTablesDialog: View {
    @Bindable var model: LookupTablesModel
    let close: () -> Void
    private(set) static weak var current: LookupTablesModel?

    static func present(_ doc: DocumentModel) {
        let m = LookupTablesModel(doc)
        if PSDialog.present({ close in LookupTablesDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        ExportShell(title: "Export Color Lookup Tables", run: model.run, ok: "OK", canRun: model.problem == nil && !model.run.name.isEmpty, close: close,
                    reset: { model.o = ColorLUTExport(); model.o.description = model.run.doc.title }, start: { model.start(close: close) }) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { Text("Description:").gridColumnAlignment(.trailing); TextField("", text: $model.o.description).labelsHidden().frame(width: 300) }
                GridRow { Text("Copyright:"); TextField("", text: $model.o.copyright, prompt: Text("Copyright")).labelsHidden().frame(width: 300) }
            }
            Toggle("Use File Extension Lower Case", isOn: $model.o.lowercaseExtension)
            GroupBox("Quality") {
                HStack {
                    Picker("", selection: Binding(get: { ColorLUTExport.Quality(rawValue: model.o.gridPoints) }, set: { if let q = $0 { model.o.gridPoints = q.rawValue } })) {
                        ForEach(ColorLUTExport.Quality.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        if ColorLUTExport.Quality(rawValue: model.o.gridPoints) == nil { Text("Custom").tag(ColorLUTExport.Quality?.none) }
                    }
                    .labelsHidden().frame(width: 120)
                    Text("Grid Points:").padding(.leading, 12)
                    TextField("", value: $model.o.gridPoints, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 50)
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Formats") {
                HStack(spacing: 18) {
                    ForEach(ColorLUTExport.Format.allCases, id: \.self) { f in
                        Toggle(f.label, isOn: Binding(get: { model.o.formats.contains(f) }, set: { if $0 { model.o.formats.insert(f) } else { model.o.formats.remove(f) } }))
                    }
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(model.problem ?? "What the visible adjustment layers do to every colour. Masks and layers with pictures aren't part of it.")
                .font(.caption).foregroundStyle(model.problem == nil ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Zoomify

@MainActor @Observable final class ZoomifyModel {
    struct Options: Codable { var export = ZoomifyExport(), open = true }
    static let key = "ps.zoomify"
    let run: DialogExport
    var o = BatchMemory.load(key, Options())
    init(_ doc: DocumentModel) { run = DialogExport(doc) }

    func start(close: @escaping () -> Void) {
        BatchMemory.save(Self.key, o)
        let d = run.doc.document, r = run.doc.renderer, x = o.export, name = run.name
        let tiles = ZoomifyExport.count(d.canvas), open = o.open && !DocumentFileState.isHarness
        run.start(tiles, close: close, then: { m in if open, let page = m.files.first { NSWorkspace.shared.open(page) } }) { folder, progress in
            let m = try x.run(d, renderer: r, to: folder, name: name) { n, _ in progress(n) }
            return .init(files: [m.page, m.folder], say: "“\(m.page.lastPathComponent)” and \(m.tiles) tiles written to “\(folder.lastPathComponent)”.")
        }
    }
}

struct ZoomifyDialog: View {
    @Bindable var model: ZoomifyModel
    let close: () -> Void
    private(set) static weak var current: ZoomifyModel?

    static func present(_ doc: DocumentModel) {
        let m = ZoomifyModel(doc)
        if PSDialog.present({ close in ZoomifyDialog(model: m, close: close) }) { current = m }
    }

    private var tooSmall: Bool { model.o.export.problem() != nil }

    var body: some View {
        ExportShell(title: "Zoomify Export", run: model.run, nameLabel: "Base Name:", ok: "OK", canRun: !tooSmall && !model.run.name.isEmpty, close: close,
                    reset: { model.o = .init() }, start: { model.start(close: close) }) {
            HStack {
                Picker("Background:", selection: $model.o.export.background) { ForEach(ZoomifyExport.Background.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 190)
                Toggle("Navigator", isOn: $model.o.export.navigator).padding(.leading, 10)
            }
            GroupBox("Image Tile Options") { HStack { Text("Quality:"); ExportQuality(quality: $model.o.export.quality) }.padding(4).frame(maxWidth: .infinity, alignment: .leading) }
            GroupBox("Browser Options") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Width:"); TextField("", value: $model.o.export.width, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 60)
                        Text("Height:"); TextField("", value: $model.o.export.height, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 60)
                        Text("px").foregroundStyle(.secondary)
                    }
                    Toggle("Open In Web Browser", isOn: $model.o.open)
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(model.o.export.problem() ?? "\(ZoomifyExport.count(model.run.doc.document.canvas)) tiles and a page that shows them. An earlier export with this name is replaced.")
                .font(.caption).foregroundStyle(tooSmall ? Color.orange : .secondary)
        }
    }
}

// MARK: - Package

@MainActor @Observable final class PackageModel {
    let run: DialogExport
    let links: Int, missing: Int, fonts: [String]
    init(_ doc: DocumentModel) {
        run = DialogExport(doc)
        let s = doc.document.allLayers.compactMap { l -> LinkedAssets.State? in if case .image(let i) = l.content, i.linkedPath != nil { return LinkedAssets.state(i, package: doc.package) }; return nil }
        links = s.count; missing = s.filter { $0 == .missing }.count
        fonts = DocumentFonts.missing(in: doc.document).map(\.font)
    }

    func start(close: @escaping () -> Void) {
        TypeEditor.shared.commit()
        let d = run.doc.document, p = run.doc.package, r = run.doc.renderer, name = run.name
        run.start(max(links, 1), close: close) { folder, progress in
            let m = try DocumentPackaging.run(d, package: p, preview: DocumentSession.previewImage(d, renderer: r), name: name, to: folder, progress: progress)
            var notes = m.missing.map { "Missing: \(($0 as NSString).abbreviatingWithTildeInPath)" }
            if !m.missingFonts.isEmpty { notes.append("Fonts that aren't on this Mac: \(m.missingFonts.joined(separator: ", ")).") }
            return .init(files: [m.document, m.report] + m.linked, notes: notes, say: "“\(m.folder.lastPathComponent)” is in “\(folder.lastPathComponent)”.")
        }
    }
}

struct PackageDialog: View {
    @Bindable var model: PackageModel
    let close: () -> Void
    private(set) static weak var current: PackageModel?

    static func present(_ doc: DocumentModel) {
        let m = PackageModel(doc)
        if PSDialog.present({ close in PackageDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        ExportShell(title: "Package", run: model.run, ok: "Package", canRun: !model.run.name.isEmpty, close: close, reset: {}, start: { model.start(close: close) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text("A folder with a copy of the document, \(model.links == 0 ? "" : "copies of the files it links to, ")and a report. The originals stay as they are.")
                Text(model.links == 0 ? "No linked files." : "\(model.links) linked layer\(model.links == 1 ? "" : "s")\(model.missing > 0 ? ", \(model.missing) with its file missing" : "").")
                if !model.fonts.isEmpty { Text("Fonts that aren't on this Mac: \(model.fonts.joined(separator: ", ")).") }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
