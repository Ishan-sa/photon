import AppKit
import Observation
import PhotonCore

/// File ▸ Sync Through a Folder…: the edits of the same photos on several Macs, through a folder they all reach.
/// `FolderSync` does the work, always off the main thread; this decides when, and hands it the open photos.
@MainActor @Observable final class FolderSyncController {
    static let shared = FolderSyncController()

    var showing = false
    private(set) var settings = FolderSyncSettings()
    private(set) var status = FolderSyncStatus()
    private(set) var syncing = false
    /// What's being done now, in words.
    private(set) var progress = ""
    private(set) var conflicts: [FolderSyncConflict] = []
    private(set) var earlier: [FolderSyncEarlier] = []
    /// Why the last thing asked for couldn't be done.
    var trouble: String?

    @ObservationIgnored weak var model: LibraryModel?
    /// Changed by the check run only.
    @ObservationIgnored var makeEnvironment: () -> FolderSyncEnvironment = { FolderSyncEnvironment() }
    /// Everything that reads or writes sync's files goes here, one after another.
    @ObservationIgnored private let queue = DispatchQueue(label: "com.ishansachdeva.photon.folder-sync", qos: .utility)
    @ObservationIgnored private var claim: FolderSync.AppClaim?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watched = Set<URL>()
    @ObservationIgnored private var parts: [URL] = []
    /// When the next sync is due (nil: none planned).
    @ObservationIgnored private var due: Date?
    @ObservationIgnored private(set) var runs = 0
    /// The longest the main thread was held for one photo, in seconds.
    @ObservationIgnored let host = FolderSyncAppHost()

    /// Seconds after a change here or in the folder, so a burst of saves is one sync.
    @ObservationIgnored var settle = 3.0
    /// Seconds between looks when nothing says that something changed (a NAS doesn't).
    @ObservationIgnored var every = 60.0
    /// The same, longer when a look takes long (a very large library), so it's never more than a sixtieth of the time.
    @ObservationIgnored private var pause = 60.0

    private func sync() -> FolderSync {
        var e = makeEnvironment()
        if let m = model, m.isolatedPhoto == nil { e.folders += m.folders }
        host.model = model
        e.host = host
        e.progress = { words in DispatchQueue.main.async { MainActor.assumeIsolated { FolderSyncController.shared.progress = words } } }
        return FolderSync(e)
    }

    // MARK: Opening

    /// At launch. A check run never syncs by itself.
    func resume(_ m: LibraryModel) {
        model = m
        guard !QuietRun.on else { return }
        read { if self.settings.on { self.start() } }
    }

    func show(_ m: LibraryModel) {
        model = m
        trouble = nil
        read()
        showing = true
    }

    /// Reads how things stand, without syncing.
    private func read(_ done: (() -> Void)? = nil) {
        perform({ s in (s.settings, s.status(), s.conflicts(), s.earlier()) }) { r in
            (self.settings, self.status, self.conflicts, self.earlier) = r
            done?()
        }
    }

