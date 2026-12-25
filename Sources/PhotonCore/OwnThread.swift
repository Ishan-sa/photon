import Foundation

/// A plain thread that runs jobs in order, outside dispatch and Swift concurrency.
///
/// Vision, and Core ML the first time a model runs on the GPU, hand parts of their work to
/// dispatch and block until it's done. Called from Swift concurrency's workers (one per core),
/// those parts need a free worker too: once every worker is inside such a call, or waiting for one,
/// nothing can finish and the app freezes for good. Measured on a 12-core Mac with every worker
/// busy: calling them directly, under a lock or on a serial queue hung every time, while on a
/// plain thread all the calls finished.
final class OwnThread: Thread, @unchecked Sendable {
    static let vision = OwnThread("photon.vision")
    /// Reading text, apart from `vision`: see `VisionTurn.readText`.
    static let text = OwnThread("photon.text")
    static let subject = OwnThread("photon.subject")
    static let lama = OwnThread("photon.lama")

    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    init(_ name: String) {
        super.init()
        self.name = name
        stackSize = 8 << 20                     // a dispatch worker's 512 KB is tight for these frameworks
        qualityOfService = .userInitiated
        start()
    }

    override func main() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool(invoking: job)
        }
    }

    /// Runs `job` on this thread and waits for it. From this thread itself, runs it at once.
    func sync<T>(_ job: @escaping () throws -> T) throws -> T {
        if Thread.current === self { return try job() }
        var result: Result<T, Error>?
        let done = DispatchSemaphore(value: 0)
        condition.lock()
        jobs.append { result = Result { try job() }; done.signal() }
        condition.signal()
        condition.unlock()
        done.wait()
        return try result!.get()
    }

    /// Runs `job` on this thread. The caller's worker is free meanwhile.
    func run<T>(_ job: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            condition.lock()
            jobs.append { c.resume(with: Result { try job() }) }
            condition.signal()
            condition.unlock()
        }
    }

    /// `DispatchQueue.concurrentPerform` on plain threads, for work that may block on dispatch.
    static func perform(iterations n: Int, _ body: @escaping @Sendable (Int) -> Void) {
        let group = DispatchGroup()
        for i in 0..<n {
            group.enter()
            let t = Thread { autoreleasepool { body(i) }; group.leave() }
            t.stackSize = 8 << 20
            t.qualityOfService = .userInitiated
            t.start()
        }
        group.wait()
    }
}
