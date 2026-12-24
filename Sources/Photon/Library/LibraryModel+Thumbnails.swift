import AppKit
import PhotonCore

/// The thumbnails of edited photos, as Develop shows them (`DevelopedThumbnail`), for the Grid, the
/// filmstrip, and what stands in for a photo while it loads (Navigator, Compare, Survey).
///
/// Nothing is queued up: when there's room for another, the first cell on screen that shows an old
/// picture (or the file's own) is drawn next, then the ones a screenful ahead. So what's scrolled away
/// is never started, and one already going stops before its next slow part. Pictures are kept on
/// disk (`ThumbnailCache`); the ones a folder's photos had last time are there with their edited badges.
@MainActor final class DevelopedThumbnails {
    private weak var model: LibraryModel?
    /// Photos whose settings changed since their picture was drawn (or that never had one).
    private var stale: Set<URL> = []
    /// Bumped for each change of a photo's settings, so a picture drawn from older ones isn't taken for the newest.
    private var changes: [URL: Int] = [:]
    /// Under which key each picture is on disk.
    private var keys: [URL: String] = [:]
    /// The photo couldn't be drawn with the settings it has (its file can't be read): not tried again until they change.
    private var failed: Set<URL> = []
    private var running: [URL: Job] = [:]
    private var done: [(id: URL, job: Job, image: CGImage?, key: String?)] = []
    private var pumpAt: Date?
    private var generation = 0
    /// The harness's counts: drawn, found on disk, stopped because they went off screen.
    private(set) var perf = (drawn: 0, fromDisk: 0, stopped: 0)

