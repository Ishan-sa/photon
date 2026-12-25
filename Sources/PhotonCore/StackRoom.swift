import Foundation

/// Room on the stack for work that goes into itself: groups in groups, documents in documents.
///
/// The main thread has 8 MB, but a dispatch or Swift concurrency worker only 512 KB, and running out of it
/// ends the app. Asked before each step down, this goes on to a thread of its own once little is left.
enum StackRoom {
    /// What one step of drawing has to have left: far more than it takes with everything it calls.
    static let step = 256 << 10
    /// What reading or writing a whole document takes, which can't be asked at each step.
    static let document = 4 << 20
    static let size = 64 << 20                 // only what's used of it takes memory

    /// The bytes left on this thread's stack.
    static var left: Int {
        let me = pthread_self()
        let bottom = Int(bitPattern: pthread_get_stackaddr_np(me)) - pthread_get_stacksize_np(me)      // (it's given by its top)
        return withUnsafeTemporaryAllocation(byteCount: 16, alignment: 16) { Int(bitPattern: $0.baseAddress!) - bottom }
    }

    /// Runs `body` here when `need` bytes are left, and otherwise on a thread that has them, and waits for it.
    static func with<T>(_ need: Int = step, _ body: () throws -> T) rethrows -> T {
        left < need ? try aside(body) : try body()
    }

    /// Runs `body` on a plain thread of its own and waits for it: for the system's encoders and readers, which block
    /// until dispatch has done parts of their work. See `OwnThread` for what that does on Swift concurrency's workers;
    /// unlike there, several can go at once. The main thread isn't one of those, and does it itself.
    static func offWorkers<T>(_ body: () throws -> T) rethrows -> T {
        Thread.isMainThread || Thread.current.name == name ? try body() : try aside(body)
    }

    private static let name = "photon.aside"

    private static func aside<T>(_ body: () throws -> T) rethrows -> T {
        func run(_ body: () throws -> T) -> Result<T, Error> {
            // what a task has set for itself isn't seen on another thread
            let plugIns = PlugInLibrary.override, grayscale = PSDEffects.grayscale, engines = EngineScope.current
            let models = NeuralModels.scoped, locks = FileLock.held
            return withoutActuallyEscaping(body) { body in
                nonisolated(unsafe) var job: (() throws -> T)? = body
                nonisolated(unsafe) var made: Result<T, Error>?
                let done = DispatchSemaphore(value: 0)
                let t = Thread {
                    autoreleasepool {
                        made = PlugInLibrary.$override.withValue(plugIns) { PSDEffects.$grayscale.withValue(grayscale) {
                            EngineScope.$current.withValue(engines) { NeuralModels.$scoped.withValue(models) {
                                FileLock.$held.withValue(locks) { Result { try job!() } }
                            } }
                        } }
                    }
                    job = nil                  // let go of before the caller goes on: it isn't to outlive this call
                    done.signal()
                }
                t.name = name
                t.stackSize = size
                t.qualityOfService = Thread.isMainThread ? .userInteractive : .userInitiated
                t.start()
                done.wait()
                return made!
            }
        }
        func rethrow(_ r: Result<T, Error>, _ body: () throws -> T) rethrows -> T {
            switch r {
            case .success(let v): return v
            case .failure(let e): return try { (_: () throws -> T) throws -> T in throw e }(body)
            }
        }
        return try rethrow(run(body), body)
    }
}
