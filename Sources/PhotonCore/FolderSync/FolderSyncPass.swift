import Foundation

/// What sync remembers between runs only to be quick: lost, everything is looked at again.
struct SyncIndex: Codable, Equatable {
    struct Photo: Codable, Equatable {
        var stamp: String
        var id: String?
        /// A few pieces' fingerprint, when it was looked at as a candidate.
        var quick: String?
        /// How many sidecars it had (its own and its virtual copies').
        var sidecars = 0
        /// When it was taken, when that was asked.
        var taken: Double?
    }
    struct Waiting: Codable, Equatable { var id: String, name: String; var size: Int64; var quick: String; var taken: Double?; var edits = true }
    struct Shard: Codable, Equatable {
        var waiting: [Waiting] = []
        var conflicts: [FolderSyncConflict] = []
        var uncertain: [String] = []
        /// Something in it couldn't be finished: look again next time.
        var retry = false
        /// The notes' stamp when they were last put in the folder, and what was put there.
        var state: String?
        var sent: String?
    }
    var folder = "", people = false
    var photos: [String: Photo] = [:]
    /// Each photo's files as they were when they were last taken in, by its id.
    var sigs: [String: String] = [:]
    /// Each file in the folder as it was when it was last joined.
    var remote: [String: String] = [:]
    var shards: [String: Shard] = [:]
    var library = Shard()
    var libraryStamp: String?
    var macs: [String: FolderSyncStatus.Mac] = [:]
    var held: [String] = []
}

/// The merged values and marks of one part, as kept here.
struct SyncState: Equatable {
    var records: [String: SyncRecord] = [:]
    var shadows: [String: SyncShadow] = [:]

    var json: SyncValue { .object(["records": .object(records.mapValues(\.json)), "shadows": .object(shadows.mapValues(\.json))]) }
    init() {}
    init(_ v: SyncValue) throws {
        guard let r = v["records"]?.object, let s = v["shadows"]?.object else { throw SyncValue.Unreadable() }
        for (k, x) in r { guard let (rec, _) = SyncRecord.read(x) else { throw SyncValue.Unreadable() }; records[k] = rec }
        for (k, x) in s { guard let sh = SyncShadow(x) else { throw SyncValue.Unreadable() }; shadows[k] = sh }
    }
}

extension FolderSync {
    static let libraryKey = "library"

    func stateURL(_ name: String) -> URL { stateFolder.appendingPathComponent(name + ".json") }

    /// One part of the notes. Damaged ones are put aside and made again from the folder and the photos here, which
    /// can bring something deleted back but never loses an edit; a newer Photon's are left alone.
    func loadState(_ name: String) throws -> SyncState {
        let u = stateURL(name)
        guard FileManager.default.fileExists(atPath: u.path) else { return SyncState() }
        do { return try SyncState(SyncFolder.opened(SyncFolder.bytes(u, limit: .max), limit: .max)) } catch {
            if [.newer, .unreadable].contains(error as? SyncFolder.Problem) { throw FolderSyncError.damaged(u.lastPathComponent) }
            try FileManager.default.moveItem(at: u, to: LibraryFile.backupURL(u))
            return SyncState()
        }
    }
    func saveState(_ s: SyncState, _ name: String) throws {
        try FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true)
        try FileHygiene.write(SyncFolder.sealed(s.json), to: stateURL(name))
    }

    /// Syncs once: reads what the other Macs wrote, takes in what changed here, writes what's new to photos
    /// and library, and puts this Mac's knowledge in the folder. Not for the main thread.
    @discardableResult
    public func sync(_ request: FolderSyncRequest = FolderSyncRequest()) throws -> FolderSyncStatus {
        let s = settings
        guard s.on else { throw FolderSyncError.off }
        if s.paused { return status() }
        let done = try SyncLock.hold(home) { () -> FolderSyncStatus in
            var pass = SyncPass(self, s, request)
            let st: FolderSyncStatus
            do { st = try pass.run() } catch where environment.step == nil || error is CocoaError || error is FolderSyncError {
                // a full disk, or a folder that went away or can't be written: what's done stays done, the rest is for next time
                var bad = pass.status
                bad.state = .problem
                bad.message = SyncFolder(root: URL(fileURLWithPath: s.folder)).isThere ? error.localizedDescription : Self.missing(s.folder)
                bad.problems = [bad.message]
                try? save(bad, "status.json")
                return bad
            }
            try save(st, "status.json")
            return st
        }
        guard let done else { throw FolderSyncError.busy }
        return done
    }

    // MARK: Which value shows

    /// Of two values nobody chose between, which one the photo has meanwhile. Develop settings that clash go
    /// together, all from one Mac, so it's a look somebody made.
    static func shown(_ r: SyncRecord, scope: String) -> [String: SyncEntry] {
        var out: [String: SyncEntry] = [:], clash: [(String, SyncRegister)] = [], last: SyncEntry?
        for (k, reg) in r.values where k.hasPrefix(scope) {
            let short = String(k.dropFirst(scope.count))
            if short.hasPrefix("d/"), reg.isConflict {
                clash.append((short, reg))
                for e in reg.entries where last == nil || SyncEntry.before(last!, e) { last = e }
            } else if let e = reg.latest(keep: !short.hasPrefix("d/")) { out[short] = e }
        }
        for (k, reg) in clash { out[k] = reg.entries.filter { $0.mac == last?.mac }.max(by: SyncEntry.before) ?? reg.latest()! }
        return out
    }

    /// Things where both changes can stand, or that nobody would call a clash.
    static func isQuiet(_ key: String) -> Bool {
        ["quick", "stack", "copy"].contains(key) || key.hasPrefix("kw/") || key.hasPrefix("face/") || key.hasPrefix("kept/")
    }

    static func scopes(_ r: SyncRecord) -> [String] {
        var out: Set<String> = [SyncPhoto.master]
        for k in r.values.keys where k.hasPrefix("c") && k.hasSuffix("/copy") {
            let id = String(k.dropFirst().dropLast(5))
            if UUID(uuidString: id)?.uuidString == id { out.insert(SyncPhoto.scope(copy: id)) }
        }
        return out.sorted()
    }
}