    /// Own threads, few: drawing waits for the GPU, and must never hold up the workers the rest of the
    /// app runs on. RAWs one at a time: each decodes whole, half a GB.
    nonisolated private static let light = 3
    nonisolated private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = light
        // Core Image hands out decoded RAWs through queues the whole app shares: the window's own drawing
        // can wait for a thumbnail's RAW there. So it mustn't be at a priority where a busy Mac leaves it
        // waiting (measured: the main thread held for up to 72 s with other programs compiling).
        q.qualityOfService = .userInitiated
        return q
    }()

    private final class Job: @unchecked Sendable {
        let isRAW: Bool, change: Int
        private let lock = NSLock()
        private var stop = false
        var stopped: Bool { lock.withLock { stop } }
        func cancel() { lock.withLock { stop = true } }
        init(isRAW: Bool, change: Int) { self.isRAW = isRAW; self.change = change }
    }

    init(_ model: LibraryModel) { self.model = model }

    /// Another folder: everything of the last one goes.
    func reset() {
        generation += 1
        for j in running.values { j.cancel() }
        running = [:]; stale = []; changes = [:]; keys = [:]; failed = []; done = []
        model?.setDeveloped([:])
    }

    func forget(_ id: URL) {
        running[id]?.cancel()
        stale.remove(id); keys[id] = nil; failed.remove(id)
        changes[id, default: 0] += 1
        if model?.developed[id] != nil { model?.updateDeveloped([id: nil]) }
    }

    /// A photo's settings changed (an edit, a paste, a sync, an undo, photon-cli): its picture follows a moment later.
    func settingsChanged(_ id: URL, edited: Bool) {
        changes[id, default: 0] += 1
        failed.remove(id)
        if edited {
            stale.insert(id)
            // a slider being dragged: once it rests
            schedule(after: 0.12)
        } else {
            forget(id)              // the file's own again, at once
        }
    }

    /// Pictures found on disk while the folder's edits were read, and which edited photos had none.
    func found(_ list: [(id: URL, image: CGImage, key: String)]) {
        var new: [URL: NSImage?] = [:]
        for f in list where changes[f.id] == nil {
            new[f.id] = Self.image(f.image)
            keys[f.id] = f.key
            stale.remove(f.id)
        }
        perf.fromDisk += new.count
        if !new.isEmpty { model?.updateDeveloped(new) }
        schedule(after: 0)
    }

    /// The version made from another starts with its picture.
    func copied(from source: URL, to copy: URL) {
        guard let model, let img = model.developed[source] else { return }
        model.updateDeveloped([copy: img])
        stale.insert(copy)
        schedule(after: 0.1)
    }

    /// Cells came on screen, or a gesture ended: look for something to draw.
    func schedule(after delay: Double) {
        let at = Date().addingTimeInterval(delay)
        // (an earlier look is already on its way, unless a change asks for rest first)
        if let p = pumpAt, p <= at, p > Date().addingTimeInterval(-1) { return }
        pumpAt = at
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.pump() }
        }
    }

    private func needs(_ item: PhotoItem) -> Bool {
        guard let model, !failed.contains(item.id), model.isEdited(item.id) else { return false }
        return model.developed[item.id] == nil || stale.contains(item.id)
    }

    private func pump() {
        pumpAt = nil
        guard let model else { return }
        deliver()
        let (shown, ahead) = LibraryCollection.photosOnScreen()
        // off screen by now: stops before its next slow part
        let wanted = Set(shown.map(\.id)).union(ahead.map(\.id))
        for (id, j) in running where !wanted.contains(id) { j.cancel() }
        // another RAW isn't started while the window draws one: a photo loading, a slider moving
        var rawBusy = running.values.contains(where: \.isRAW) || model.loadingSource || model.isChanging
        var waiting = false
        for item in shown + ahead {
            guard running.count < Self.light else { break }
            guard running[item.id] == nil, needs(item) else { continue }
            if model.isChanging, item.id == model.currentID { continue }       // once the drag ends
            if item.id == model.currentID, startFromPreview(item) { continue }
            if item.isRAW { if rawBusy { waiting = true; continue }; rawBusy = true }
            start(item)
        }
        if waiting, running.isEmpty { schedule(after: 0.2) }                  // (a job's end looks again by itself)
    }

    /// The photo being edited: from Develop's preview of it, in the context that has it decoded. False
    /// when it isn't loaded.
    private func startFromPreview(_ item: PhotoItem) -> Bool {
        guard let model, !item.isVideo, let src = model.source, src.url == item.master, !model.loadingSource else { return false }
        let e = model.settings(for: item.id)
        guard !e.transform.upright.isPending else { return true }              // comes back when it's worked out
        let job = Job(isRAW: false, change: changes[item.id] ?? 0)
        running[item.id] = job
        // (described here, as the source is the main thread's; drawn off it)
        let picture = Picture(image: Pipeline.render(src, e, maxDimension: LibraryModel.proxyEdge), context: model.previewContext)
        let id = item.id, master = item.master, generation = generation
        Self.queue.addOperation { [weak self] in
            var image: CGImage?, key: String?
            autoreleasepool {
                key = DevelopedThumbnail.key(master, e)
                if let cg = DevelopedThumbnail.draw(picture.image, context: picture.context) { image = key.map { ThumbnailCache.shared.store(cg, $0) } ?? cg }
            }
            let box = Box(image: image, key: key, stored: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(id, job, box, generation) } }
        }
        return true
    }

    private struct Picture: @unchecked Sendable { let image: CIImage, context: CIContext }

    private func finished(_ id: URL, _ job: Job, _ box: Box, _ generation: Int) {
        guard self.generation == generation else { return }
        if box.image == nil { perf.stopped += job.stopped ? 1 : 0 } else if box.stored { perf.fromDisk += 1 } else { perf.drawn += 1 }
        done.append((id, job, box.image, box.key))
        if running[id] === job { running[id] = nil }
        // the next one starts now; the pictures go up together with others finished by then
        schedule(after: 0.03)
    }

    private func start(_ item: PhotoItem) {
        guard let model else { return }
        let job = Job(isRAW: item.isRAW, change: changes[item.id] ?? 0)
        running[item.id] = job
        let known = model.settingsIfRead(item.id)
        let id = item.id, master = item.master, generation = generation
        Self.queue.addOperation { [weak self] in
            var image: CGImage?, key: String?, stored = false
            autoreleasepool {
                guard !job.stopped else { return }
                let e = known ?? Sidecar.peekOrXMP(for: id) ?? EditSettings()
                key = DevelopedThumbnail.key(master, e)
                if let key, let hit = ThumbnailCache.shared.image(key) { image = hit; stored = true; return }
                if let drawn = DevelopedThumbnail.render(master, isRAW: job.isRAW, e, cancelled: { job.stopped }), let key {
                    image = ThumbnailCache.shared.store(drawn, key)
                }
            }
            let box = Box(image: image, key: key, stored: stored)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(id, job, box, generation) } }
        }
    }

    private final class Box: @unchecked Sendable {
        let image: CGImage?, key: String?, stored: Bool
        init(image: CGImage?, key: String?, stored: Bool) { self.image = image; self.key = key; self.stored = stored }
    }

    private func deliver() {
        guard !done.isEmpty, let model else { return }
        var new: [URL: NSImage?] = [:]
        for d in done where model.isEdited(d.id) {
            guard let image = d.image else {
                if !d.job.stopped, (changes[d.id] ?? 0) == d.job.change { failed.insert(d.id) }
                continue
            }
            new[d.id] = Self.image(image)
            keys[d.id] = d.key
            if (changes[d.id] ?? 0) == d.job.change { stale.remove(d.id) }      // else it changed meanwhile: drawn again
        }
        done = []
        if !new.isEmpty { model.updateDeveloped(new) }
    }

    /// Lets go of the decoded pixels of pictures not looked at for a while: each is read from disk again
    /// (undecoded until it's drawn).
    func relax(_ ids: [URL]) {
        guard let model else { return }
        let list = ids.compactMap { id in model.developed[id] != nil ? keys[id].map { (id, $0) } : nil }
        guard !list.isEmpty else { return }
        let generation = generation
        Self.queue.addOperation { [weak self] in
            let read = list.map { ($0.0, Box(image: ThumbnailCache.shared.image($0.1), key: $0.1, stored: true)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation, let model = self.model else { return }
                    var new: [URL: NSImage?] = [:]
                    // (gone from the disk: the file's own shows until the cell is on screen again)
                    for (id, b) in read where self.keys[id] == b.key { new[id] = b.image.map(Self.image) }
                    model.updateDeveloped(new)
                }
            }
        }
    }

    private static func image(_ cg: CGImage) -> NSImage { NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }

    /// Nothing left to draw for what's on screen (the harness waits for it).
    var isIdle: Bool {
        running.isEmpty && done.isEmpty && !LibraryCollection.photosOnScreen().shown.contains(where: needs)
    }
}

