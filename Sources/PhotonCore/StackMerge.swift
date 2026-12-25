import Foundation

/// Photo Merge ▸ HDR on many stacks at once: each selected stack becomes one HDR photo, on top of
/// its stack. One stack after another, so the memory it takes is one merge's however many there are.
public enum StackMerge {
    /// One stack to merge.
    public struct Job: Sendable, Equatable, Identifiable {
        /// The stack's id.
        public var id: String
        /// The photos that go in, in name order.
        public var sources: [URL]
        /// Everything in the stack (virtual copies too), for the result to go on top of.
        public var members: [URL]
        /// The result it has already, if any.
        public var merged: URL?
        /// What people call it: its first photo's name, and how many.
        public var name: String { (sources.first ?? members.first).map { VirtualCopy.master(of: $0).lastPathComponent } ?? "" }
        public init(id: String, sources: [URL], members: [URL], merged: URL? = nil) { self.id = id; self.sources = sources; self.members = members; self.merged = merged }
    }

    /// A photo of the library, as the plan needs it.
    public struct Photo: Sendable {
        public var item: PhotoItem
        public var stack: PhotoStack?
        public init(item: PhotoItem, stack: PhotoStack?) { self.item = item; self.stack = stack }
    }

    public enum Outcome: Sendable {
        case merged(PhotoMerge.Output)
        case skipped(String)
        case failed(String)
    }

    public struct Result: Sendable, Identifiable {
        public var job: Job
        public var outcome: Outcome
        public var id: String { job.id }
        public var output: URL? { if case .merged(let o) = outcome { o.url } else { nil } }
        /// Why there's no new photo.
        public var reason: String? { switch outcome { case .merged: nil; case .skipped(let s), .failed(let s): s } }
        public var failed: Bool { if case .failed = outcome { true } else { false } }
    }

    /// The stacks `selected` photos are in, whole, in the photos' order. A photo in no stack (or
    /// alone in one) isn't part of any.
    public static func jobs(selected: Set<URL>, photos: [Photo]) -> [Job] {
        var members: [String: [PhotoItem]] = [:], order: [String] = []
        let wanted = Set(photos.filter { selected.contains($0.item.id) }.compactMap { $0.stack?.id })
        for p in photos {
            guard let s = p.stack, wanted.contains(s.id) else { continue }
            if members[s.id] == nil { order.append(s.id) }
            members[s.id, default: []].append(p.item)
        }
        return order.compactMap { id in members[id]!.count > 1 ? job(id, members[id]!) : nil }
    }

    /// What of a stack goes into its merge: each photo once, without earlier merges and Enhance results.
    static func job(_ id: String, _ items: [PhotoItem]) -> Job {
        var seen = Set<URL>()
        let photos = items.map(\.master).filter { seen.insert($0).inserted }
        let dngs = photos.filter { $0.pathExtension.lowercased() == "dng" }
        let merged = dngs.filter(LinearDNG.isMerged), made = Set(merged + dngs.filter(PhotoStacks.isEnhanced))
        let sources = photos.filter { !made.contains($0) && !PhotoScanner.isVideo($0) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return Job(id: id, sources: sources, members: items.map(\.id), merged: merged.first ?? earlier(sources))
    }

    /// A merge of these photos made without Create Stack: it has the name theirs would get.
    static func earlier(_ sources: [URL]) -> URL? {
        guard let first = sources.first else { return nil }
        let u = first.deletingLastPathComponent().appendingPathComponent(first.deletingPathExtension().lastPathComponent + PhotoMergeKind.hdr.suffix + ".dng")
        return LinearDNG.isMerged(u) ? u : nil
    }

    /// Merges one after another. `again`: also the stacks that have a merge already (their new one
    /// goes on top of it). A stack that can't be merged is reported and the rest go on; `cancelled`
    /// is looked at between the steps of each. `finished` is called after each stack.
    public static func run(_ jobs: [Job], options: HDRMergeOptions, again: Bool = false, cancelled: @escaping @Sendable () -> Bool = { false },
                           started: (Int, Job) -> Void = { _, _ in }, finished: (Result) -> Void = { _ in }) -> [Result] {
        var out: [Result] = []
        for (n, job) in jobs.enumerated() {
            if cancelled() { break }
            started(n, job)
            let r: Outcome? = autoreleasepool { merge(job, options: options, again: again, cancelled: cancelled) }
            guard let r else { break }                                              // cancelled in the middle: nothing was written
            let result = Result(job: job, outcome: r)
            out.append(result)
            finished(result)
        }
        return out
    }

    /// nil when it was cancelled.
    private static func merge(_ job: Job, options: HDRMergeOptions, again: Bool, cancelled: () -> Bool) -> Outcome? {
        guard job.sources.count > 1 else { return .failed("It has only one photo to merge.") }
        // two runs at once (the app and photon-cli, or the same stacks twice) don't both merge it
        return FileLock.hold(job.sources[0], kind: "hdr-merge", wait: 600) { () -> Outcome? in
            let had = (job.merged.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) ? job.merged : earlier(job.sources)
            if let had, !again { return .skipped("Already merged: \(had.lastPathComponent).") }
            if let gone = job.sources.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
                return .failed("\(gone.lastPathComponent) isn't there any more.")
            }
            do {
                if let why = try unfit(job.sources) { return .failed(why) }
                var o = options
                o.createStack = false                                               // it goes on top of the stack it came from
                let made = try PhotoMerge.mergeHDR(job.sources, options: o, cancelled: cancelled)
                do { try putOnTop(made.url, of: job) } catch { return .failed("Merged as \(made.url.lastPathComponent), but it couldn't be put in the stack: \(error.localizedDescription)") }
                return .merged(made)
            } catch PhotoMergeError.cancelled {
                return nil
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// Why these photos aren't one bracket: all of one exposure, say (a burst, or a stack made by time).
    static func unfit(_ urls: [URL]) throws -> String? {
        let evs = try urls.map { u -> Double? in try autoreleasepool { try MergeSource(url: u).exposureEV } }.compactMap { $0 }
        guard evs.count == urls.count, evs.max()! - evs.min()! < 0.15 else { return nil }
        return "The photos all have the same exposure."
    }

    /// The result on top of the stack, which stays folded or open as it was.
    static func putOnTop(_ made: URL, of job: Job) throws {
        var open = true, there = false
        for u in job.members {
            try FileLock.hold(Sidecar.url(for: u)) {
                var m = LibraryMetadataXMP.shown(for: u)
                if m.stack?.collapsed == true { open = false }
                // a photo taken out of the stack meanwhile stays out
                guard let s = m.stack, s.id == job.id else { return }
                there = true
                guard s.top else { return }
                m.stack?.top = false
                try Sidecar.saveMetadata(m, for: u)
            }
        }
        guard there else { return }                                                     // a collection's stack: only the collection has it
        try FileLock.hold(Sidecar.url(for: made)) {
            var m = LibraryMetadataXMP.shown(for: made)
            m.stack = PhotoStack(id: job.id, top: true, collapsed: !open)
            try Sidecar.saveMetadata(m, for: made)
        }
    }

    /// "12 merged, 2 already merged, 1 failed".
    public static func summary(_ r: [Result], of total: Int) -> String {
        let done = r.filter { $0.output != nil }.count, failed = r.filter(\.failed).count, skipped = r.count - done - failed
        return ["\(done) stack\(done == 1 ? "" : "s") merged", skipped > 0 ? "\(skipped) already merged" : nil, failed > 0 ? "\(failed) failed" : nil,
                r.count < total ? "\(total - r.count) not started" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}
