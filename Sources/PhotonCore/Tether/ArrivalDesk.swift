import Foundation

/// A photo that's in its place.
public struct ArrivedPhoto: Equatable, Sendable {
    public var url: URL
    /// What the camera (or the watched folder) called it.
    public var original: String
    /// False for the second file of a RAW + JPEG pair.
    public var isNewFrame: Bool
    /// The other file of its pair, when that came first.
    public var partner: URL?
    /// Something about it that didn't work, though the photo itself is safe.
    public var note: String?
}

/// A file that didn't make it, in words for the photographer.
public struct ArrivalProblem: Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var words: String
    /// Where what did arrive was put.
    public var kept: URL?
}

/// Files arriving photos: gives them their name in the session's folder and puts the marks and the look on
/// them. A file already there is never replaced, whoever put it there and whenever.
public actor ArrivalDesk {
    /// Files that came incomplete or don't open go in this folder of the session's.
    public static let asideName = "Incomplete or Damaged"
    /// Files on their way are in a hidden folder of this name until they're whole.
    static let stagingPrefix = ".photon-arriving-"

    private struct Frame { var folder: URL, stem: String, raw: URL?, raster: URL?, date: Date? }
    private var frames: [String: Frame] = [:]
    /// Frames numbered so far.
    private var index = 0
    private var staging: (folder: URL, lock: Int32)?
    private var slots = 0
    /// The sidecars written here for JPEGs, and how they looked: their RAW takes over from them.
    private var written: [URL: String] = [:]
    private let separateJPEGs: Bool

    public init(separateJPEGs: Bool = LibraryPreferences.separateJPEGs) { self.separateJPEGs = separateJPEGs }

    // MARK: On the way

    /// A new empty folder to put a file in while it's coming, on the same disk as its final place.
    func slot(in session: URL) throws -> URL {
        if staging == nil {
            let f = session.appendingPathComponent(Self.stagingPrefix + "\(getpid())-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            let fd = open(f.path, O_RDONLY | O_CLOEXEC)
            if fd >= 0 { flock(fd, LOCK_EX | LOCK_NB) }
            staging = (f, fd)
        }
        slots += 1
        let s = staging!.folder.appendingPathComponent("\(slots)", isDirectory: true)
        try FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
        return s
    }

    /// A file's name while it's coming: with the size it should have, so another run can tell whether it's whole.
    static func comingName(_ name: String, size: Int64) -> String { "\(size)_" + FileNameTemplate.clean(name) }

    /// Clears the hidden folder. Whatever is still in it is put aside, not thrown away.
    func close() {
        guard let s = staging else { return }
        staging = nil
        let session = s.folder.deletingLastPathComponent()
        for f in Self.files(in: s.folder) { _ = try? aside(f, name: Self.original(f).name, in: session) }
        Self.removeIfEmpty(s.folder)
        if s.lock >= 0 { Darwin.close(s.lock) }
    }

    /// What an earlier run left on its way when it was cut off: whole files are filed, the rest put aside.
    func recover(options: ArrivalOptions, recipe: ArrivalRecipe) -> (arrived: [ArrivedPhoto], problems: [ArrivalProblem]) {
        let session = options.sessionFolder
        var arrived: [ArrivedPhoto] = [], problems: [ArrivalProblem] = []
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: session.path)) ?? []).sorted() where n.hasPrefix(Self.stagingPrefix) {
            let folder = session.appendingPathComponent(n, isDirectory: true)
            if folder.lastPathComponent == staging?.folder.lastPathComponent { continue }
            let fd = open(folder.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }                  // another Photon is using it
            for f in Self.files(in: folder) {
                let (name, size) = Self.original(f)
                do {
                    if size > 0, Self.size(f) != size || FileWholeness.problem(f) != nil {
                        let kept = try aside(f, name: name, in: session)
                        problems.append(ArrivalProblem(name: name, words: "\(name) was cut off when Photon last closed. What had come over is in “\(Self.asideName)”; the camera's card may still have it.", kept: kept))
                    } else { arrived.append(try file(f, as: name, cameraFolder: "", date: nil, options: options, recipe: recipe)) }
                } catch { problems.append(ArrivalProblem(name: name, words: "\(name), left from last time, couldn't be put in its place: \(error.localizedDescription)", kept: f)) }
            }
            Self.removeIfEmpty(folder)
        }
        return (arrived, problems)
    }

    private static func original(_ f: URL) -> (name: String, size: Int64) {
        let p = f.lastPathComponent.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
        guard p.count == 2, let n = Int64(p[0]) else { return (f.lastPathComponent, 0) }
        return (String(p[1]), n)
    }

    private static func files(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true && $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.path < $1.path }
    }

    private static func removeIfEmpty(_ folder: URL) { if files(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) } }

    static func size(_ u: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value ?? -1 }

    /// Puts what came of a file in the session's folder for them, under its own name.
    func aside(_ f: URL, name: String, in session: URL) throws -> URL {
        let dir = session.appendingPathComponent(Self.asideName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let n = FileNameTemplate.clean(name) as NSString, ext = n.pathExtension.isEmpty ? "" : "." + n.pathExtension
        for k in 1... {
            let to = dir.appendingPathComponent(n.deletingPathExtension + (k == 1 ? "" : "-\(k)") + ext)
            do { try ExclusiveMove.move(f, to: to); return to } catch ExclusiveMove.Failure.taken { continue }
        }
        fatalError()
    }

    // MARK: In its place

    /// Gives `f` its name, moves it there and marks it. `f` has to be on the destination's disk.
    func file(_ f: URL, as original: String, cameraFolder: String, date: Date?, options: ArrivalOptions, recipe: ArrivalRecipe, sidecars: [URL] = []) throws -> ArrivedPhoto {
        let name = FileNameTemplate.clean(original) as NSString
        let ext = name.pathExtension, lower = ext.lowercased()
        let isRaw = PhotoScanner.rawExtensions.contains(lower), isRaster = PhotoScanner.rasterExtensions.union(["hif", "heif"]).contains(lower)
        let key = (cameraFolder + "/" + name.deletingPathExtension).lowercased()
        sync(f)

        // the other half of a frame that's here: the same name on the camera, the same moment
        if isRaw || isRaster, let there = frames[key], (isRaw ? there.raw : there.raster) == nil, let other = isRaw ? there.raster : there.raw,
           Self.together(there.date, date), FileManager.default.fileExists(atPath: other.path) {
            let to = there.folder.appendingPathComponent(there.stem + "." + ext)
            if !Sidecar.isNameTaken(to), (try? ExclusiveMove.move(f, to: to)) != nil {
                if isRaw { frames[key]!.raw = to } else { frames[key]!.raster = to }
                var a = ArrivedPhoto(url: to, original: original, isNewFrame: false, partner: other)
                a.note = bring(sidecars, of: original, to: to)
                if separateJPEGs { a.note = mark(to, recipe: recipe) ?? a.note } else if isRaw { a.note = mark(to, recipe: recipe, after: other) ?? a.note }
                return a
            }
        }

        let folder = options.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        let facts = FileNameTemplate.Facts(name: name.deletingPathExtension, date: options.naming.needsDate ? PhotoImporter.captureDate(f) ?? date ?? Date() : nil,
                                           folder: options.sessionFolder.lastPathComponent)
        var tries = 0
        while true {
            tries += 1
            var fact = facts
            fact.index = index
            var stem = options.naming.render(fact)
            // a numbered name goes on to the next free number; any other gets a number of its own
            if !options.naming.usesSequence, tries > 1 { stem += "-\(tries)" }
            let to = folder.appendingPathComponent(ext.isEmpty ? stem : stem + "." + ext)
            let start = stem.lowercased() + "."
            var free = !taken.contains(stem.lowercased()) && !taken.contains { $0.hasPrefix(start) } && !Sidecar.isNameTaken(to)
            if free { do { try ExclusiveMove.move(f, to: to) } catch ExclusiveMove.Failure.taken { free = false } }
            guard free else {
                if options.naming.usesSequence { index += 1 }
                continue
            }
            index += 1
            if isRaw || isRaster { frames[key] = Frame(folder: folder, stem: stem, raw: isRaw ? to : nil, raster: isRaw ? nil : to, date: date) }
            var a = ArrivedPhoto(url: to, original: original, isNewFrame: true)
            a.note = bring(sidecars, of: original, to: to)
            a.note = mark(to, recipe: recipe) ?? a.note
            if !PhotoScanner.rawExtensions.union(PhotoScanner.rasterExtensions).union(PhotoScanner.videoExtensions).contains(lower) {
                a.note = "Photon can't show .\(lower) files, but the file is safe in the session's folder."
            }
            return a
        }
    }

    private static func together(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return true }
        return abs(a.timeIntervalSince(b)) <= 10
    }

    private func sync(_ f: URL) {
        let fd = open(f.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        fsync(fd)
        Darwin.close(fd)
    }

    /// Moves a watched folder's sidecars along with their photo.
    private func bring(_ sidecars: [URL], of original: String, to photo: URL) -> String? {
        for s in sidecars {
            let from = s.deletingLastPathComponent().appendingPathComponent(original)
            let to = photo.deletingLastPathComponent().appendingPathComponent(PhotoImporter.sidecarName(s, of: from, newStem: photo.deletingPathExtension().lastPathComponent))
            do {
                do { try ExclusiveMove.move(s, to: to) } catch ExclusiveMove.Failure.otherDisk {
                    try FileManager.default.copyItem(at: s, to: to)
                    try FileManager.default.removeItem(at: s)
                }
            } catch { return "\(s.lastPathComponent) couldn't be moved along: \(error.localizedDescription)" }
        }
        return nil
    }

    /// Keywords, words and the look, on top of what the photo's own files say. `after`: the JPEG that
    /// arrived first, whose marks (a star given in between, say) are the pair's.
    private func mark(_ photo: URL, recipe: ArrivalRecipe, after jpeg: URL? = nil) -> String? {
        do {
            let given = jpeg.flatMap { Sidecar.metadata(for: $0) }
            if given != nil || !recipe.keywords.isEmpty || !recipe.texts.isEmpty {
                var m = given ?? LibraryMetadataXMP.read(photo, companion: jpeg) ?? LibraryMetadata()
                m.keywords += recipe.keywords
                m.texts = recipe.texts.over(m.texts)
                if !m.isEmpty { try Sidecar.saveMetadata(m, for: photo) }
            }
            let edited = jpeg.flatMap { j in written[j] == SafeFiles.stamp(Sidecar.url(for: j)) ? nil : Sidecar.peek(for: j) }
            if let e = edited { try Sidecar.save(e.fitting(photo), for: photo) } else if let p = recipe.develop {
                try Sidecar.save(p.apply(to: try Sidecar.loadOrXMP(for: photo) ?? EditSettings()).fitting(photo), for: photo)
            }
            if let jpeg {
                let s = Sidecar.url(for: jpeg)
                if let w = written[jpeg], w == SafeFiles.stamp(s) { try? FileManager.default.removeItem(at: s) }       // only as this wrote it
            } else if let s = SafeFiles.stamp(Sidecar.url(for: photo)) { written[photo] = s }
            return nil
        } catch { return "The photo is safe, but its keywords and settings couldn't be saved: \(error.localizedDescription)" }
    }
}

/// Moves a file to a name nobody has, in one step: when somebody does, nothing happens.
enum ExclusiveMove {
    enum Failure: LocalizedError, Equatable {
        case taken, otherDisk, system(Int32)
        var errorDescription: String? {
            switch self {
            case .taken: "There's a file of that name."
            case .otherDisk: "It's on another disk."
            case .system(let e): String(cString: strerror(e))
            }
        }
    }

    static func move(_ a: URL, to b: URL) throws {
        if renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST, ENOTEMPTY: throw Failure.taken
        case EXDEV: throw Failure.otherDisk
        case ENOTSUP, EINVAL:
            // a disk that can't do that: take the name with an empty file of ours, then put the photo there
            let fd = open(b.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw errno == EEXIST ? Failure.taken : Failure.system(errno) }
            close(fd)
            guard rename(a.path, b.path) == 0 else { let e = errno; unlink(b.path); throw Failure.system(e) }
        case let e: throw Failure.system(e)
        }
    }
}