extension LibraryModel {
    /// The photo's thumbnail: as developed when it has edits (the file's own until that's drawn).
    func thumbnail(_ id: URL) -> NSImage? { developed[id] ?? thumbnails[id] }
}

extension LibraryCollection {
    /// The Grid and filmstrip on screen.
    @MainActor static let live = NSHashTable<Coordinator>.weakObjects()

    /// The photos whose cells are on screen, in the Grid and the filmstrip, and those a screenful after them.
    @MainActor static func photosOnScreen() -> (shown: [PhotoItem], ahead: [PhotoItem]) {
        var shown: [PhotoItem] = [], ahead: [PhotoItem] = [], seen = Set<URL>()
        for c in live.allObjects.sorted(by: { $0.place == .grid && $1.place != .grid }) {
            let (a, b) = c.photosOnScreen()
            for p in a where seen.insert(p.id).inserted { shown.append(p) }
            ahead += b
        }
        return (shown, ahead.filter { seen.insert($0.id).inserted })
    }
}

extension LibraryCollection.Coordinator {
    func photosOnScreen() -> (shown: [PhotoItem], ahead: [PhotoItem]) {
        guard let cv = collectionView, let layout, cv.window != nil, !cv.isHiddenOrHasHiddenAncestor else { return ([], []) }
        let r = cv.visibleRect
        guard r.width > 1, r.height > 1 else { return ([], []) }
        func photos(_ range: Range<Int>) -> [PhotoItem] {
            range.clamped(to: 0..<entries.count).compactMap { if case .photo(let p) = entries[$0] { return p }; return nil }
        }
        let on = layout.indices(in: r)
        return (photos(on), photos(on.upperBound..<max(on.upperBound, on.upperBound + on.count)))
    }
}
