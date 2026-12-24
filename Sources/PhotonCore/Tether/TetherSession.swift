import Foundation
import Observation

/// One tethered session: every frame the camera takes is copied to the session's folder, named, marked and
/// handed on. Files are only ever copied from the camera. When the cable goes, what hadn't come yet is
/// remembered and fetched when the camera is back.
@MainActor @Observable public final class TetherSession {
    public enum State: Equatable, Sendable { case connecting, ready, lost, ended }

    public private(set) var state = State.connecting
    public private(set) var cameraID: String
    public private(set) var cameraName: String
    public private(set) var canTrigger: Bool
    public private(set) var settings: TetherSettings
    /// The frames after these are filed with what they say now.
    public var options: ArrivalOptions
    public var recipe: ArrivalRecipe
    /// The file coming over, and how many wait behind it.
    public private(set) var receiving: String?
    public var waiting: Int { queue.count }
    public private(set) var arrived: [ArrivedPhoto] = []
    public private(set) var frames = 0
    public private(set) var problems: [ArrivalProblem] = []
    /// Announced by the camera and not here.
    public private(set) var missing: [TetherFile] = []
    /// Photos that were on the card before, which stay there.
    public private(set) var leftOnCard = 0

    @ObservationIgnored public var onArrived: ((ArrivedPhoto) -> Void)?
    @ObservationIgnored public var onProblem: ((String) -> Void)?
    @ObservationIgnored public var retryDelay = 0.5

    private struct Job { var file: TetherFile, options: ArrivalOptions, recipe: ArrivalRecipe }
    private var queue: [Job] = []
    @ObservationIgnored private var jobs: [String: Job] = [:]           // the missing ones', by key
    @ObservationIgnored private var camera: any TetherCamera
    @ObservationIgnored private let desk: ArrivalDesk
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var seen: Set<String> = []              // handles, for as long as it's plugged in
    @ObservationIgnored private var newest: Date?
    @ObservationIgnored private var baseline = false

    public init(camera: any TetherCamera, options: ArrivalOptions, recipe: ArrivalRecipe = ArrivalRecipe(), desk: ArrivalDesk = ArrivalDesk()) {
        self.camera = camera; self.options = options; self.recipe = recipe; self.desk = desk
        cameraID = camera.id; cameraName = camera.name; canTrigger = camera.canTrigger; settings = camera.settings
    }

    public func start() {
        let o = options, r = recipe
        run {
            let left = await self.desk.recover(options: o, recipe: r)
            left.arrived.forEach(self.took)
            left.problems.forEach(self.report)
        }
        listen()
    }

    private func listen() {
        state = .connecting
        camera.onEvent = { [weak self] e in self?.handle(e) }
        camera.connect()
    }

    /// The camera is back (or another one was picked, its card then left as it is).
    public func reconnect(_ c: any TetherCamera) {
        guard state != .ended else { return }
        camera.onEvent = nil
        if c !== camera { camera.disconnect() }
        if c.id != cameraID { baseline = false }
        camera = c
        cameraID = c.id; cameraName = c.name; canTrigger = c.canTrigger; settings = c.settings
        seen = []
        listen()
    }

    private func handle(_ e: TetherEvent) {
        guard state != .ended else { return }
        switch e {
        case .ready(let there): ready(there)
        case .added(let new): add(new.filter { seen.insert($0.id).inserted })
        case .settings(let s): settings = s
        case .capabilities: canTrigger = camera.canTrigger
        case .gone:
            state = .lost
            settings = TetherSettings()
            queue.forEach { miss($0) }
            queue = []
        case .failed(let words):
            state = .lost
            queue.forEach { miss($0) }
            queue = []
            onProblem?(words)
        }
    }

    private func ready(_ there: [TetherFile]) {
        state = .ready
        canTrigger = camera.canTrigger; settings = camera.settings
        seen.formUnion(there.map(\.id))
        guard baseline else {
            baseline = true
            leftOnCard = there.count
            there.forEach(note)
            return
        }
        // back again: first what was on its way, then what was taken while it was out
        var rest = Dictionary(grouping: there, by: \.key)
        var again: [Job] = []
        for f in missing {
            guard let now = rest[f.key]?.popLast(), var j = jobs.removeValue(forKey: f.key) else { continue }
            j.file = now
            again.append(j)
        }
        let back = Set(again.map(\.file.key))
        missing.removeAll { back.contains($0.key) }
        let unknown = there.filter { !known.contains($0.key) }
        let fresh = unknown.filter { f in newest.map { n in f.date.map { $0 >= n } ?? true } ?? true }
        leftOnCard = unknown.count - fresh.count
        queue += again
        add(fresh)
    }

    private func note(_ f: TetherFile) {
        known.insert(f.key)
        if let d = f.date { newest = max(newest ?? d, d) }
    }

    private func add(_ files: [TetherFile]) {
        files.forEach(note)
        // a frame's RAW before its JPEG, the frames in the order they came
        var order: [String: Int] = [:]
        for f in files where order[f.frame] == nil { order[f.frame] = order.count }
        func rank(_ i: Int) -> (Int, Int, Int) { (order[files[i].frame]!, PhotoScanner.rawExtensions.contains((files[i].name as NSString).pathExtension.lowercased()) ? 0 : 1, i) }
        queue += files.indices.sorted { rank($0) < rank($1) }.map { Job(file: files[$0], options: options, recipe: recipe) }
        pump()
    }

