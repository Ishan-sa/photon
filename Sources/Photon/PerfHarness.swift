import AppKit
import Darwin
import PhotonCore
import QuartzCore

/// Speed and memory measurements on big inputs (docs/performance.md). Every flag prints
/// `perf: <phase> key=value …` lines; `--perf-out file.json` also writes them as JSON.
///
///   --perf-library               after --open: re-open (scan), thumbnails, Grid scroll, filters, Develop switching
///   --perf-phases a,b            only these of thumbs, scroll, filter, sort, develop (default: all)
///   --perf-scroll-frames n       Grid scroll length in frames (default 600)   --perf-scroll-speed px (default 40)
///   --perf-develop-steps n       photos to step through in Develop (default 20)
///   --perf-slider                on the current photo: an Exposure drag, change → frame on screen
///   --perf-export <dir>          export the current photo at full size (JPEG 90), and the first 50 photos
///   --perf-compose-open <file>   open a photo as a Compose document (as File ▸ Open)
///   --perf-edit-in-compose       Edit in Compose on the current photo
///   --perf-layers20 WxH          a 16-bit document with 20 layers (pixel, adjustment, smart object, type, masks)
///   --perf-zoom                  zoom/pan the Compose canvas: render times
///   --perf-save <dir>            save the document, close it, reopen it; PSD export into <dir>
///   --perf-close                 close every document and report the memory that came back
///   --perf-idle ms               wait at the end (memory settles) before the final line
@MainActor enum PerfHarness {
    static var results: [[String: Any]] = []
    /// Set by Debug.run: how long the first `--open` took on the main thread.
    static var firstOpen: Double?
    static var phases: Set<String> = []
    /// --perf-reopen-times n: open the folder again n times (default 1).
    static var reopenTimes = 1