struct SyncPass {
    let sync: FolderSync
    let env: FolderSyncEnvironment
    let settings: FolderSyncSettings
    let request: FolderSyncRequest
    let folder: SyncFolder
    var device: FolderSync.Device
    var savedDevice: FolderSync.Device?
    var index: SyncIndex
    let indexLost: Bool
    var status = FolderSyncStatus()
    let now: Double

    struct Local { var url: URL; var stamp: String; var sidecars: [Int: String]; var sig: String }        // copy number (0: its own) → stamp
    var locals: [String: Local] = [:]
    var byID: [String: [String]] = [:]
    var listed = Set<String>()
    var primary: [String: String] = [:]
    var held = Set<String>()
    var inCollections = Set<String>()
    /// Photos whose file isn't the one that was there last time.
    var replaced = Set<String>()
    var personNames = Set<String>()
    var ownFills: Set<String>?
    var problems: [String] = []

    init(_ sync: FolderSync, _ settings: FolderSyncSettings, _ request: FolderSyncRequest) {
        self.sync = sync; env = sync.environment; self.settings = settings; self.request = request
        folder = SyncFolder(root: URL(fileURLWithPath: settings.folder, isDirectory: true), isPlaceholder: env.isPlaceholder)
        device = sync.device()
        savedDevice = sync.load(FolderSync.Device.self, "device.json")
        let i = sync.load(SyncIndex.self, "index.json")
        indexLost = i == nil
        index = i ?? SyncIndex()
        now = env.now().timeIntervalSince1970
    }

    func step(_ s: String) throws { try env.step?(s) }
    mutating func problem(_ s: String) { if !problems.contains(s), problems.count < 200 { problems.append(s) } }
    func macName(_ id: String) -> String { id == device.id ? env.macName : index.macs[id]?.name ?? "another Mac" }

    mutating func next() -> SyncEntry {
        device.n += 1
        return SyncEntry(mac: device.id, n: device.n, at: now, value: nil)
    }
    /// The number given last is kept before anything that uses it, so none is ever given twice.
    mutating func keepNumbers() throws {
        guard savedDevice != device else { return }
        try step("numbers")
        try sync.save(device, "device.json")
        savedDevice = device
    }

    // MARK: The run

