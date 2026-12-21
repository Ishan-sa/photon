import Darwin
import Foundation

/// Hands memory the allocator is keeping back to the system. After a 100 MP document closes or
/// a gigabyte-sized PSD is written, its freed buffers stayed in the process as empty
/// "Malloc Large" regions (over a gigabyte that never came back); asking the allocator for
/// pressure relief returns them.
public enum MemoryRelief {
    private static let queue = DispatchQueue(label: "photon.memory-relief", qos: .utility)
    nonisolated(unsafe) private static var pending = false
    private static let lock = NSLock()

    /// Shortly, off the main thread (once the closed document's objects are gone); several asks
    /// close together make one pass.
    public static func soon(after seconds: Double = 0.5) {
        lock.lock()
        defer { lock.unlock() }
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + seconds) {
            lock.lock(); pending = false; lock.unlock()
            now()
        }
    }

    /// Returns the free memory now; the bytes given back.
    @discardableResult public static func now() -> Int {
        Int(malloc_zone_pressure_relief(nil, 0))
    }
}
