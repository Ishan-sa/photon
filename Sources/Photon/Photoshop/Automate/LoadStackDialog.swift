import AppKit
import PhotonCore
import SwiftUI

/// The Source Files list of Load Files into Stack and Photomerge: files, folders' files and open documents.
@MainActor @Observable final class StackFiles {
    enum Use: String, CaseIterable { case files = "Files", folder = "Folder" }
    struct Entry: Identifiable { let id = UUID(); var source: LoadStack.Source }
    var use = Use.files
    var entries: [Entry] = []
    var picked: Set<UUID> = []
    private(set) var looking = false

    var sources: [LoadStack.Source] { entries.map(\.source) }

    /// Files, or a folder's files, at the end of the list; none twice.
    func add(_ urls: [URL]) {
        looking = true
        Task {
            let found = await Task.detached(priority: .userInitiated) { LoadStack.sources(urls) }.value
            let had = Set(entries.map(\.source.url.standardizedFileURL))
            entries += found.filter { !had.contains($0.standardizedFileURL) }.map { Entry(source: .init($0)) }
            looking = false
        }
    }

    func addOpen() {
        let had = Set(entries.map(\.source.url.standardizedFileURL))
        entries += DocumentSession.shared.documents.filter { !had.contains($0.package.directory.standardizedFileURL) }.map { Entry(source: .init($0.document, in: $0.package, name: $0.title)) }
    }

    func remove() { entries.removeAll { picked.contains($0.id) }; picked = [] }

    func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = use == .folder
        p.canChooseFiles = use == .files
        p.allowsMultipleSelection = use == .files
        if use == .files { p.allowedContentTypes = [.image, .rawImage, DocumentPackage.contentType] }
        p.prompt = "Open"
        if let f = DocumentSession.shared.library?.folder { p.directoryURL = f }
        guard p.runModal() == .OK else { return }
        add(p.urls)
    }
}

struct StackFilesView: View {
    @Bindable var files: StackFiles
    var body: some View {
        GroupBox("Source Files") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Use:", selection: $files.use) { ForEach(StackFiles.Use.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.frame(width: 160)
                HStack(alignment: .top, spacing: 10) {
                    List(files.entries, selection: $files.picked) { e in
                        Text(e.source.name).lineLimit(1).truncationMode(.middle).help(e.source.url.path)
                    }
                    .listStyle(.bordered)
                    .frame(width: 270, height: 170)
                    .onDeleteCommand { files.remove() }
                    VStack(spacing: 8) {
                        Button { files.browse() } label: { Text("Browse…").frame(maxWidth: .infinity) }
                        Button { files.remove() } label: { Text("Remove").frame(maxWidth: .infinity) }.disabled(files.picked.isEmpty)
                        Button { files.addOpen() } label: { Text("Add Open Files").frame(maxWidth: .infinity) }.disabled(DocumentSession.shared.documents.isEmpty)
                    }
                    .frame(width: 130)
                }
                Text(files.looking ? "Looking…" : files.entries.isEmpty ? "No files yet" : "\(files.entries.count) file\(files.entries.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(4)
        }
    }
}