    static func run(_ a: [String], model: LibraryModel) async {
        guard a.contains(where: { $0.hasPrefix("--perf-") }) else { return }
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        StallWatch.shared.start()
        FrameClock.enabled = true
        record("start", ["footprintMB": Probe.footprintMB, "firstOpenMs": (firstOpen ?? 0) * 1000, "items": model.items.count])

        if a.contains("--perf-library") {
            reopenTimes = value("--perf-reopen-times").flatMap(Int.init) ?? 1
            phases = Set((value("--perf-phases") ?? "thumbs,scroll,filter,sort,develop").split(separator: ",").map(String.init))
            await library(model, frames: value("--perf-scroll-frames").flatMap(Int.init) ?? 600,
                          speed: value("--perf-scroll-speed").flatMap(Double.init) ?? 40,
                          steps: value("--perf-develop-steps").flatMap(Int.init) ?? 20)
        }
        if a.contains("--perf-slider") { await slider(model) }
        if let dir = value("--perf-export") { await export(model, to: URL(fileURLWithPath: dir)) }
        await PerfCompose.run(a, model: model)
        if let ms = value("--perf-idle").flatMap(Double.init) {
            // the footprint over the wait (when memory comes back), and malloc's own view at the start
            let m0 = Probe.mallocMB
            var curve: [String] = []
            let t0 = CACurrentMediaTime()
            while (CACurrentMediaTime() - t0) * 1000 < ms {
                curve.append("\(Int(CACurrentMediaTime() - t0)):\(Int(Probe.footprintMB))/g\(Int(Probe.ledgers.graphics))")
                try? await Task.sleep(for: .milliseconds(1000))
            }
            if a.contains("--perf-relief-steps") { reliefSteps() }
            record("idle-curve", ["footprintBySecond": curve.joined(separator: ","), "mallocInUseMB": m0.inUse, "mallocAllocatedMB": m0.allocated,
                                  "dirtyMBByTag": Probe.dirtyByTag()])
            let before = Probe.footprintMB
            let relieved = MemoryRelief.now()
            try? await Task.sleep(for: .milliseconds(300))
            record("idle", ["footprintMB": before, "afterReliefMB": Probe.footprintMB, "reliefMB": Double(relieved) / 1_048_576,
                            "savedDocModelAlive": PerfCompose.closedDoc.doc != nil, "savedDocRendererAlive": PerfCompose.closedDoc.renderer != nil])
        }
        record("end", ["footprintMB": Probe.footprintMB, "peakFootprintMB": Probe.peakFootprintMB, "residentMB": Probe.residentMB])
        if let out = value("--perf-out"),
           let d = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: out))
        }
    }

    /// What gives memory back after a document closes, one step at a time (footprint and the
    /// graphics ledger after each).
    static func reliefSteps() {
        func snap() -> String { "\(Int(Probe.footprintMB))/g\(Int(Probe.ledgers.graphics))/p\(Int(Probe.ledgers.purgeableNonVolatile))" }
        var out: [String: Any] = ["0-start": snap()]
        DocumentRenderer.context.clearCaches(); usleep(300_000); out["1-renderer-ctx"] = snap()
        DocCanvasNSView.context.clearCaches(); usleep(300_000); out["2-canvas-ctx"] = snap()
        malloc_zone_pressure_relief(nil, 0); usleep(300_000); out["3-malloc"] = snap()
        record("relief-steps", out)
    }

    /// Prints and keeps one phase's numbers.
    static func record(_ phase: String, _ values: [String: Any]) {
        var v = values
        v["phase"] = phase
        results.append(v)
        let text = values.keys.sorted().map { k -> String in
            let x = values[k]!
            if let d = x as? Double { return "\(k)=\(String(format: d < 10 ? "%.2f" : "%.0f", d))" }
            return "\(k)=\(x)"
        }.joined(separator: " ")
        print("perf: \(phase) \(text)")
        fflush(stdout)
    }

    /// Runs `body` as one phase: wall time, the longest main-thread stall during it, and memory.
    static func phase(_ name: String, extra: [String: Any] = [:], _ body: () async -> [String: Any]) async {
        StallWatch.shared.reset()
        let before = Probe.footprintMB
        let t0 = CACurrentMediaTime()
        let more = await body()
        let ms = (CACurrentMediaTime() - t0) * 1000
        let s = StallWatch.shared.snapshot()
        var v: [String: Any] = ["ms": ms, "maxStallMs": s.maxStall, "stalls100": s.over100,
                                "footprintMB": Probe.footprintMB, "phasePeakMB": s.peakMB, "deltaMB": Probe.footprintMB - before]
        v.merge(extra) { a, _ in a }
        v.merge(more) { _, b in b }
        record(name, v)
    }

    static func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    /// Lays out and draws the window now (what a frame costs the main thread).
    static func flush() {
        guard let w = window() else { return }
        w.contentView?.layoutSubtreeIfNeeded()
        w.displayIfNeeded()
        CATransaction.flush()
    }

    static func stats(_ xs: [Double]) -> [String: Any] {
        guard !xs.isEmpty else { return [:] }
        let s = xs.sorted()
        func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * q))] }
        return ["p50": p(0.5), "p95": p(0.95), "max": s.last!, "n": s.count]
    }

    // MARK: Photos

    static func library(_ model: LibraryModel, frames: Int, speed: Double, steps: Int) async {
        guard let folder = model.folder else { print("perf: no folder open"); return }
        let masters = Set(model.items.map(\.master)).count
        if phases.contains("thumbs") {
        await phase("thumbnails-first-open") {
            // the first open's thumbnails: until each photo has one (or 120 s)
            let t0 = CACurrentMediaTime()
            while model.thumbnailCount < masters, CACurrentMediaTime() - t0 < 120 { try? await Task.sleep(for: .milliseconds(20)) }
            return ["thumbnails": model.thumbnailCount, "of": masters]
        }
        for _ in 0..<reopenTimes {
            await phase("reopen-scan") {
                let t0 = CACurrentMediaTime()
                model.open(folder)
                let ms = (CACurrentMediaTime() - t0) * 1000
                return ["openCallMs": ms, "items": model.items.count]
            }
        }
        await phase("thumbnails-reopen") {
            let t0 = CACurrentMediaTime()
            while model.thumbnailCount < masters, CACurrentMediaTime() - t0 < 120 { try? await Task.sleep(for: .milliseconds(20)) }
            return ["thumbnails": model.thumbnailCount, "of": masters]
        }
        }
        model.goToGrid()
        try? await Task.sleep(for: .milliseconds(800))
        if phases.contains("scroll") {
            await gridScroll(model, name: "grid-scroll", frames: frames, speed: speed)
            await gridScroll(model, name: "grid-scroll-fast", frames: frames / 3, speed: speed * 6)
        }
        // the Library Filter
        let filters: [(String, (inout LibraryFilter) -> Void)] = [
            ("filter-rating>=3", { $0.rating = 3; $0.ratingOperator = .atLeast }),
            ("filter-flag-pick", { $0 = LibraryFilter(); $0.flags = [.pick] }),
            ("filter-text", { $0 = LibraryFilter(); $0.text = "IMG_01" }),
            ("filter-label-red", { $0 = LibraryFilter(); $0.labels = [.red] }),
            ("filter-clear", { $0 = LibraryFilter() }),
        ]
        let filterRounds = phases.contains("filter-loop") ? 15 : 1
        for _ in 0..<filterRounds {
        for (name, f) in filters where phases.contains("filter") || phases.contains("filter-loop") {
            await phase(name) {
                let t0 = CACurrentMediaTime()
                model.updateFilter(f)
                flush()
                let ms = (CACurrentMediaTime() - t0) * 1000
                try? await Task.sleep(for: .milliseconds(150))
                return ["updateAndDrawMs": ms, "shown": model.visibleItems.count]
            }
        }
        }
        if phases.contains("sort") {
        await phase("sort-capture-time") {
            let t0 = CACurrentMediaTime()
            model.setSort(.captureTime, ascending: true)
            flush()
            let ms = (CACurrentMediaTime() - t0) * 1000
            try? await Task.sleep(for: .milliseconds(150))
            model.setSort(.fileName, ascending: true)
            flush()
            return ["sortAndDrawMs": ms]
        }
        }
        // Develop: step through photos
        model.goToDevelop()
        try? await Task.sleep(for: .milliseconds(800))
        if phases.contains("develop") { await developSteps(model, steps: steps) }
    }

    static func gridScroll(_ model: LibraryModel, name: String, frames: Int, speed: Double) async {
        guard let w = window(), let root = w.contentView else { return }
        func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews) }
        // the grid: the tallest scrolling document
        guard let sv = scrollViews(root).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let doc = sv.documentView else { print("perf: no grid scroll view"); return }
        let clip = sv.contentView
        clip.scroll(to: .zero); sv.reflectScrolledClipView(clip); flush()
        try? await Task.sleep(for: .milliseconds(300))
        let frame = 1.0 / 60
        await phase(name, extra: ["speedPx": speed]) {
            var work: [Double] = [], gaps: [Double] = []
            var y = 0.0
            var last = CACurrentMediaTime()
            var next = last
            for _ in 0..<frames {
                let maxY = doc.frame.height - clip.bounds.height
                y = min(y + speed, max(0, maxY))
                let t0 = CACurrentMediaTime()
                gaps.append((t0 - last) * 1000)
                last = t0
                clip.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(clip)
                flush()
                work.append((CACurrentMediaTime() - t0) * 1000)
                // the next 60 Hz tick (or right away when this frame ran over)
                next += frame
                let wait = next - CACurrentMediaTime()
                if wait > 0 { try? await Task.sleep(for: .microseconds(Int(wait * 1_000_000))) } else { next = CACurrentMediaTime(); await Task.yield() }
                if y >= maxY && maxY > 0 { break }
            }
            gaps.removeFirst()
            let dropped = gaps.filter { $0 > frame * 1000 * 1.5 }.count
            var out: [String: Any] = ["frames": work.count, "dropped": dropped, "scrolledPx": y, "docHeight": doc.frame.height]
            for (k, v) in stats(work) { out["work_" + k] = v }
            for (k, v) in stats(gaps) { out["frame_" + k] = v }
            return out
        }
    }

    static func developSteps(_ model: LibraryModel, steps: Int) async {
        var calls: [Double] = [], ready: [Double] = []
        await phase("develop-switch", extra: ["steps": steps]) {
            for _ in 0..<steps {
                let t0 = CACurrentMediaTime()
                let frames = FrameClock.shared.count
                model.step(1)
                calls.append((CACurrentMediaTime() - t0) * 1000)
                // the new photo's first frame after its source loaded
                while (model.source == nil || FrameClock.shared.lastCompleted < t0 || FrameClock.shared.count == frames),
                      CACurrentMediaTime() - t0 < 10 {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                ready.append((CACurrentMediaTime() - t0) * 1000)
            }
            var out: [String: Any] = [:]
            // the filmstrip follows the current photo
            if let root = window()?.contentView {
                func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews) }
                if let strip = scrollViews(root).first(where: { ($0.documentView?.frame.width ?? 0) > 20 * max(1, $0.documentView?.frame.height ?? 1) }) {
                    out["filmstripX"] = Double(strip.contentView.bounds.origin.x)
                }
            }
            for (k, v) in stats(calls) { out["call_" + k] = v }
            for (k, v) in stats(ready) { out["frame_" + k] = v }
            return out
        }
    }

    /// An Exposure drag on the current photo: each change until the frame showing it is on screen.
    static func slider(_ model: LibraryModel) async {
        model.goToDevelop()
        for _ in 0..<600 where model.source == nil { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(1500))
        let size = model.source.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "-"
        var lat: [Double] = []
        await phase("slider-exposure", extra: ["photo": model.current?.master.lastPathComponent ?? "-", "size": size]) {
            model.beginChange()
            for i in 0..<40 {
                let t0 = CACurrentMediaTime()
                var e = model.edit
                e.light.exposure = Double(i) / 20
                model.edit = e
                while FrameClock.shared.lastCompleted < t0, CACurrentMediaTime() - t0 < 5 { try? await Task.sleep(for: .milliseconds(1)) }
                lat.append((CACurrentMediaTime() - t0) * 1000)
            }
            model.endChange()
            return stats(lat).reduce(into: [:]) { $0["latency_" + $1.key] = $1.value }
        }
        // 100% view: the full-resolution path
        model.setZoom(1, anchor: nil)
        try? await Task.sleep(for: .milliseconds(1500))
        lat = []
        await phase("slider-exposure-100pct") {
            model.beginChange()
            for i in 0..<20 {
                let t0 = CACurrentMediaTime()
                var e = model.edit
                e.light.exposure = Double(i) / 20
                model.edit = e
                while FrameClock.shared.lastCompleted < t0, CACurrentMediaTime() - t0 < 10 { try? await Task.sleep(for: .milliseconds(1)) }
                lat.append((CACurrentMediaTime() - t0) * 1000)
            }
            model.endChange()
            return stats(lat).reduce(into: [:]) { $0["latency_" + $1.key] = $1.value }
        }
        model.zoom = nil
    }

    static func export(_ model: LibraryModel, to dir: URL) async {
        guard let item = model.current else { return }
        var o = ExportOptions()
        o.format = .jpeg
        o.quality = 90
        guard let ex = try? Exporter(options: o) else { return }
        let settings = model.edit
        await phase("export-one", extra: ["photo": item.master.lastPathComponent]) {
            let r = await ex.run([ExportJob(item: item, settings: settings)], to: dir.appendingPathComponent("one"))
            return ["bytes": r.first?.bytes ?? 0, "error": r.first?.error ?? "-", "size": r.first.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "-"]
        }
        let some = Array(model.items.prefix(50))
        if some.count > 1 {
            let jobs = some.map { ExportJob(item: $0, settings: model.settings(for: $0.id)) }
            await phase("export-batch", extra: ["photos": jobs.count]) {
                let r = await ex.run(jobs, to: dir.appendingPathComponent("batch"))
                return ["errors": r.filter { $0.error != nil }.count]
            }
        }
    }
}

