import Foundation
import Vision

/// Runs every Vision request on one thread of its own.
///
/// Vision hands parts of a request to dispatch queues and blocks until they finish. Called from
/// Swift concurrency's workers (there is one per core), those parts need a free worker too: once
/// every worker is inside a Vision call, or waiting for one, nothing can finish and the app
/// freezes for good. Measured on a 12-core Mac with 36 calls from tasks: calling Vision directly,
/// under a lock, or on a serial queue hung every time; on a plain thread they took a second.
/// Requests run one after another, which costs little: they share one GPU and Neural Engine.
///
/// Every Vision call in Photon goes through here (`everyVisionCallUsesItsThread` checks the source).
enum VisionTurn {
    private final class Worker: Thread, @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [() -> Void] = []

        override init() {
            super.init()
            name = "photon.vision"
            stackSize = 8 << 20                     // a dispatch worker's 512 KB is tight for Vision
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

        func run(_ job: @escaping () -> Void) {
            let done = DispatchSemaphore(value: 0)
            condition.lock()
            jobs.append { job(); done.signal() }
            condition.signal()
            condition.unlock()
            done.wait()
        }
    }

    private static let worker = Worker()

    static func perform(_ requests: [VNRequest], on handler: VNImageRequestHandler) throws {
        if Thread.current === worker { return try handler.perform(requests) }
        nonisolated(unsafe) var failure: Error?
        worker.run { do { try handler.perform(requests) } catch { failure = error } }
        if let failure { throw failure }
    }
}
