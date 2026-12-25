import AppKit
import PhotonCore
import SwiftUI

/// The files a batch dialog works on (Image Processor, Statistics, PDF Presentation, Lens Correction):
/// chosen files, folders opened up, and documents that are open.
@MainActor @Observable final class BatchFiles {
    struct Item: Identifiable {
        let id = UUID()
        let source: ContactSheet.Source
    }

    private(set) var items: [Item] = []
    var picked: Set<UUID> = []
    private(set) var looking = false
    @ObservationIgnored private var search: Task<Void, Never>?

    var sources: [ContactSheet.Source] { items.map(\.source) }

    /// Adds files and what's in folders, found off the main thread. `replacing`: instead of what's there.
    func add(_ urls: [URL], subfolders: Bool = false, replacing: Bool = false) {
        search?.cancel()
        looking = true
        search = Task {
            let f = await Task.detached(priority: .userInitiated) { SourceFiles.list(urls, subfolders: subfolders) }.value
            guard !Task.isCancelled else { return }
            if replacing { items = [] }
            items += f.map { Item(source: ContactSheet.Source($0)) }
            looking = false
        }
    }

    static var open: [ContactSheet.Source] {
        DocumentSession.shared.documents.map { ContactSheet.Source($0.document, in: $0.package, name: $0.title) }
    }

    /// Add Open Files; the ones already in the list aren't added again.
    func addOpen() {
        let there = Set(items.map { $0.source.url.standardizedFileURL })
        items += Self.open.filter { !there.contains($0.url.standardizedFileURL) }.map { Item(source: $0) }
    }

    func remove() { items.removeAll { picked.contains($0.id) }; picked = [] }
    func move(_ from: IndexSet, _ to: Int) { items.move(fromOffsets: from, toOffset: to) }

    /// Browse…: files, or folders with everything in them.
    func browse(folders: Bool, subfolders: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = folders
        p.canChooseFiles = !folders
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if let f = DocumentSession.shared.library?.folder { p.directoryURL = f }
        guard p.runModal() == .OK else { return }
        add(p.urls, subfolders: subfolders)
    }
}

/// A batch at work off the main thread: how far it is, and Stop.
@MainActor @Observable final class BatchWork {
    private(set) var done: Int?
    private(set) var total = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool { done != nil }

    /// `work` is given what tells how many are done and says whether to go on. `then` runs when it's over.
    func start<T: Sendable>(_ count: Int, _ work: @escaping @Sendable (_ progress: @escaping (Int) -> Bool) throws -> T, then: @escaping @MainActor (Result<T, Error>) -> Void) {
        guard !isRunning else { return }
        done = 0; total = count
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let r = Result { try work { n in
                Task { @MainActor [weak self] in if self?.done != nil { self?.done = n } }
                return !Task.isCancelled
            } }
            await MainActor.run { self?.done = nil; then(r) }
        }
    }

    func stop() { task?.cancel() }

    /// "2 files couldn't be read:" and the first few, for the alert when it's over.
    static func say(_ failed: [SourceFailure], _ what: String) -> String? {
        guard !failed.isEmpty else { return nil }
        let n = failed.count
        return "\(n) file\(n == 1 ? "" : "s") couldn't be \(what).\n" + failed.prefix(5).map { "\($0.file.lastPathComponent): \($0.why)" }.joined(separator: "\n") + (n > 5 ? "\nand \(n - 5) more" : "")
    }
}

/// The dialogs' bottom row: progress and Stop while it works, Cancel (Reset with ⌥) and the default button.
struct BatchButtons: View {
    let work: BatchWork
    var ok = "OK"
    let canRun: Bool
    let cancel: () -> Void
    let reset: () -> Void
    let run: () -> Void

    var body: some View {
        HStack {
            if let d = work.done {
                ProgressView(value: Double(min(d, work.total)), total: Double(max(work.total, 1))).frame(width: 200)
                Text("\(min(d + 1, work.total)) of \(work.total)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            if work.isRunning { Button("Stop") { work.stop() }.keyboardShortcut(.cancelAction) } else { PSCancelButton(cancel: cancel, reset: reset) }
            Button(ok, action: run).keyboardShortcut(.defaultAction).disabled(!canRun || work.isRunning)
        }
    }
}

/// The list of source files with its buttons, as Statistics and PDF Presentation have it.
struct BatchFilesList: View {
    @Bindable var files: BatchFiles
    var height: CGFloat = 150
    @State private var folders = false
    @State private var subfolders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Use:", selection: $folders) { Text("Files").tag(false); Text("Folder").tag(true) }.frame(width: 150)
                Toggle("Include Subfolders", isOn: $subfolders).disabled(!folders)
            }
            HStack(alignment: .top) {
                List(selection: $files.picked) {
                    ForEach(files.items) { i in Text(i.source.name).lineLimit(1).truncationMode(.middle) }
                        .onMove { files.move($0, $1) }
                }
                .listStyle(.bordered)
                .frame(width: 290, height: height)
                VStack(alignment: .leading, spacing: 6) {
                    Button("Browse…") { files.browse(folders: folders, subfolders: subfolders) }
                    Button("Remove") { files.remove() }.disabled(files.picked.isEmpty)
                    Button("Add Open Files") { files.addOpen() }.disabled(DocumentSession.shared.documents.isEmpty)
                    Text(files.looking ? "Looking…" : "\(files.items.count) file\(files.items.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// What a batch dialog is set to, kept between uses (not in a harness run).
@MainActor enum BatchMemory {
    static func load<T: Codable>(_ key: String, _ fresh: T) -> T {
        guard !DocumentFileState.isHarness, let d = UserDefaults.standard.data(forKey: key) else { return fresh }
        return (try? JSONDecoder().decode(T.self, from: d)) ?? fresh
    }
    static func save<T: Codable>(_ key: String, _ v: T) {
        if !DocumentFileState.isHarness, let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    }
}