    private func miss(_ j: Job, first: Bool = false) {
        jobs[j.file.key] = j
        if !missing.contains(where: { $0.key == j.file.key }) { missing.insert(j.file, at: first ? 0 : missing.count) }
    }

    /// Asks once more for what's missing (a full disk was emptied, say).
    public func fetchMissing() {
        guard state == .ready else { return }
        queue += missing.compactMap { jobs.removeValue(forKey: $0.key) }
        missing = []
        pump()
    }

    // MARK: Copying

    private func run(_ body: @escaping @MainActor () async -> Void) {
        let before = work
        work = Task { await before?.value; await body() }
    }

    private func pump() { run { while !self.queue.isEmpty { await self.fetch(self.queue.removeFirst()) } } }

    private func fetch(_ j: Job) async {
        receiving = j.file.name
        defer { receiving = nil }
        let camera = camera, session = j.options.sessionFolder
        var last = "", came: URL?
        for attempt in 1...3 {
            guard state != .lost else { return miss(j, first: true) }
            if attempt > 1 { try? await Task.sleep(for: .seconds(retryDelay)) }
            do {
                let slot = try await desk.slot(in: session)
                came = nil
                let f = try await camera.download(j.file, into: slot, as: ArrivalDesk.comingName(j.file.name, size: j.file.size))
                came = f
                let size = j.file.size
                let wrong = await Task.detached { () -> String? in
                    let n = ArrivalDesk.size(f)
                    if size > 0, n != size { return "only \(ByteCountFormatter.string(fromByteCount: max(n, 0), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) came over" }
                    return FileWholeness.problem(f)
                }.value
                if let wrong {
                    last = wrong
                    if attempt < 2 { continue }
                    let kept = try await desk.aside(f, name: j.file.name, in: session)
                    await desk.clear(slot, of: j.file)
                    return report(ArrivalProblem(name: j.file.name, words: "\(j.file.name) arrived damaged (\(wrong)), twice. It's in “\(ArrivalDesk.asideName)”, and the camera still has its own.", kept: kept))
                }
                took(try await desk.file(f, as: j.file.name, cameraFolder: j.file.folder, date: j.file.date, options: j.options, recipe: j.recipe))
                await desk.clear(slot, of: j.file)
                return
            } catch TetherFailure.disconnected {
                if state == .ready { handle(.gone) }
                return miss(j, first: true)
            } catch { last = error.localizedDescription }
        }
        miss(j)
        report(ArrivalProblem(name: j.file.name, words: "\(j.file.name) couldn't be copied: \(last)", kept: came))
    }

    private func took(_ a: ArrivedPhoto) {
        arrived.append(a)
        if a.isNewFrame { frames += 1 }
        if let n = a.note { onProblem?(n) }
        onArrived?(a)
    }

    private func report(_ p: ArrivalProblem) { problems.append(p); onProblem?(p.words) }

    /// Waits until nothing is on its way.
    public func settle() async {
        while let w = work { await w.value; if work == w { work = nil } }
    }

    // MARK: What the bar does

    public func takePicture() async throws {
        guard state == .ready else { throw TetherFailure.disconnected }
        guard canTrigger else { throw TetherFailure.cannotTrigger }
        try await camera.takePicture()
    }

    /// New Shot…: the frames after this one go in a folder of this name.
    public func newShot(_ name: String) { options.segmentByShots = true; options.shot = name }

    /// Which files didn't come, in a sentence; nil when they all did.
    public var missingWords: String? {
        guard !missing.isEmpty else { return nil }
        let names = missing.prefix(4).map(\.name).formatted(.list(type: .and)), more = missing.count - 4
        let which = more > 0 ? missing.prefix(4).map(\.name).joined(separator: ", ") + " and \(more) more" : names
        return "\(which) \(missing.count == 1 ? "hasn't" : "haven't") arrived. " + (state == .lost ? "Connect the camera again and Photon fetches \(missing.count == 1 ? "it" : "them")." : "The camera still has \(missing.count == 1 ? "it" : "them").")
    }

    public struct Summary: Equatable, Sendable {
        public var frames: Int, files: Int
        public var missing: [String]
        public var problems: [String]
        public var folder: URL
    }

    /// Takes in what's on its way, lets the camera go and tidies up.
    @discardableResult
    public func end() async -> Summary {
        await settle()
        state = .ended
        camera.onEvent = nil
        camera.disconnect()
        await desk.close()
        return Summary(frames: frames, files: arrived.count, missing: missing.map(\.name), problems: problems.map(\.words), folder: options.sessionFolder)
    }
}

extension ArrivalDesk {
    /// The file is in its place: its slot goes, and what earlier tries for it left.
    func clear(_ slot: URL, of file: TetherFile) {
        let name = Self.comingName(file.name, size: file.size), all = slot.deletingLastPathComponent()
        for s in (try? FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? [] {
            let old = s.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: old.path) { try? FileManager.default.removeItem(at: s) }
        }
        try? FileManager.default.removeItem(at: slot)
    }
}
