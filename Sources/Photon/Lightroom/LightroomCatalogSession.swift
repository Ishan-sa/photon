import AppKit
import Observation
import PhotonCore

/// File ▸ Import from Lightroom Catalog…: finds the catalogs, reads one from a private copy, tries the import out to
/// say what would come over, then does it. The work is PhotonCore's `LightroomImporter`, as in
/// `photon-cli lightroom-catalog`.
@MainActor @Observable
final class LightroomCatalogSession: Identifiable {
    enum Stage { case empty, reading, ready, importing, done }

    /// Told to stop from the window, asked from the import's own thread.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool { lock.withLock { on } }
        func set() { lock.withLock { on = true } }
    }

    private(set) var found: [LightroomCatalogFinder.Found] = []
    private(set) var stage = Stage.empty
    private(set) var catalog: LightroomCatalog?
    private(set) var url: URL?
    /// What an import would do with everything on; nil while it's being worked out.
    private(set) var plan: LightroomImportReport?
    private(set) var report: LightroomImportReport?
    private(set) var progress = (done: 0, total: 0)
    private(set) var stopping = false
    var problem: String?
    var options = LightroomImportOptions()
    @ObservationIgnored private var stop = Stop()

    init(find: Bool = true) {
        guard find else { return }
        found = LightroomCatalogFinder.find()
        // (one in a place macOS asks about first is read when it's chosen)
        let open = found.filter(\.isChecked)
        if let f = open.first(where: \.isLast) ?? open.first { read(f.url) }
    }

    var busy: Bool { stage == .reading || stage == .importing }
    /// Beside the photos (what `writeSidecars` allows) or in the library, something is to come over.
    var canImport: Bool { stage == .ready && plan != nil }

    // MARK: Reading

    func read(_ u: URL) {
        stop.set()
        let stop = Stop()
        self.stop = stop
        url = u; catalog = nil; plan = nil; report = nil; problem = nil; stage = .reading
        options.moved = [:]
        Task.detached(priority: .userInitiated) {
            let r = Result { try LightroomCatalog(u, isCancelled: { stop.isOn }) }
            await MainActor.run {
                guard self.stop === stop else { return }
                switch r {
                case .success(let c): self.catalog = c; self.stage = .ready; self.tryOut()
                case .failure(let e): self.problem = e.localizedDescription; self.stage = .empty
                }
            }
        }
    }

    /// Works out what would come over, sidecars included, so that the window can say how many before anyone agrees to them.
    func tryOut() {
        guard let catalog, stage == .ready else { return }
        stop.set()
        let stop = Stop()
        self.stop = stop
        plan = nil; progress = (0, 0)
        var o = options
        o.writeSidecars = true
        Task.detached(priority: .userInitiated) {
            let r = Result { try LightroomImporter(catalog, options: o).run(dryRun: true, progress: self.telling(stop), isCancelled: { stop.isOn }) }
            await MainActor.run {
                guard self.stop === stop else { return }
                switch r {
                case .success(let p): self.plan = p
                case .failure(let e): self.problem = e.localizedDescription
                }
            }
        }
    }

    private nonisolated func telling(_ stop: Stop) -> (Int, Int) -> Void {
        { d, t in Task { @MainActor in if self.stop === stop { self.progress = (d, t) } } }
    }

    // MARK: Folders that moved

    /// `folder` of the catalog is at `to` now; others that were beside it are looked for beside the new place.
    func locate(_ folder: LightroomImportReport.Folder, at to: URL) {
        guard let catalog, let root = catalog.roots.first(where: { $0.path == folder.path }) else { return }
        options.moved = catalog.relocating(root, to: to, with: options.moved)
        tryOut()
    }

    func chooseFolder(for folder: LightroomImportReport.Folder) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.prompt = "Choose"
        p.message = "Where is “\((folder.path as NSString).lastPathComponent)” now?"
        if p.runModal() == .OK, let u = p.url { locate(folder, at: u) }
    }

    func chooseCatalog() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.prompt = "Choose"
        p.message = "Choose a Lightroom Classic catalog (.lrcat)"
        p.directoryURL = url?.deletingLastPathComponent()
        guard p.runModal() == .OK, let u = p.url else { return }
        guard u.pathExtension.lowercased() == "lrcat" else { problem = "“\(u.lastPathComponent)” isn't a Lightroom Classic catalog."; return }
        read(u)
    }

    // MARK: Importing

    func run(into model: LibraryModel) {
        guard canImport, let catalog else { return }
        model.flushSaves()                      // an edit not saved yet counts as Photon's
        stop.set()
        let stop = Stop(), o = options
        self.stop = stop
        stage = .importing; stopping = false; progress = (0, 0); problem = nil
        Task.detached(priority: .userInitiated) {
            let r = Result { try LightroomImporter(catalog, options: o).run(progress: self.telling(stop), isCancelled: { stop.isOn }) }
            await MainActor.run {
                model.collections.reload()
                model.keywords.reload()
                // (the open folders' sidecars are watched: edits and copies show by themselves)
                model.reloadLibraryMetadata()
                model.collections.refresh(model)
                model.publish.refresh(model)
                switch r {
                case .success(let p): self.report = p; self.stage = .done
                case .failure(let e): self.problem = e.localizedDescription; self.stage = .ready
                }
            }
        }
    }

    /// Cancel: a running import stops after the photo it's on and says what it did; anything else closes the window.
    func cancel(_ model: LibraryModel) {
        stop.set()
        if stage == .importing { stopping = true } else { model.lightroomCatalog = nil }
    }
}
