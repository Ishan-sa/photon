import Foundation

// Big scratch buffers in their own anonymous mappings (the PSD writer's channels, the PNG
// writer's rows). From malloc, buffers of hundreds of megabytes went onto the allocator's
// reclaim list when freed and stayed in the process's footprint for a long while (after a
// 100 MP PSD export, ~2 GB); a mapping goes back to the system the moment it is freed.

/// `count` zeroed elements in a mapping (rendered rows: 50–400 MB each).
struct MappedRows<T> {
    let bytes = MappedBytes()
    let count: Int
    init(count: Int) {
        self.count = count
        bytes.resize(to: max(1, count * MemoryLayout<T>.stride))
    }
    var raw: UnsafeMutableRawPointer { UnsafeMutableRawPointer(bytes.base!) }
    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R {
        try body(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: count))
    }
}

/// A growable byte buffer in its own anonymous mapping, unmapped when freed.
final class MappedBytes {
    private(set) var base: UnsafeMutablePointer<UInt8>?
    private(set) var capacity = 0
    private(set) var count = 0

    init() {}
    deinit { if let base { munmap(base, capacity) } }

    static let page = Int(getpagesize())

    /// Room for at least `n` bytes in all (address space only until written).
    func reserve(_ n: Int) {
        guard n > capacity else { return }
        let cap = (n + Self.page - 1) / Self.page * Self.page
        let p = mmap(nil, cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let p, p != MAP_FAILED else { fatalError("Out of address space (\(cap) bytes)") }
        let np = p.assumingMemoryBound(to: UInt8.self)
        if let base {
            np.update(from: base, count: count)
            munmap(base, capacity)
        }
        base = np
        capacity = cap
    }

    func append(_ p: UnsafePointer<UInt8>, _ n: Int) {
        guard n > 0 else { return }
        if count + n > capacity { reserve(max(count + n, capacity * 2, 1 << 16)) }
        (base! + count).update(from: p, count: n)
        count += n
    }

    /// `n` bytes in all, zero beyond what was written (a fresh mapping is zero-filled).
    func resize(to n: Int) {
        reserve(n)
        count = n
    }

    /// Lets `body` write up to `max` bytes at the end; it returns how many it wrote.
    func append(upTo max: Int, _ body: (UnsafeMutablePointer<UInt8>) -> Int) {
        if count + max > capacity { reserve(Swift.max(count + max, capacity * 2, 1 << 16)) }
        let n = body(base! + count)
        precondition(n >= 0 && n <= max)
        count += n
    }

    func append(_ bytes: [UInt8]) { bytes.withUnsafeBufferPointer { if let b = $0.baseAddress { append(b, $0.count) } } }

    func append(_ other: MappedBytes) { if let b = other.base { append(b, other.count) } }

    /// Row byte counts, 2 bytes each, or 4 in a PSB.
    func counts(_ c: [UInt32], wide: Bool) {
        for k in c {
            if wide { u16(UInt16(truncatingIfNeeded: k >> 16)) }
            u16(UInt16(truncatingIfNeeded: k))
        }
    }

    func u16(_ v: UInt16) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { append($0.baseAddress!.assumingMemoryBound(to: UInt8.self), 2) }
    }

    /// The bytes as `Data`, without copying: the `Data` owns the mapping from now on (this
    /// buffer is left empty).
    func data() -> Data {
        guard let b = base, count > 0 else { return Data() }
        let cap = capacity
        base = nil; capacity = 0
        let n = count
        count = 0
        return Data(bytesNoCopy: b, count: n, deallocator: .custom { p, _ in munmap(p, cap) })
    }
}