/// Making a document from files off the main thread, and opening it: both dialogs' OK.
@MainActor @Observable final class StackRun {
    /// Files done, while it runs.
    private(set) var done: Int?
    private(set) var total = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ total: Int, named name: String?, failed what: String, close: @escaping () -> Void,
               _ make: @escaping @Sendable (_ package: () throws -> DocumentPackage, _ progress: (Int) -> Bool) throws -> LoadStack.Made) {
        guard done == nil else { return }
        done = 0; self.total = total
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var home: DocumentPackage?
            let result = Result {
                try make({ let p = try DocumentPackage.newUntitled(); home = p; return p }, { n in
                    Task { @MainActor in if self?.done != nil { self?.done = n } }
                    return !Task.isCancelled
                })
            }
            // a new, unnamed package of its own
            if case .failure = result, let home { try? FileManager.default.removeItem(at: home.directory) }
            await MainActor.run {
                self?.done = nil
                close()
                Self.open(result, name, what)
            }
        }
    }

    func stop() { task?.cancel() }

    private static func open(_ r: Result<LoadStack.Made, Error>, _ name: String?, _ what: String) {
        let session = DocumentSession.shared
        switch r {
        case .failure(let e): if !(e is CancellationError) { session.alert = "\(what) \(e.localizedDescription)" }
        case .success(let m):
            let taken = Set(session.documents.map(\.title))
            var n = 1, title = name.map { "\($0)1" } ?? "Untitled-1"
            while taken.contains(title) { n += 1; title = name.map { "\($0)\(n)" } ?? "Untitled-\(n)" }
            let d = session.open(m.document, in: m.package, named: title)
            d.selectedLayerIDs = m.filled.map { [$0] } ?? m.layers.filter { d.document.layer($0)?.visible == true }
            if let s = m.selection { d.selection = s }
            session.activate(d)
            session.showPhotoshopMode()
            var says: [String] = []
            if let w = m.notAligned { says.append(w) }
            if !m.unaligned.isEmpty { says.append("Some images couldn't be aligned with the rest: \(m.unaligned.joined(separator: ", ")).") }
            if !m.failed.isEmpty { says.append("Couldn't be read: " + m.failed.prefix(5).map { "\($0.photo.lastPathComponent) (\($0.why))" }.joined(separator: ", ") + (m.failed.count > 5 ? " and \(m.failed.count - 5) more" : "") + ".") }
            if !says.isEmpty { session.alert = says.joined(separator: "\n") }
        }
    }
}

struct StackRunButtons: View {
    let run: StackRun
    let ready: Bool
    let ok: () -> Void
    let cancel: () -> Void
    let reset: () -> Void
    var body: some View {
        HStack {
            if let d = run.done {
                if d < run.total {
                    ProgressView(value: Double(d), total: Double(max(run.total, 1))).frame(width: 160)
                    Text("\(d + 1) of \(run.total)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small); Text("Putting them together…").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if run.done != nil { Button("Stop") { run.stop() }.keyboardShortcut(.cancelAction) } else { PSCancelButton(cancel: cancel, reset: reset) }
            Button("OK", action: ok).keyboardShortcut(.defaultAction).disabled(run.done != nil || !ready)
        }
    }
}

/// File ▸ Scripts ▸ Load Files into Stack…: Photoshop's Load Layers dialog.
@MainActor @Observable final class LoadStackModel {
    let files = StackFiles(), run = StackRun()
    var align = false
    var smartObject = false
    static var current: LoadStackModel?
    var ready: Bool { !files.entries.isEmpty && !files.looking }

    func start(close: @escaping () -> Void) {
        guard ready else { return }
        let s = files.sources, align = align, smart = smartObject
        run.start(s.count, named: nil, failed: "The files couldn't be loaded.", close: close) { package, progress in
            try LoadStack.make(s, align: align, smartObject: smart, package: package, progress: progress)
        }
    }
}

struct LoadStackDialog: View {
    @Bindable var model: LoadStackModel
    let close: () -> Void

    static func present() {
        let m = LoadStackModel()
        if PSDialog.present({ close in LoadStackDialog(model: m) { LoadStackModel.current = nil; close() } }) { LoadStackModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Load Layers").font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose two or more files to load into an image stack.").font(.caption).foregroundStyle(.secondary)
                StackFilesView(files: model.files)
                Toggle("Attempt to Automatically Align Source Images", isOn: $model.align)
                Toggle("Create Smart Object after Loading Layers", isOn: $model.smartObject)
            }
            .disabled(model.run.done != nil)
            StackRunButtons(run: model.run, ready: model.ready, ok: { model.start(close: close) }, cancel: close,
                            reset: { model.files.entries = []; model.align = false; model.smartObject = false })
        }
    }
}
