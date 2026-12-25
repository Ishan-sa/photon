import Foundation
import ImageIO

/// One photo an import can bring in. A RAW+JPEG pair is one candidate: the RAW is the photo
/// (the file Photon edits) and the JPEG its partner, which is only copied when asked for.
public struct ImportCandidate: Identifiable, Hashable, Sendable {
    /// The photo's file (the RAW of a pair).
    public let master: URL
    /// The JPEG (or HEIC, TIFF…) shot with a RAW.
    public let companion: URL?
    /// EXIF capture time, if the file has one.
    public let captureDate: Date?
    /// The file's own date: the earlier of its creation and modification dates.
    public let fileDate: Date
    /// The master's size in bytes.
    public let size: Int64
    /// Files Lightroom treats as part of the photo and copies with it: its `.xmp` sidecar
    /// (`IMG_1.xmp` or `IMG_1.CR3.xmp`), a camera's `.THM` thumbnail and `.WAV` voice memo.
    public var sidecars: [URL] = []

    public var id: URL { master }
    public var name: String { master.lastPathComponent }
    /// Capture time, else the file's date: what sorting and date folders use.
    public var date: Date { captureDate ?? fileDate }
    public var isRAW: Bool { PhotoScanner.rawExtensions.contains(master.pathExtension.lowercased()) }
    /// The file to make a thumbnail from (a camera JPEG is quicker to read than its RAW).
    public var thumbnailSource: URL { companion ?? master }
    /// What Photon would show it as.
    public var item: PhotoItem { PhotoItem(master: master, companion: companion) }

    public init(master: URL, companion: URL? = nil, captureDate: Date? = nil, fileDate: Date = .distantPast, size: Int64 = 0) {
        self.master = master; self.companion = companion; self.captureDate = captureDate; self.fileDate = fileDate; self.size = size
    }
}

/// How an import brings photos in.
public struct ImportOptions: Sendable, Equatable {
    /// Where copies go. nil: Add, the photos are used where they are.
    public var destination: URL?
    /// Copies go into `yyyy/yyyy-MM-dd` folders (capture date, else the file's date).
    public var byDate = false
    /// Copy each RAW's JPEG partner too (off: only the RAW).
    public var withPartner = false
    /// Skip a photo when a file with its name and size is already where it would go.
    public var skipDuplicates = true

    public init(destination: URL? = nil, byDate: Bool = false, withPartner: Bool = false, skipDuplicates: Bool = true) {
        self.destination = destination; self.byDate = byDate; self.withPartner = withPartner; self.skipDuplicates = skipDuplicates
    }
}

/// One photo of a copy plan: where its files go.
public struct ImportStep: Sendable, Equatable {
    public let candidate: ImportCandidate
    /// Where the photo's file goes.
    public let target: URL
    /// Where its JPEG partner goes (only with `withPartner`).
    public let partnerTarget: URL?
    /// For a suspected duplicate, the file already at the destination.
    public let existing: URL?
    /// Where each of the candidate's `sidecars` goes, in the same order.
    public var sidecarTargets: [URL] = []
    /// Edits made in Photon where the photo is now: its `.photon.json`, its virtual copies', and the
    /// folder of its Remove fills. They go along, next to the copy.
    public var editFiles: [URL] = []
}

/// What a copy will do before it does it.
public struct ImportPlan: Sendable, Equatable {
    /// Photos to copy.
    public var copies: [ImportStep] = []
    /// Suspected duplicates left out (only when `skipDuplicates`).
    public var duplicates: [ImportStep] = []
}

/// What a copy did.
public struct ImportResult: Sendable, Equatable {
    /// The copied photos (the files Photon edits), in plan order.
    public var imported: [URL] = []
    /// JPEG partners copied next to their RAWs.
    public var partners: [URL] = []
    /// Sidecars (`.xmp`, `.THM`, `.WAV`) copied next to their photos.
    public var sidecars: [URL] = []
    /// Suspected duplicates skipped: the files already at the destination.
    public var duplicates: [URL] = []
    /// Photos that couldn't be copied, with why.
    public var failures: [Failure] = []

    public struct Failure: Sendable, Equatable {
        public let source: URL
        public let reason: String
    }
}

public enum ImportSort: String, CaseIterable, Sendable {
    case captureTime, name
    public var label: String { self == .captureTime ? "Capture Time" : "File Name" }
}

/// Lightroom's Import: lists a source's photos (RAW+JPEG pairs as one) and copies the chosen ones
/// to a destination. Copying never moves, changes or deletes a source file, and never replaces a
/// file at the destination: a name that's taken gets a free one (`-2`, `-3`…), and a file with the
/// same name and size already there counts as a duplicate.
public enum PhotoImporter {
    // MARK: Listing