/// Counts preview frames as the GPU finishes them (Develop's Metal view, Compose's canvas).
final class FrameClock: @unchecked Sendable {
    static let shared = FrameClock()
    private let lock = NSLock()
    private var _count = 0
    private var _last: Double = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    var lastCompleted: Double { lock.lock(); defer { lock.unlock() }; return _last }
    /// Off unless a --perf flag turned it on (then each frame adds a completion handler).
    nonisolated(unsafe) static var enabled = false
    func completed() {
        let t = CACurrentMediaTime()
        lock.lock(); _count += 1; _last = t; lock.unlock()
    }
}

/// Process memory: the footprint Activity Monitor shows, its lifetime peak, and resident size.
enum Probe {
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
    static var residentMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }
    /// Dirty (and swapped/compressed) MB of the process's memory by VM tag, largest first: what
    /// `vmmap -summary` shows, read in-process. 1 malloc, 3 malloc large, 52 CG image, 68 Core
    /// Image, 70 ImageIO, 88 IOSurface, 100 IOAccelerator.
    static func dirtyByTag(top: Int = 6) -> String {
        var byTag: [UInt32: UInt64] = [:]
        var address: mach_vm_address_t = 0
        var size: mach_vm_size_t = 0
        var depth: natural_t = 0
        let page = UInt64(vm_kernel_page_size)
        while true {
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, $0, &count)
                }
            }
            guard kr == KERN_SUCCESS else { break }
            if info.is_submap != 0 { depth += 1; continue }
            byTag[info.user_tag, default: 0] += UInt64(info.pages_dirtied + info.pages_swapped_out) * page
            address += size
        }
        return byTag.sorted { $0.value > $1.value }.prefix(top).map { "\($0.key):\($0.value / 1_048_576)" }.joined(separator: ",")
    }

    /// Footprint parts from the kernel's ledgers (MB): graphics (Metal/IOSurface memory charged to
    /// the process), purgeable non-volatile, and media.
    static var ledgers: (graphics: Double, purgeableNonVolatile: Double, media: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, 0, 0) }
        return (Double(info.ledger_tag_graphics_footprint) / 1_048_576, Double(info.ledger_purgeable_nonvolatile) / 1_048_576,
                Double(info.ledger_tag_media_footprint) / 1_048_576)
    }

    /// Every malloc zone's bytes in use and bytes it holds from the system.
    static var mallocMB: (inUse: Double, allocated: Double) {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return (Double(s.size_in_use) / 1_048_576, Double(s.size_allocated) / 1_048_576)
    }
    static var peakFootprintMB: Double {
        var ri = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Double(ri.ri_lifetime_max_phys_footprint) / 1_048_576 : 0
    }
}