    private func perform<T: Sendable>(_ body: @escaping @Sendable (FolderSync) throws -> T, _ done: @escaping @MainActor (T) -> Void) {
        let s = sync()
        queue.async {
            let r = Result { try body(s) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch r {
                    case .success(let v): done(v)
                    case .failure(let e): self.trouble = e.localizedDescription
                    }
                }
            }
        }
    }

    // MARK: What the person asks for

    func turnOn(_ folder: URL) {
        trouble = nil
        perform({ try $0.setUp(folder: folder) }) { self.read { self.start(); self.syncNow() } }
    }
    func setPaused(_ p: Bool) {
        trouble = nil
        perform({ try $0.setPaused(p) }) { self.read { if !p { self.syncNow() } } }
    }
    func stopSyncing() {
        trouble = nil
        perform({ try $0.stop() }) { self.end(); self.read() }
    }
    func setPeople(_ on: Bool) {
        perform({ try $0.setPeople(on) }) { self.read { self.syncNow() } }
    }
    func settle(_ c: FolderSyncConflict, _ choice: FolderSyncConflict.Choice) {
        let id = c.id, mac = choice.id
        trouble = nil
        perform({ try $0.settle(id, mac: mac) }) { self.read { self.syncNow() } }
    }
    func restore(_ e: FolderSyncEarlier) {
        let id = e.id
        trouble = nil
        perform({ s -> URL in
            let u = try s.restore(id)
            return u
        }) { _ in
            self.model?.reloadChangedSidecars(); self.model?.refreshVirtualCopies(); self.model?.reloadLibraryMetadata()
            self.model?.collections.reload(); self.model?.keywords.reload()
            self.read { self.syncNow() }
        }
    }

    func syncNow(_ request: FolderSyncRequest = .init()) {
        guard settings.on, !settings.paused else { return }
        due = nil
        if syncing { due = Date().addingTimeInterval(settle); return }
        syncing = true; progress = ""
        let known = Set(conflicts.map(\.id))
        let s = sync(), listsEarlier = showing
        queue.async {
            let start = Date()
            let r = Result { try s.sync(request) }
            let took = Date().timeIntervalSince(start)
            let after = (s.settings, s.conflicts(), listsEarlier ? s.earlier() : []), parts = FolderSync.partsToWatch(after.0.folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.syncing = false; self.progress = ""; self.runs += 1
                    (self.settings, self.conflicts, self.earlier) = after
                    self.parts = parts
                    self.pause = max(self.every, took * 60)
                    switch r {
                    case .success(let st): self.status = st; self.took(st, known: known)
                    case .failure(let e): self.trouble = e.localizedDescription
                    }
                }
            }
        }
    }

    private func took(_ st: FolderSyncStatus, known: Set<String>) {
        if st.received > 0 { model?.refreshVirtualCopies() }
        // more to read, or something that was in the middle of being changed: soon again
        if st.photosToRead > 0 || host.takeSkipped() { due = min(due ?? .distantFuture, Date().addingTimeInterval(settle)) }
        let new = conflicts.filter { !known.contains($0.id) }
        if let c = new.first, !showing {
            let n = Set(new.map(\.item)).count
            model?.catalog.showToast("\(n == 1 ? "“\(c.item)”" : "\(n) photos or collections") changed on two Macs at once. Both versions are kept: File ▸ Sync Through a Folder…", seconds: 6)
        }
        look()
    }

    // MARK: When

    /// The app looks after the syncing from here on; photon-cli asks it instead of doing it beside it.
    func start() {
        guard loop == nil else { return }
        claim = sync().claimForApp()
        watcher = FolderWatcher { [weak self] in self?.soon() }
        due = Date().addingTimeInterval(settle)
        loop = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.look()
                if self.claim == nil { self.claim = self.sync().claimForApp() }        // another copy of the app was open
                if self.claim != nil, self.sync().takeAsk() { self.due = Date() }
                if self.runs > 0, self.due == nil, Date().timeIntervalSince(last) > self.pause { self.due = Date() }
                if !self.syncing, self.claim != nil, let d = self.due, d <= Date() { last = Date(); self.syncNow() }
            }
        }
    }

    func end() {
        loop?.cancel(); loop = nil
        watcher?.stop(); watcher = nil; watched = []
        claim = nil; due = nil
    }

    private func soon() { if due == nil { due = Date().addingTimeInterval(settle) } }

    /// Watches the open photos' folders, the library's and every Mac's part of the sync folder.
    private func look() {
        guard let watcher, let m = model else { return }
        var f = Set(m.isolatedPhoto == nil ? m.folders : [])
        f.insert(makeEnvironment().library)
        f.formUnion(parts)
        if f != watched { watched = f; watcher.watch(f) }
    }
}

/// Lets sync change a photo's sidecar only while the app has nothing of its own to save for it, and shows the
/// change in the same turn of the main thread, so neither can overwrite the other.
final class FolderSyncAppHost: FolderSyncHost, @unchecked Sendable {
    @MainActor weak var model: LibraryModel?
    @MainActor private var skipped = false
    @MainActor private var names: (revision: Int, byName: [String: [URL]]) = (-1, [:])
    @MainActor private(set) var longest = 0.0

    func take(_ photo: URL, _ change: () throws -> Void) throws -> Bool {
        try withoutActuallyEscaping(change) { change in
            let box = UncheckedBox(change)
            return try DispatchQueue.main.sync { try MainActor.assumeIsolated { try turn(photo, box.value) } }
        }
    }
    private struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

    @MainActor private func turn(_ file: URL, _ change: () throws -> Void) throws -> Bool {
        guard let m = model else { try change(); return true }
        let start = Date()
        defer { longest = max(longest, Date().timeIntervalSince(start)) }
        if file.pathExtension == "json" {
            try change()
            m.collections.reload(); m.keywords.reload()
            return true
        }
        guard let id = open(file, m) else { try change(); return true }
        guard m.isSaved(id) else { skipped = true; return false }
        try change()
        m.tookSynced(id)
        return true
    }

    /// The photo as the window spells it, when it's open.
    @MainActor private func open(_ photo: URL, _ m: LibraryModel) -> URL? {
        if names.revision != m.itemsRevision { names = (m.itemsRevision, Dictionary(grouping: m.items.map(\.id), by: \.lastPathComponent)) }
        guard let l = names.byName[photo.lastPathComponent] else { return nil }
        let key = CollectionLibrary.key(photo)
        return l.first { CollectionLibrary.key($0) == key }
    }

    @MainActor func takeSkipped() -> Bool { defer { skipped = false }; return skipped }
}
