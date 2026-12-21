import Darwin
import Foundation

/// A sampling profiler of the main thread, inside the app, for the perf harness
/// (`--perf-sample out.txt` with a `--perf-` run): every millisecond a background thread stops the
/// main thread, walks its frame pointers and lets it go on. At the end it writes how often each
/// return address was on the stack (inclusive) and at the top (self), with the image it's in and
/// its offset there, for `atos -o <binary> -l <load address>` to name. Used where `sample` can't
/// attach.
final class PerfSampler: @unchecked Sendable {
    static let shared = PerfSampler()

    private var main: thread_act_t = 0
    private let lock = NSLock()
    private var running = false
    /// Samples are taken only while this is on (the phases asked for).
    var active: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _active }
        set { lock.lock(); _active = newValue; lock.unlock() }
    }
    private var _active = false
    /// address → samples it was on the stack in; address → samples it was the top frame in
    private var inclusive: [UInt: Int] = [:]
    private var top: [UInt: Int] = [:]
    /// Whole stacks (innermost first) by samples, for the folded report.
    private var stacks: [[UInt]: Int] = [:]
    private var total = 0

    /// Call on the main thread.
    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        main = mach_thread_self()
        running = true
        Thread.detachNewThread { [self] in loop() }
    }

    private func loop() {
        let cap = 256
        let buf = UnsafeMutablePointer<UInt>.allocate(capacity: cap)
        while true {
            lock.lock(); let on = running, sampling = _active; lock.unlock()
            guard on else { break }
            guard sampling else { usleep(2000); continue }
            let n = capture(into: buf, capacity: cap)
            if n > 0 {
                lock.lock()
                total += 1
                top[buf[0], default: 0] += 1
                var seen = Set<UInt>()
                for i in 0..<n where seen.insert(buf[i]).inserted { inclusive[buf[i], default: 0] += 1 }
                stacks[Array(UnsafeBufferPointer(start: buf, count: n)), default: 0] += 1
                lock.unlock()
            }
            usleep(1000)
        }
        buf.deallocate()
    }

    /// The main thread's stack (return addresses), without allocating while it's stopped.
    private func capture(into buf: UnsafeMutablePointer<UInt>, capacity: Int) -> Int {
        guard thread_suspend(main) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(main) }
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let kr = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(main, ARM_THREAD_STATE64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let mask: UInt = 0x0000_007F_FFFF_FFFF          // strip pointer authentication bits
        var n = 0
        buf[n] = UInt(state.__pc) & mask; n += 1
        buf[n] = UInt(state.__lr) & mask; n += 1
        var fp = UInt(state.__fp)
        var pair: (UInt, UInt) = (0, 0)
        while fp != 0, n < capacity {
            var size: mach_vm_size_t = 0
            let ok = withUnsafeMutablePointer(to: &pair) {
                mach_vm_read_overwrite(mach_task_self_, mach_vm_address_t(fp), 16, mach_vm_address_t(UInt(bitPattern: $0)), &size)
            }
            guard ok == KERN_SUCCESS, size == 16 else { break }
            let ret = pair.1 & mask
            if ret == 0 { break }
            buf[n] = ret; n += 1
            guard pair.0 > fp else { break }               // the stack grows down: callers are higher
            fp = pair.0
        }
        return n
        #else
        return 0
        #endif
    }

    /// Writes the report: the top addresses by inclusive and by self samples.
    func write(to url: URL, limit: Int = 400) {
        lock.lock(); running = false
        let inc = inclusive, tops = top, total = total
        lock.unlock()
        var lines = ["samples \(total)"]
        func describe(_ a: UInt) -> String {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: a), &info) != 0 else { return String(format: "0x%lx ?", a) }
            let image = info.dli_fname.map { String(cString: $0) } ?? "?"
            let base = UInt(bitPattern: info.dli_fbase)
            let sym = info.dli_sname.map { String(cString: $0) } ?? "?"
            return String(format: "0x%lx %@ load=0x%lx %@", a, (image as NSString).lastPathComponent, base, sym)
        }
        lines.append("== inclusive")
        for (a, c) in inc.sorted(by: { $0.value > $1.value }).prefix(limit) { lines.append("\(c) \(describe(a))") }
        lines.append("== self")
        for (a, c) in tops.sorted(by: { $0.value > $1.value }).prefix(limit / 4) { lines.append("\(c) \(describe(a))") }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        // and every stack, outermost first, one per line with its samples ("folded", for flame graphs)
        lock.lock(); let all = stacks; lock.unlock()
        var names: [UInt: String] = [:]
        func name(_ a: UInt) -> String {
            if let n = names[a] { return n }
            var info = Dl_info()
            var n = String(format: "0x%lx", a)
            if dladdr(UnsafeRawPointer(bitPattern: a), &info) != 0 {
                let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
                n = image + "`" + (info.dli_sname.map { String(cString: $0) } ?? n)
            }
            names[a] = n
            return n
        }
        let folded = all.sorted { $0.value > $1.value }.map { s, c in s.reversed().map(name).joined(separator: ";") + " \(c)" }
        try? folded.joined(separator: "\n").write(to: url.appendingPathExtension("folded"), atomically: true, encoding: .utf8)
    }
}

