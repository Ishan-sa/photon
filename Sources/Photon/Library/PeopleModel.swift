import AppKit
import Observation
import PhotonCore

/// Library ▸ People (O): the faces on the photos that are open, who's named and who might be whom.
/// Nothing is looked for until it's turned on, and it all happens on this Mac.
@MainActor @Observable
final class PeopleModel {
    /// When to look for faces. Off until somebody chooses.
    enum Finding: String { case off, asNeeded, always }

    var finding = Finding(rawValue: UserDefaults.standard.string(forKey: "people.finding") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(finding.rawValue, forKey: "people.finding"); if finding == .off { stop() } }
    }
    private(set) var index = FaceIndex()
    private(set) var progress: (done: Int, of: Int)?
    private(set) var named: [(name: String, faces: [PersonFace])] = []
    private(set) var unnamed: [FaceStack] = []
    /// Bumped when the two lists are worked out again (the harness waits for it).
    private(set) var worked = 0
    var selected: Set<UUID> = []
    /// Single Person view: whose.
    var person: String?
    /// Stacks shown spread out.
    var open: Set<UUID> = []
    /// Boxes round the faces in the Loupe.
    var showsRegions = false
    /// The face whose name is being typed in the Loupe.
    var naming: UUID?

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sorting = 0
    @ObservationIgnored private let portraits = NSCache<NSString, NSImage>()

    func load() { if !loaded { index = FaceStore().load(); loaded = true; portraits.countLimit = 3000 } }

    /// The photos that are open changed, or People view came up.
    func photosChanged(_ m: LibraryModel) {
        guard finding == .always || m.viewLayout == .people || m.people.showsRegions else { return }
        load()
        sort(m)
        if finding == .always || (finding == .asNeeded && m.viewLayout == .people) { find(m) }
    }

    func stop() { task?.cancel(); task = nil; progress = nil }

    /// Looks at the photos nobody has looked at, one at a time, behind everything else.
    func find(_ m: LibraryModel) {
        load()
        guard finding != .off, task == nil else { return }
        let engine = FacePrints.current, index = index
        var seen = Set<URL>()
        let items = m.items.filter { !$0.isVideo && seen.insert($0.master).inserted }          // (faces are looked for on photos)
        // faces drawn before another engine came: theirs are made again too
        let drawn = Dictionary(uniqueKeysWithValues: items.filter { i in index[i.master].map { $0.engine != engine.id && $0.drawn?.isEmpty == false } ?? false }.map { ($0.master, m.metadata($0.id)) })
        progress = (0, items.count)
        task = Task.detached(priority: .utility) { [weak self] in
            var new: [String: FaceIndex.Photo] = [:], last = Date()
            func hand(_ done: Int, end: Bool) async {
                let batch = new
                new = [:]
                if !batch.isEmpty { _ = try? FaceStore().add(batch) }
                let over = end || Task.isCancelled
                await MainActor.run {
                    guard let self else { return }
                    for (k, p) in batch { self.index.photos[k] = p }
                    if over { if !Task.isCancelled { self.progress = nil; self.task = nil } } else { self.progress = (done, items.count) }
                    if !batch.isEmpty { self.sort(m) }
                    // photos that came in meanwhile
                    if end, !Task.isCancelled, m.items.contains(where: { i in !i.isVideo && !items.contains { $0.master == i.master } }) { self.find(m) }
                }
            }
            for (n, i) in items.enumerated() {
                if Task.isCancelled { break }
                if !index.has(i.master, engine: engine.id) {
                    var at = FaceIndex()
                    at.photos = index[i.master].map { [FaceIndex.key(i.master): $0] } ?? [:]
                    if let f = autoreleasepool(invoking: { FaceFinder.faces(on: i.master, engine: engine) }) {
                        let before = at[i.master]
                        at.set(i.master, f, stamp: FaceIndex.stamp(i.master), engine: engine.id)
                        if let d = drawn[i.master] { at.printDrawn(i.master, d, before: before, engine: engine) }
                        new.merge(at.photos) { $1 }
                    }
                }
                if new.count >= 40 || Date().timeIntervalSince(last) > 3 { last = Date(); await hand(n + 1, end: false) }
            }
            await hand(items.count, end: true)
        }
    }

    /// Works out who's who again, off the main thread.
    func sort(_ m: LibraryModel) {
        sorting += 1
        let n = sorting, index = index, photos = m.items.map { ($0.id, m.metadata($0.id)) }
        Task.detached(priority: .userInitiated) { [weak self] in
            let engine = FacePrints.current
            let g = FaceGroups.people(photos.flatMap { PersonFace.on($0.0, $0.1, index[$0.0], engine: engine.id) }, engine: engine)
            await MainActor.run {
                guard let self, self.sorting == n else { return }
                self.named = g.named; self.unnamed = g.unnamed
                let ids = Set((g.named.flatMap(\.faces) + g.unnamed.flatMap(\.faces)).map(\.id))
                self.selected.formIntersection(ids)
                if let p = self.person, !g.named.contains(where: { $0.name == p }) { self.person = nil }
                self.worked += 1
            }
        }
    }

    /// The faces on one photo.
    func faces(on id: URL, _ m: LibraryModel) -> [PersonFace] { PersonFace.on(id, m.metadata(id), index[id]) }
    /// Every name to offer while typing one.
    func names(_ m: LibraryModel) -> [String] {
        LibraryMetadata.cleanKeywords(named.map(\.name) + m.keywords.list.tags.filter(\.person).map(\.name)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func portrait(_ f: PersonFace) async -> NSImage? {
        let key = "\(f.id) \(f.rect)" as NSString
        if let i = portraits.object(forKey: key) { return i }
        let rect = f.rect, url = VirtualCopy.master(of: f.photo)
        guard let cg = await FaceQueue.shared.portrait(rect, url) else { return nil }
        let i = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        portraits.setObject(i, forKey: key)
        return i
    }

    /// Throws away every face found; names stay with the photos.
    func forget(_ m: LibraryModel) {
        finding = .off
        do { try FaceStore().forget() } catch { m.alert = error.localizedDescription }
        index = FaceIndex(); selected = []; person = nil
        portraits.removeAllObjects()
        sort(m)
    }

    // MARK: Saying who's who (each is one step to undo)

    private func change(_ faces: [PersonFace], _ name: String, _ m: LibraryModel, _ body: (inout LibraryMetadata, PersonFace) -> Void) {
        let by = Dictionary(grouping: faces, by: \.photo)
        let list = m.items.compactMap { i -> (PhotoItem, LibraryMetadata)? in
            guard let mine = by[i.id] else { return nil }
            var d = m.metadata(i.id)
            for f in mine { body(&d, f) }
            return (i, d)
        }
        guard !list.isEmpty else { return }
        if let f = m.changeMarks(list, name: name) { m.alert = f }
        m.collections.count(m)
        sort(m)
    }

    func name(_ faces: [PersonFace], _ typed: String, _ m: LibraryModel) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        do {
            let n = try KeywordStore().person(t)
            m.keywords.reload()
            change(faces, "Name Person", m) { $0.setName(n, of: $1.id, at: $1.rect) }
        } catch { m.alert = error.localizedDescription }
    }
    func confirm(_ s: FaceStack, _ m: LibraryModel) { if let n = s.suggestion { name(s.faces, n, m) } }
    func unname(_ faces: [PersonFace], _ m: LibraryModel) { change(faces, "Remove Name", m) { $0.setName(nil, of: $1.id, at: $1.rect) } }
    func remove(_ faces: [PersonFace], _ m: LibraryModel) { change(faces, "Remove Face", m) { $0.removeFace($1.id, at: $1.rect) }; selected.subtract(faces.map(\.id)) }

    /// Draw Face Region: the next box dragged on the photo is a face, and its name is asked for.
    func draw(_ m: LibraryModel) {
        guard m.current != nil else { NSSound.beep(); return }
        if m.viewLayout != .single || m.module != .library { m.goToLoupe() }
        load(); showsRegions = true
        m.pendingPick = .rect(prompt: "Drag a box round the face") { [weak self, weak m] r in
            guard let self, let m, let i = m.current, let src = m.source else { return }
            self.add(FaceRects.original(r, size: src.size, m.edit), on: i, m)
        }
    }

    func add(_ rect: CGRect, on i: PhotoItem, _ m: LibraryModel) {
        guard rect.width > 0.003, rect.height > 0.003 else { return }
        let f = PhotoFace(rect: rect, drawn: true), engine = FacePrints.current, url = i.master
        var d = m.metadata(i.id)
        d.faces.append(f)
        if let e = m.changeMarks([(i, d)], name: "Draw Face Region") { m.alert = e }
        naming = f.id
        sort(m)
        // so it can be suggested a name, and others by it
        Task.detached(priority: .utility) { [weak self] in
            guard let p = FaceFinder.print(of: rect, on: url, engine: engine) else { return }
            await MainActor.run {
                guard let self, var photo = self.index[url], photo.engine == engine.id else { return }
                photo.drawn = (photo.drawn ?? [:]).merging([f.id.uuidString: p]) { $1 }
                self.index.photos[FaceIndex.key(url)] = photo
                _ = try? FaceStore().add([FaceIndex.key(url): photo])
                self.sort(m)
            }
        }
    }
}

/// Reads faces' pictures one after another.
private actor FaceQueue {
    static let shared = FaceQueue()
    func portrait(_ r: CGRect, _ url: URL) -> CGImage? { autoreleasepool { FaceFinder.portrait(r, on: url, size: 220) } }
}

extension LibraryModel {
    /// View ▸ Face Regions: boxes round the faces in the Library's Loupe, on or off.
    func showFaceRegions() {
        people.showsRegions.toggle()
        guard people.showsRegions else { return }
        goToLoupe()
        people.load()
        people.sort(self)
    }

    /// O: People view (Lightroom's).
    func goToPeople() {
        if mode != .normal { mode = .normal }
        module = .library
        showOriginal = false
        viewLayout = .people
        people.photosChanged(self)
    }
}