    mutating func run() throws -> FolderSyncStatus {
        status.folder = settings.folder
        status.lastSync = sync.load(FolderSyncStatus.self, "status.json")?.lastSync
        guard folder.isThere else {
            status.state = .waiting; status.message = FolderSync.missing(settings.folder)
            return status
        }
        if index.folder != settings.folder { index.remote = [:]; for k in index.shards.keys { index.shards[k]!.sent = nil }; index.library.sent = nil; index.folder = settings.folder }
        if index.people != settings.people { index.remote = [:]; index.sigs = [:]; index.libraryStamp = nil; index.people = settings.people }

        // what the others wrote since
        let ids = folder.macIDs()
        var files: [String: [(key: String, url: URL, stamp: String)]] = [:], any = false
        for m in ids {
            let l = folder.files(of: m)
            status.filesArriving += l.arriving
            any = any || !l.files.isEmpty || l.arriving > 0
            for f in l.files {
                let key = m + "/" + f.url.lastPathComponent
                guard index.remote[key] != f.stamp else { continue }
                let n = f.url.lastPathComponent
                let part = n.hasPrefix("photos-") ? String(n.dropFirst(7).prefix(2)).lowercased() : n.hasPrefix("library") ? FolderSync.libraryKey : n.hasPrefix("mac") ? "mac" : ""
                if part == "mac" { readMac(m, f.url, key, f.stamp) } else if !part.isEmpty { files[part, default: []].append((key, f.url, f.stamp)) }
            }
            if l.arriving > 0 { askFor(m) }
        }
        if device.published, !any {
            guard request.refill else {
                status.state = .needsYou; status.question = .emptied
                status.message = "The sync folder is empty, and it had this Mac's edits before. Nothing here was changed. If it was cleared on purpose, put this Mac's edits in it again; otherwise wait for it to fill, or stop syncing."
                return status
            }
            index.remote = [:]
            for k in index.shards.keys { index.shards[k]!.sent = nil }
            index.library.sent = nil
        }

        // what's here
        env.progress?("Looking through the photos")
        let collections = readCollections()
        walk(collections)
        personNames = Set(KeywordStore(folder: env.library).load().tags.filter(\.person).map { KeywordList.key($0.name) })
        // Each part of the photos: join, take in, write out, send. Then once more, for photos here that turn out
        // to be ones whose edits have just come.
        var changed = false
        for round in 0..<2 {
            identify(collections)
            if round == 0 { holdResets() }
            var parts = changedParts()
            if round == 0 {
                parts.formUnion(files.keys.filter { $0 != FolderSync.libraryKey })
                for (k, s) in index.shards where s.retry || SafeFiles.stamp(sync.stateURL(k)) != s.state || s.sent == nil || !isSent("photos-\(k).json") { parts.insert(k) }
            }
            for (i, k) in parts.sorted().enumerated() where Self.isPart(k) {
                if i % 16 == 0 { env.progress?("Syncing edits") }
                try photos(k, round == 0 ? files[k] ?? [] : [])
                changed = true
            }
        }
        try library(collections, files[FolderSync.libraryKey] ?? [], photosChanged: changed)
        try sendMac()

        try step("index")
        if sync.load(SyncIndex.self, "index.json") != index { try sync.save(index, "index.json") }
        sync.pruneEarlier()
        return finish()
    }

