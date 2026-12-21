import Foundation

/// An NSCache that never loses what's in use.
///
/// When macOS is short of memory, NSCache drops everything, and keeps dropping each new object the
/// moment it goes in. A slider drag then re-developed the photo (or ran an AI mask's detection again)
/// on every step, which costs far more than the memory it saves. So the most recently used objects
/// are also held here, up to `keepCost` bytes and `keepCount` objects (always at least the newest);
/// everything older is NSCache's to drop.
final class WorkingSetCache<Key: NSObject, Value: AnyObject>: @unchecked Sendable {
    private let older = NSCache<Key, Value>()
    private let lock = NSLock()
    private struct Kept { let value: Value; let cost: Int; var used: UInt64 }
    private var kept: [Key: Kept] = [:]
    private var keptCost = 0
    private var clock: UInt64 = 0
    private let keepCost: Int
    private let keepCount: Int

    /// `costLimit` / `countLimit` are NSCache's (0 = none).
    init(countLimit: Int = 0, costLimit: Int = 0, keepCount: Int, keepCost: Int = .max) {
        older.countLimit = countLimit
        older.totalCostLimit = costLimit
        self.keepCount = max(1, keepCount)
        self.keepCost = keepCost
    }

    func object(forKey key: Key) -> Value? {
        lock.lock(); defer { lock.unlock() }
        clock += 1
        if let k = kept[key] { kept[key]?.used = clock; return k.value }
        return older.object(forKey: key)
    }

    func setObject(_ value: Value, forKey key: Key, cost: Int = 0) {
        older.setObject(value, forKey: key, cost: cost)
        lock.lock(); defer { lock.unlock() }
        clock += 1
        if let was = kept.removeValue(forKey: key) { keptCost -= was.cost }
        kept[key] = Kept(value: value, cost: cost, used: clock)
        keptCost += cost
        while kept.count > 1, kept.count > keepCount || keptCost > keepCost,
              let oldest = kept.min(by: { $0.value.used < $1.value.used }) {
            kept.removeValue(forKey: oldest.key)
            keptCost -= oldest.value.cost
        }
    }

    func removeObject(forKey key: Key) {
        older.removeObject(forKey: key)
        lock.lock(); defer { lock.unlock() }
        if let was = kept.removeValue(forKey: key) { keptCost -= was.cost }
    }

    func removeAllObjects() {
        older.removeAllObjects()
        lock.lock(); defer { lock.unlock() }
        kept = [:]; keptCost = 0
    }

    /// What macOS does when memory is short (for tests).
    func dropLikeLowMemory() { older.removeAllObjects() }
}
