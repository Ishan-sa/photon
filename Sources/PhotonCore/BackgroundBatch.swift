import Foundation

/// Per-item work over a long list (thumbnails, capture dates, edited badges for thousands of
/// photos) done a few at a time off the main thread, with the results handed over in batches:
/// the main thread then updates once per batch instead of once per photo, which is what kept
/// a 5,000-photo folder's Grid busy redrawing for over a minute.
public enum BackgroundBatch {
    /// Runs `work` on each input, `concurrency` at a time, and passes the non-nil results to
    /// `deliver` in batches: when `maxBatch` are waiting or `interval` seconds passed since the
    /// last batch, and once more at the end. Stops starting new work once `cancelled()` is true
    /// (nothing more is delivered then).
    public static func run<In: Sendable, Out: Sendable>(
        _ inputs: [In], concurrency: Int = defaultConcurrency, interval: Double = 0.1, maxBatch: Int = 256,
        cancelled: @escaping @Sendable () -> Bool = { false },
        work: @escaping @Sendable (In) -> Out?,
        deliver: @Sendable ([Out]) async -> Void
    ) async {
        guard !inputs.isEmpty else { return }
        var pending: [Out] = []
        var last = Date()
        await withTaskGroup(of: Out?.self) { group in
            var next = 0
            func add() {
                guard next < inputs.count, !cancelled() else { return }
                let item = inputs[next]
                next += 1
                group.addTask { autoreleasepool { work(item) } }
            }
            for _ in 0..<max(1, concurrency) { add() }
            for await r in group {
                if let r { pending.append(r) }
                add()
                if !pending.isEmpty, pending.count >= maxBatch || Date().timeIntervalSince(last) >= interval {
                    if cancelled() { pending = []; continue }
                    await deliver(pending)
                    pending = []
                    last = Date()
                }
            }
        }
        if !pending.isEmpty, !cancelled() { await deliver(pending) }
    }

    /// Half the cores (at least 2, at most 6): fast, and leaves room for the window and the GPU.
    public static var defaultConcurrency: Int { min(6, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) }
}

/// A counter that work started off the main thread checks to know it's still wanted (a new
/// folder opened bumps it, and the old folder's work stops).
public final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    public init() {}
    public var current: Int { lock.lock(); defer { lock.unlock() }; return value }
    @discardableResult public func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

/// Keys in the order they were last used, for caches that keep only the most recent ones.
public struct RecentKeys<Key: Hashable> {
    private var stamps: [Key: Int] = [:]
    private var clock = 0
    public init() {}

    public var count: Int { stamps.count }

    /// `key` was used now.
    public mutating func touch(_ key: Key) {
        clock += 1
        stamps[key] = clock
    }

    public mutating func remove(_ key: Key) { stamps[key] = nil }
    public mutating func removeAll() { stamps = [:]; clock = 0 }

    /// Takes out and returns the least recently used keys beyond `limit` (oldest first).
    public mutating func trim(to limit: Int) -> [Key] {
        guard stamps.count > limit else { return [] }
        let old = stamps.sorted { $0.value < $1.value }.prefix(stamps.count - max(0, limit)).map(\.key)
        for k in old { stamps[k] = nil }
        return old
    }
}

/// A number of goes to share out between workers.
public final class Countdown: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    public init(_ n: Int) { left = n }
    /// True while there are any left, taking one.
    public func take() -> Bool { lock.withLock { guard left > 0 else { return false }; left -= 1; return true } }
}