    /// The photos in `sources` (folders and/or photo files), RAW+JPEG pairs as one. A photo file
    /// chosen on its own brings its pair (choosing a pair's JPEG gives the pair, edited as the RAW).
    /// Hidden files and `.photon` documents are skipped. Ordered by capture time. With
    /// `separateJPEGs` a RAW's JPEG is a photo of its own (Lightroom's preference).
    public static func candidates(in sources: [URL], includeSubfolders: Bool = false,
                                  separateJPEGs: Bool = LibraryPreferences.separateJPEGs) throws -> [ImportCandidate] {
        let fm = FileManager.default
        var items: [PhotoItem] = []
        var seen = Set<String>()
        func add(_ list: [PhotoItem]) {
            for i in list where seen.insert(i.master.standardizedFileURL.path).inserted { items.append(i) }
        }
        var wanted: [URL: Set<String>] = [:]          // folder → chosen file names
        for src in sources {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &dir) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: src.path])
            }
            if dir.boolValue {
                for folder in try folders(in: src, recursive: includeSubfolders) { add((try? PhotoScanner.scan(folder, separateJPEGs: separateJPEGs)) ?? []) }
            } else {
                wanted[src.deletingLastPathComponent(), default: []].insert(src.lastPathComponent.lowercased())
            }
        }
        for (folder, names) in wanted.sorted(by: { $0.key.path < $1.key.path }) {
            add(((try? PhotoScanner.scan(folder, separateJPEGs: separateJPEGs)) ?? []).filter { i in
                names.contains(i.master.lastPathComponent.lowercased()) || (i.companion.map { names.contains($0.lastPathComponent.lowercased()) } ?? false)
            })
        }
        var listings: [URL: [String]] = [:]
        return sorted(items.map { item in
            var c = candidate(item)
            let dir = item.master.deletingLastPathComponent()
            if listings[dir] == nil { listings[dir] = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] }
            c.sidecars = sidecars(of: item.master, in: listings[dir] ?? [])
            return c
        }, by: .captureTime)
    }

    /// Sidecar extensions copied with a photo (lowercased).
    public static let sidecarExtensions = ["xmp", "thm", "wav"]

    /// The sidecars of `photo` among `names` (its folder's listing): `<stem>.xmp|thm|wav` and
    /// `<file>.xmp`, any case. A JPEG next to a RAW of its name leaves the RAW its own
    /// and has only `IMG_1.JPG.xmp`.
    public static func sidecars(of photo: URL, in names: [String]) -> [URL] {
        sidecars(of: photo, in: FolderListing(names))
    }

    /// A folder's file names, also by their lower-case names (worked out once for many photos).
    public struct FolderListing: Sendable {
        public let names: [String]
        let lower: [String: [String]]
        public init(_ names: [String]) {
            self.names = names
            lower = Dictionary(grouping: names.filter { !$0.hasPrefix(".") }, by: { $0.lowercased() })
        }
    }

    /// `sidecars(of:in:)` with the folder's listing already worked out.
    public static func sidecars(of photo: URL, in listing: FolderListing) -> [URL] {
        let dir = photo.deletingLastPathComponent()
        let file = photo.lastPathComponent.lowercased()
        let stem = photo.deletingPathExtension().lastPathComponent.lowercased()
        var shared = sidecarExtensions.map { stem + "." + $0 }
        if PhotoScanner.isVideo(photo) {
            // a clip leaves them to a photo of its name (a Live Photo's), but not its own `IMG_1.MOV.xmp`
            if PhotoScanner.rawExtensions.union(PhotoScanner.rasterExtensions).contains(where: { listing.lower[stem + "." + $0] != nil }) { shared = [] }
        } else if !PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()),
           PhotoScanner.rawExtensions.contains(where: { listing.lower[stem + "." + $0] != nil }) { shared = [] }
        let wanted = Set(shared + [file + ".xmp"])
        return wanted.flatMap { listing.lower[$0] ?? [] }.sorted().map { dir.appendingPathComponent($0) }
    }

    /// A sidecar's name for a copy of its photo named `name` (`IMG_1.xmp` → `IMG_1-2.xmp`,
    /// `IMG_1.CR3.xmp` → `IMG_1-2.CR3.xmp`).
    static func sidecarName(_ sidecar: URL, of master: URL, newStem: String) -> String {
        let n = sidecar.lastPathComponent
        let file = master.lastPathComponent
        if n.lowercased().hasPrefix(file.lowercased() + ".") {
            return newStem + "." + master.pathExtension + String(n.dropFirst(file.count))
        }
        let stem = master.deletingPathExtension().lastPathComponent
        return newStem + String(n.dropFirst(stem.count))
    }

    /// `folder` and, when `recursive`, every folder under it (not hidden ones, not `.photon` documents).
    static func folders(in folder: URL, recursive: Bool) throws -> [URL] {
        _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)      // unreadable: say so
        guard recursive else { return [folder] }
        var out = [folder]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return out }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            guard v?.isDirectory == true, v?.isSymbolicLink != true else { continue }
            if u.pathExtension.lowercased() == DocumentPackage.pathExtension { e.skipDescendants(); continue }
            out.append(u)
        }
        return out
    }

    /// A photo with its dates and size read from the file (no pixels decoded).
    public static func candidate(_ item: PhotoItem) -> ImportCandidate {
        let a = (try? FileManager.default.attributesOfItem(atPath: item.master.path)) ?? [:]
        let dates = [a[.creationDate], a[.modificationDate]].compactMap { $0 as? Date }
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let captured = captureDate(item.companion ?? item.master) ?? (item.companion != nil ? captureDate(item.master) : nil)
        return ImportCandidate(master: item.master, companion: item.companion, captureDate: captured,
                               fileDate: dates.min() ?? .distantPast, size: size)
    }

    /// The EXIF capture time (DateTimeOriginal, else the TIFF date), if any.
    public static func captureDate(_ url: URL) -> Date? {
        if PhotoScanner.isVideo(url) { return VideoInfo.read(url).captureDate }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        guard let s = (exif[kCGImagePropertyExifDateTimeOriginal] ?? exif[kCGImagePropertyExifDateTimeDigitized] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String
        else { return nil }
        return PhotoInfo.exifDate(s)
    }

    public static func sorted(_ list: [ImportCandidate], by sort: ImportSort) -> [ImportCandidate] {
        list.sorted { a, b in
            if sort == .captureTime, a.date != b.date { return a.date < b.date }
            let c = a.name.localizedStandardCompare(b.name)
            if c != .orderedSame { return c == .orderedAscending }
            return a.master.path < b.master.path
        }
    }

    /// Candidates whose file (or partner) is named in `names` (file names or names without the
    /// extension, any case). Throws for a name that matches nothing.
    public static func only(_ names: [String], in list: [ImportCandidate]) throws -> [ImportCandidate] {
        let keys = names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        func matches(_ c: ImportCandidate, _ k: String) -> Bool {
            [c.master, c.companion].compactMap { $0 }.contains { u in
                u.lastPathComponent.lowercased() == k || u.deletingPathExtension().lastPathComponent.lowercased() == k
            }
        }
        let missing = keys.filter { k in !list.contains { matches($0, k) } }
        guard missing.isEmpty else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "No photo named \(missing.map { "“\($0)”" }.joined(separator: ", ")) in the source."])
        }
        return list.filter { c in keys.contains { matches(c, $0) } }
    }

    // MARK: Copying

    /// `yyyy/yyyy-MM-dd` for a date, in local time.
    public static func dateFolder(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy"
        let year = f.string(from: date)
        f.dateFormat = "yyyy-MM-dd"
        return "\(year)/\(f.string(from: date))"
    }

    /// The folder a candidate's copy goes into.
    public static func folder(for c: ImportCandidate, _ o: ImportOptions) -> URL? {
        guard let dest = o.destination else { return nil }
        return o.byDate ? dest.appendingPathComponent(dateFolder(c.date), isDirectory: true) : dest
    }

    /// Where each photo would go and which are suspected duplicates (a file with the same name and
    /// size already in its folder). Names already taken, at the destination or by an earlier photo
    /// of this import, get `-2`, `-3`… with the RAW and its partner kept on the same name.
    public static func plan(_ list: [ImportCandidate], options o: ImportOptions) -> ImportPlan {
        var plan = ImportPlan()
        guard o.destination != nil else { return plan }
        var listings: [URL: [String: URL]] = [:]       // folder → lowercased name → file
        var taken: [URL: Set<String>] = [:]             // names this plan uses, per folder
        func listing(_ folder: URL) -> [String: URL] {
            if let l = listings[folder] { return l }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let l = Dictionary(names.map { ($0.lowercased(), folder.appendingPathComponent($0)) }, uniquingKeysWith: { a, _ in a })
            listings[folder] = l
            return l
        }
        var sourceNames: [URL: PhotonEdits.Listing] = [:]
        func sources(_ folder: URL) -> PhotonEdits.Listing {
            if let n = sourceNames[folder] { return n }
            let n = PhotonEdits.Listing((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            sourceNames[folder] = n
            return n
        }
        for c in list {
            guard let folder = folder(for: c, o) else { continue }
            let there = listing(folder)
            let partner = o.withPartner ? c.companion : nil
            if let existing = there[c.name.lowercased()], size(of: existing) == c.size {
                let step = ImportStep(candidate: c, target: existing, partnerTarget: nil, existing: existing)
                if o.skipDuplicates { plan.duplicates.append(step); continue }
            }
            // a free stem for the photo and its partner together
            let stem = c.master.deletingPathExtension().lastPathComponent
            let exts = [c.master.pathExtension] + (partner.map { [$0.pathExtension] } ?? [])
                + c.sidecars.map { String(sidecarName($0, of: c.master, newStem: "").dropFirst()) }
                // nor may the copy find edits there that some other photo of the name left behind
                + [c.master.pathExtension + Sidecar.suffix]
            var n = 1
            var name = stem
            func free(_ s: String) -> Bool {
                exts.allSatisfy { e in
                    let file = (s + "." + e).lowercased()
                    return there[file] == nil && !(taken[folder]?.contains(file) ?? false)
                }
            }
            while !free(name) { n += 1; name = "\(stem)-\(n)" }
            for e in exts { taken[folder, default: []].insert((name + "." + e).lowercased()) }
            var step = ImportStep(candidate: c, target: folder.appendingPathComponent(name + "." + c.master.pathExtension),
                                  partnerTarget: partner.map { folder.appendingPathComponent(name + "." + $0.pathExtension) },
                                  existing: nil)
            step.editFiles = PhotonEdits.files(of: c.master, partner: partner, in: sources(c.master.deletingLastPathComponent()))
            step.sidecarTargets = c.sidecars.map { folder.appendingPathComponent(sidecarName($0, of: c.master, newStem: name)) }
            plan.copies.append(step)
        }
        return plan
    }

    /// Copies the plan's photos. Sources are only read; nothing at the destination is replaced
    /// (a name taken since planning makes that photo fail rather than overwrite). `progress` gets
    /// (done, total) after each photo.
    public static func perform(_ plan: ImportPlan, progress: ((Int, Int) -> Void)? = nil) -> ImportResult {
        let fm = FileManager.default
        var r = ImportResult()
        r.duplicates = plan.duplicates.compactMap(\.existing)
        for (i, step) in plan.copies.enumerated() {
            defer { progress?(i + 1, plan.copies.count) }
            do {
                try fm.createDirectory(at: step.target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copy(step.candidate.master, to: step.target, size: step.candidate.size)
                r.imported.append(step.target)
                if let p = step.partnerTarget, let src = step.candidate.companion {
                    do {
                        try copy(src, to: p, size: size(of: src))
                        r.partners.append(p)
                    } catch {
                        r.failures.append(.init(source: src, reason: error.localizedDescription))
                    }
                }
                for src in step.editFiles {
                    do {
                        let dst = PhotonEdits.target(src, from: step.candidate.master, to: step.target)
                        try copy(src, to: dst, size: 0)
                        r.sidecars.append(dst)
                    } catch {
                        r.failures.append(.init(source: src, reason: error.localizedDescription))
                    }
                }
                for (src, dst) in zip(step.candidate.sidecars, step.sidecarTargets) {
                    do {
                        try copy(src, to: dst, size: size(of: src))
                        r.sidecars.append(dst)
                    } catch {
                        r.failures.append(.init(source: src, reason: error.localizedDescription))
                    }
                }
            } catch {
                r.failures.append(.init(source: step.candidate.master, reason: error.localizedDescription))
            }
        }
        return r
    }

    /// Plans and copies in one go.
    public static func copy(_ list: [ImportCandidate], options: ImportOptions, progress: ((Int, Int) -> Void)? = nil) -> ImportResult {
        perform(plan(list, options: options), progress: progress)
    }

    /// Copies one file; never replaces one. It's copied under a temporary name and only takes its
    /// own when it's whole: a full disk or a card pulled out leaves no half photo behind.
    static func copy(_ src: URL, to dst: URL, size expected: Int64) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: dst.path,
                                                              NSLocalizedDescriptionKey: "“\(dst.lastPathComponent)” is already there."])
        }
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).\(UUID().uuidString).partial")
        defer { try? fm.removeItem(at: tmp) }
        try fm.copyItem(at: src, to: tmp)
        if expected <= 0 || size(of: tmp) == expected {
            try fm.moveItem(at: tmp, to: dst)       // (throws if a file took the name meanwhile)
        } else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The copy of “\(src.lastPathComponent)” came out incomplete."])
        }
    }

    static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }
}
