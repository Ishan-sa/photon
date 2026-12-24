import Foundation

/// Lightroom's Auto Import: photos that finish arriving in a watched folder are moved to the destination,
/// named and marked. Also the way in for a camera macOS can't trigger, whose own program saves there.
/// Subfolders and files that aren't photos or clips are left alone.
public actor FolderWatch {
    public enum Refusal: LocalizedError, Equatable {
        case missing(String), same, card, template(String)
        public var errorDescription: String? {
            switch self {
            case .missing(let n): "The watched folder “\(n)” isn't there."
            case .same: "The watched folder and the destination are the same folder. Choose another destination."
            case .card: "That's a camera's card. Auto Import moves files out of the folder it watches, and photos are never taken off a card: use Import Photos… there."
            case .template(let w): w
            }
        }
    }

    public struct Scan: Sendable {
        public var arrived: [ArrivedPhoto] = []
        public var problems: [ArrivalProblem] = []
        /// Photos in the folder that aren't finished yet.
        public var waiting = 0
    }

    private struct Seen { var stamp: String, since: Date, scans: Int, reported = false }

    public nonisolated let folder: URL
    private var options: ArrivalOptions
    private var recipe: ArrivalRecipe
    private let desk: ArrivalDesk
    private var seen: [String: Seen] = [:]
    /// Files that were copied but couldn't be taken out of the folder: not taken twice.
    private var done: [String: String] = [:]
    private var recovered = false

    /// How long a file has to stay as it is, and after how long an unfinished one is mentioned.
    static let settled = 2.0, late = 30.0

    public init(folder: URL, options: ArrivalOptions, recipe: ArrivalRecipe, desk: ArrivalDesk = ArrivalDesk()) throws {
        if let r = Self.refusal(folder, options) { throw r }
        self.folder = folder; self.options = options; self.recipe = recipe; self.desk = desk
    }

    public func use(_ o: ArrivalOptions, _ r: ArrivalRecipe) throws {
        if let no = Self.refusal(folder, o) { throw no }
        options = o; recipe = r
    }

    /// Why `folder` can't be watched for these options, if it can't.
    public nonisolated static func refusal(_ folder: URL, _ o: ArrivalOptions) -> Refusal? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else { return .missing(folder.lastPathComponent) }
        if SafeFiles.same(folder, o.folder) { return .same }
        if folder.resolvingSymlinksInPath().pathComponents.contains(where: { $0.uppercased() == "DCIM" }) { return .card }
        if let v = (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume, v.path != "/",
           FileManager.default.fileExists(atPath: v.appendingPathComponent("DCIM").path) { return .card }
        return o.naming.problem.map { .template($0) }
    }

    /// The photos lying in `folder` now (Lightroom only watches a folder that's empty to start with).
    public nonisolated static func photos(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(isPhoto).sorted()
    }

    private static func isPhoto(_ name: String) -> Bool {
        let e = (name as NSString).pathExtension.lowercased()
        return !name.hasPrefix(".") && (PhotoScanner.rawExtensions.contains(e) || PhotoScanner.rasterExtensions.contains(e) || PhotoScanner.videoExtensions.contains(e) || ["hif", "heif"].contains(e))
    }

    /// One look at the folder. Called every second or so; `now` is given so tests needn't wait.
    public func scan(now: Date = Date()) async -> Scan {
        var out = Scan()
        if !recovered {
            recovered = true
            let r = await desk.recover(options: options, recipe: recipe)
            out.arrived += r.arrived; out.problems += r.problems
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let listing = PhotoImporter.FolderListing(names)
        var stamps: [String: String] = [:]
        for n in names where !n.hasPrefix(".") {
            let u = folder.appendingPathComponent(n)
            var s = stat()
            guard lstat(u.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, let stamp = SafeFiles.stamp(u) else { continue }
            stamps[n] = stamp
            if var was = seen[n], was.stamp == stamp { was.scans += 1; seen[n] = was } else { seen[n] = Seen(stamp: stamp, since: now, scans: 1) }
        }
        seen = seen.filter { stamps[$0.key] != nil }

        // files of one name go together, the RAW first
        let photos = stamps.keys.filter { Self.isPhoto($0) && done[$0] != stamps[$0] }
        for (_, group) in Dictionary(grouping: photos, by: { ($0 as NSString).deletingPathExtension.lowercased() }).sorted(by: { $0.key < $1.key }) {
            let group = group.sorted { a, b in
                let r = [a, b].map { PhotoScanner.rawExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
                return r[0] == r[1] ? a < b : r[0]
            }
            let sidecars = Dictionary(uniqueKeysWithValues: group.map { ($0, PhotoImporter.sidecars(of: folder.appendingPathComponent($0), in: listing)) })
            let all = Set(group + sidecars.values.flatMap { $0.map(\.lastPathComponent) })
            let quiet = all.allSatisfy { n in seen[n].map { $0.scans > 1 && now.timeIntervalSince($0.since) >= Self.settled } ?? true }
            var unfinished = false
            if quiet {
                for n in group {
                    guard let why = FileWholeness.problem(folder.appendingPathComponent(n)) else { continue }
                    unfinished = true
                    if let s = seen[n], !s.reported, now.timeIntervalSince(s.since) >= Self.late {
                        seen[n]!.reported = true
                        out.problems.append(ArrivalProblem(name: n, words: "\(n) in the watched folder isn't finished or is damaged: \(why). It stays where it is.", kept: folder.appendingPathComponent(n)))
                    }
                }
            }
            guard quiet, !unfinished else { out.waiting += group.count; continue }
            for n in group {
                do { if let a = try await take(n, stamp: stamps[n]!, sidecars: sidecars[n] ?? []) { out.arrived.append(a) } } catch {
                    out.waiting += 1
                    guard seen[n]?.reported == false else { continue }
                    seen[n]!.reported = true
                    out.problems.append(ArrivalProblem(name: n, words: "\(n) couldn't be moved from the watched folder: \(error.localizedDescription) It stays where it is.", kept: folder.appendingPathComponent(n)))
                }
            }
        }
        return out
    }

    private func take(_ name: String, stamp: String, sidecars: [URL]) async throws -> ArrivedPhoto? {
        let from = folder.appendingPathComponent(name)
        guard SafeFiles.stamp(from) == stamp else { return nil }                 // changed or gone since the look: next time
        let date = PhotoImporter.captureDate(from) ?? (try? FileManager.default.attributesOfItem(atPath: from.path))?[.modificationDate] as? Date
        do { return try await desk.file(from, as: name, cameraFolder: "", date: date, options: options, recipe: recipe, sidecars: sidecars) } catch ExclusiveMove.Failure.otherDisk {
            // another disk: a copy that's compared byte for byte, and only then does the original go
            let slot = try await desk.slot(in: options.sessionFolder)
            let copy = slot.appendingPathComponent(ArrivalDesk.comingName(name, size: ArrivalDesk.size(from)))
            try FileManager.default.copyItem(at: from, to: copy)
            guard FileManager.default.contentsEqual(atPath: from.path, andPath: copy.path), SafeFiles.stamp(from) == stamp else {
                try? FileManager.default.removeItem(at: slot)
                throw CocoaError(.fileReadCorruptFile)
            }
            var a = try await desk.file(copy, as: name, cameraFolder: "", date: date, options: options, recipe: recipe, sidecars: sidecars)
            try? FileManager.default.removeItem(at: slot)
            do { try FileManager.default.removeItem(at: from) } catch {
                done[name] = stamp
                a.note = "\(name) was imported, but couldn't be taken out of the watched folder: \(error.localizedDescription)"
            }
            return a
        }
    }

    public func close() async { await desk.close() }
}