    static func isPart(_ k: String) -> Bool { k.utf8.count == 2 && k.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) } }

    private func isSent(_ name: String) -> Bool {
        guard let s = index.remote[device.id + "/" + name] else { return false }
        return SafeFiles.stamp(folder.mac(device.id).appendingPathComponent(name)) == s
    }

    /// Files that a cloud service hasn't brought down are asked for, never waited for.
    private func askFor(_ mac: String) {
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: folder.mac(mac).path)) ?? []).prefix(SyncFolder.maxFiles) {
            if n.hasPrefix("."), n.hasSuffix(".json.icloud") { env.download(folder.mac(mac).appendingPathComponent(String(n.dropFirst().dropLast(7)))) }
            else if n.hasSuffix(".json"), env.isPlaceholder(folder.mac(mac).appendingPathComponent(n)) { env.download(folder.mac(mac).appendingPathComponent(n)) }
        }
    }

    mutating func read(_ u: URL, mac: String) -> SyncValue? {
        do { return try SyncFolder.read(u) } catch {
            switch error as? SyncFolder.Problem {
            case .truncated?, .missing?: status.filesArriving += 1; problem("“\(u.lastPathComponent)” from \(macName(mac)) hasn't arrived whole yet. It's left for the next sync.")
            case .newer?: problem("\(macName(mac)) uses a newer Photon. Update Photon on this Mac to get its latest edits; nothing here was changed by them.")
            case .tooLarge?: problem("“\(u.lastPathComponent)” from \(macName(mac)) is too large to be Photon's, so it was skipped.")
            default: problem("“\(u.lastPathComponent)” from \(macName(mac)) can't be read, so it was skipped.")
            }
            return nil
        }
    }

    private mutating func readMac(_ m: String, _ u: URL, _ key: String, _ stamp: String) {
        guard let v = read(u, mac: m), v["kind"]?.string == "mac" else { return }
        let raw = (v["name"]?.string ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let name = String(String(String.UnicodeScalarView(raw)).prefix(64)).trimmingCharacters(in: .whitespaces)
        let at = v["at"]?.number ?? 0
        index.macs[m] = FolderSyncStatus.Mac(id: m, name: name.isEmpty ? "another Mac" : name, date: Date(timeIntervalSince1970: at))
        index.remote[key] = stamp
    }

    // MARK: Looking through what's here

    struct Collections { var library: CollectionLibrary; var data: Data?; var ok: Bool }

    private mutating func readCollections() -> Collections {
        let f = CollectionStore(folder: env.library).file
        guard let d = try? Data(contentsOf: f) else {
            let there = FileManager.default.fileExists(atPath: f.path)
            if there { problem("Photon's collections file can't be opened, so collections weren't synced.") }
            return Collections(library: CollectionLibrary(), data: nil, ok: !there)
        }
        guard let (l, whole) = try? LibraryFile.decode(CollectionLibrary.self, d), whole, l.version <= CollectionLibrary.currentVersion else {
            problem("Photon's collections file is damaged or from a newer Photon, so collections weren't synced.")
            return Collections(library: (try? JSONDecoder().decode(CollectionLibrary.self, from: d)) ?? CollectionLibrary(), data: d, ok: false)
        }
        return Collections(library: l, data: d, ok: true)
    }

    private mutating func walk(_ c: Collections) {
        var folders: [String: URL] = [:]
        func add(_ u: URL) { folders[CollectionLibrary.folderKey(u)] = u }
        for p in c.library.catalogFolders { add(URL(fileURLWithPath: p, isDirectory: true)) }
        var parents = Set<String>()
        for col in c.library.collections { for p in col.photos { parents.insert((p as NSString).deletingLastPathComponent) } }
        for p in index.photos.keys { parents.insert((p as NSString).deletingLastPathComponent) }
        for p in parents { add(URL(fileURLWithPath: p, isDirectory: true)) }
        for u in env.folders { add(u) }
        for (key, _) in folders.sorted(by: { $0.key < $1.key }) {
            let dir = URL(fileURLWithPath: key, isDirectory: true)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: key), let items = try? PhotoScanner.scan(dir) else { continue }
            listed.insert(key)
            let all = Set(names), copies = VirtualCopy.indicesByPhoto(in: names)
            for it in items {
                let n = it.master.lastPathComponent
                guard let stamp = SafeFiles.stamp(it.master) else { continue }
                var side: [Int: String] = [:]
                if all.contains(n + Sidecar.suffix) { side[0] = SafeFiles.stamp(Sidecar.url(for: it.master)) }
                else if all.contains(n + Sidecar.legacySuffix) { side[0] = SafeFiles.stamp(Sidecar.legacyURL(for: it.master)) }
                for i in copies[n] ?? [] { side[i] = SafeFiles.stamp(VirtualCopy.sidecarURL(for: it.master, index: i)) }
                let path = key + "/" + n
                locals[path] = Local(url: URL(fileURLWithPath: path), stamp: stamp, sidecars: side, sig: Self.sig(path, stamp, side))
            }
        }
    }

    static func sig(_ path: String, _ stamp: String, _ side: [Int: String]) -> String {
        path + "|" + stamp + "|" + side.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    /// Works out what each photo that matters is: those with edits, those in collections, and those that could be one that's waited for.
    private mutating func identify(_ c: Collections) {
        byID = [:]; status.photosToRead = 0; status.uncertain = []
        inCollections = []
        for col in c.library.collections { for p in col.photos { inCollections.insert(VirtualCopy.master(of: URL(fileURLWithPath: p, isDirectory: false)).path) } }
        var wanted: [Int64: Set<String>] = [:], byName: [String: [SyncIndex.Waiting]] = [:]
        for s in index.shards.values { for w in s.waiting { wanted[w.size, default: []].insert(w.quick); if w.edits { byName[w.name.lowercased(), default: []].append(w) } } }
        let end = Date().addingTimeInterval(env.readingTime)
        var done = 0
        for path in locals.keys.sorted() {
            let l = locals[path]!
            var e = index.photos[path]
            if e?.stamp != l.stamp { if e != nil { replaced.insert(path) }; let had = e?.sidecars ?? 0; e = nil; if had > 0 { e = SyncIndex.Photo(stamp: l.stamp, id: nil, quick: nil, sidecars: had) } }
            if e?.id == nil {
                var need = !l.sidecars.isEmpty || (e?.sidecars ?? 0) > 0 || inCollections.contains(path)
                if !need, !wanted.isEmpty, let size = l.stamp.split(separator: "-").dropFirst().first.flatMap({ Int64($0) }), let set = wanted[size], !env.isPlaceholder(l.url) {
                    if e?.quick == nil { e = SyncIndex.Photo(stamp: l.stamp, id: nil, quick: SyncPhoto.quick(l.url), sidecars: 0, taken: e?.taken) }
                    need = e?.quick.map(set.contains) ?? false
                }
                if need {
                    if env.isPlaceholder(l.url) { status.photosToRead += 1 }        // reading it would bring it down from the cloud
                    else if Date() > end { status.photosToRead += 1 }
                    else if let i = SyncPhoto.identity(l.url) {
                        e = SyncIndex.Photo(stamp: l.stamp, id: i.id, quick: i.quick, sidecars: e?.sidecars ?? 0)
                        done += 1
                        if done % 25 == 0 { env.progress?("Reading photos (\(done))") }
                    } else { problem("“\(l.url.lastPathComponent)” can't be read, so its edits weren't synced.") }
                }
            }
            if e?.id == nil, let ws = byName[l.url.lastPathComponent.lowercased()], ws.contains(where: { $0.taken != nil }), !env.isPlaceholder(l.url) {
                // the same name isn't the same photo; the same name and moment but other bytes is worth saying
                if e == nil { e = SyncIndex.Photo(stamp: l.stamp) }
                if e!.taken == nil { e!.taken = PhotoInfo.read(l.url).captureDate?.timeIntervalSince1970.rounded() ?? 0 }
                if let t = e!.taken, t != 0, ws.contains(where: { $0.taken == t }) {
                    status.uncertain.append("“\(l.url.lastPathComponent)” looks like a photo edited on another Mac, but the file isn't the same, so those edits weren't put on it.")
                }
            }
            if let e { index.photos[path] = e }
            if let id = e?.id { byID[id, default: []].append(path) }
        }
        for p in index.photos.keys where locals[p] == nil && listed.contains((p as NSString).deletingLastPathComponent) {
            index.photos[p] = nil       // moved or deleted; its edits stay in the folder
        }
    }
    /// Many sidecars gone at once is more likely an accident (a cleaned folder, a bad restore) than somebody resetting photos one by one.
    private mutating func holdResets() {
        var gone: [String: [String]] = [:], had: [String: Int] = [:]
        for (p, e) in index.photos where e.sidecars > 0 {
            guard let l = locals[p], e.id != nil else { continue }
            let dir = (p as NSString).deletingLastPathComponent
            had[dir, default: 0] += 1
            if l.sidecars.count < e.sidecars { gone[dir, default: []].append(p) }
        }
        for (dir, list) in gone where list.count > 20 && list.count * 2 > had[dir]! { held.formUnion(list) }
        held.formUnion(index.held.filter { p in locals[p].map { $0.sidecars.count < (index.photos[p]?.sidecars ?? 0) } ?? false })
        index.held = request.resets == nil ? held.sorted() : []
    }

    private func changedParts() -> Set<String> {
        var out = Set<String>()
        for (id, paths) in byID {
            let sig = paths.sorted().map { locals[$0]!.sig }.joined(separator: "\n")
            if index.sigs[id] != sig { out.insert(String(id.prefix(2))) }
        }
        for id in index.sigs.keys where byID[id] == nil { out.insert(String(id.prefix(2))) }
        return out
    }
}