/// Pings the main thread every few ms from a background thread: the longest time it took to
/// answer is the longest the main thread was blocked. Also samples the footprint.
final class StallWatch: @unchecked Sendable {
    static let shared = StallWatch()
    private let lock = NSLock()
    private var started = false
    private var pendingSince: Double?
    private var maxStall = 0.0, over100 = 0, peak = 0.0

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        Thread.detachNewThread { [self] in loop() }
    }

    func reset() { lock.lock(); maxStall = 0; over100 = 0; peak = 0; lock.unlock() }

    func snapshot() -> (maxStall: Double, over100: Int, peakMB: Double) {
        lock.lock(); defer { lock.unlock() }
        // a ping still waiting counts as a stall up to now
        let open = pendingSince.map { (CACurrentMediaTime() - $0) * 1000 } ?? 0
        return (max(maxStall, open), over100, peak)
    }

    private func loop() {
        while true {
            let now = CACurrentMediaTime()
            let f = Probe.footprintMB
            lock.lock()
            peak = max(peak, f)
            let send = pendingSince == nil
            if send { pendingSince = now }
            lock.unlock()
            if send {
                DispatchQueue.main.async { [self] in
                    let t = CACurrentMediaTime()
                    lock.lock()
                    if let s = pendingSince {
                        let d = (t - s) * 1000
                        maxStall = max(maxStall, d)
                        if d > 100 { over100 += 1 }
                    }
                    pendingSince = nil
                    lock.unlock()
                }
            }
            usleep(3000)
        }
    }
}

extension LibraryModel {
    /// Photos whose thumbnail is ready.
    var thumbnailCount: Int { thumbnails.count }
}
