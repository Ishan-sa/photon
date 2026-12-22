import AppKit
import Darwin
import PhotonCore
import QuartzCore

/// Speed and memory measurements on big inputs (docs/performance.md). Every flag prints
/// `perf: <phase> key=value …` lines; `--perf-out file.json` also writes them as JSON.
///
///   --perf-library               after --open: re-open (scan), thumbnails, Grid scroll, filters, Develop switching
///   --perf-phases a,b            only these of thumbs, scroll, filter, sort, select, cellsize, develop (default: all);
///                                also marks (rating/flag/label keys on 500 selected: writes sidecars, use a copy), modules,
///                                edited and autosync (PerfThumbnails.swift)
///   --perf-scroll-frames n       Grid scroll length in frames (default 600)   --perf-scroll-speed px (default 40)
///   --perf-develop-steps n       photos to step through in Develop (default 20)   --perf-develop-pause ms  between them (default 0)
///   --perf-edit-during-load      after them: an Exposure change while the next photo loads, checked once it's shown
///   --perf-slider                on the current photo: an Exposure drag, change → frame on screen
///   --perf-photos-smooth         sliders, a mask stroke, panning in Develop at 120 steps a second (PerfPhotos.swift)
///   --perf-export <dir>          export the current photo at full size (JPEG 90), and the first 50 photos
///   --perf-compose-open <file>   open a photo as a Compose document (as File ▸ Open)
///   --perf-edit-in-compose       Edit in Compose on the current photo
///   --perf-layers20 WxH          a 16-bit document with 20 layers (pixel, adjustment, smart object, type, masks)
///   --perf-zoom                  zoom/pan the Compose canvas: render times
///   --perf-save <dir>            save the document, close it, reopen it; PSD export into <dir>
///   --perf-close                 close every document and report the memory that came back
///   --perf-idle ms               wait at the end (memory settles) before the final line
///   --perf-sample out.txt        a profile of the main thread (PerfSampler) during --perf-sample-phases a,b (default: all);
///                                also out.txt.folded, every stack (flame-graph input); --perf-sample-part switch|load|after
@MainActor enum PerfHarness {
    static var results: [[String: Any]] = []
    /// Set by Debug.run: how long the first `--open` took on the main thread.
    static var firstOpen: Double?
    static var phases: Set<String> = []
    /// --perf-reopen-times n: open the folder again n times (default 1).
    static var reopenTimes = 1
    /// --perf-sample-phases: the phases (name prefixes) the profiler samples; nil: every one.
    static var samplePhases: Set<String>?
    /// --perf-sample-part switch|load|after: in Develop switching, profile only that part of each
    /// step (the switch until drawn, until the photo has loaded, after its first frame).
    static var samplePart: String? { CommandLine.arguments.firstIndex(of: "--perf-sample-part").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil } }

    static func run(_ a: [String], model: LibraryModel) async {
        guard a.contains(where: { $0.hasPrefix("--perf-") }) else { return }
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        StallWatch.shared.start()
        FrameClock.enabled = true
        // --perf-sample out.txt [--perf-sample-phases a,b]: a profile of the main thread during those phases (all by default)
        if value("--perf-sample") != nil {
            samplePhases = value("--perf-sample-phases").map { Set($0.split(separator: ",").map(String.init)) }
            PerfSampler.shared.start()
        }
        record("start", ["footprintMB": Probe.footprintMB, "firstOpenMs": (firstOpen ?? 0) * 1000, "items": model.items.count])

        if a.contains("--perf-library") {
            reopenTimes = value("--perf-reopen-times").flatMap(Int.init) ?? 1
            phases = Set((value("--perf-phases") ?? "thumbs,scroll,filter,sort,select,cellsize,develop").split(separator: ",").map(String.init))
            await library(model, frames: value("--perf-scroll-frames").flatMap(Int.init) ?? 600,
                          speed: value("--perf-scroll-speed").flatMap(Double.init) ?? 40,
                          steps: value("--perf-develop-steps").flatMap(Int.init) ?? 20)
        }
        if a.contains("--perf-slider") { await slider(model) }
        if a.contains("--perf-photos-smooth") { await PerfPhotos.run(model) }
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
        if let out = value("--perf-sample") { PerfSampler.shared.write(to: URL(fileURLWithPath: out)) }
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
        let sampling = CommandLine.arguments.contains("--perf-sample") && (samplePhases?.contains { name.hasPrefix($0) } ?? true)
        if sampling { PerfSampler.shared.active = true }
        let more = await body()
        if sampling { PerfSampler.shared.active = false }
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
                let t1 = CACurrentMediaTime()
                _ = model.visibleItems
                let t2 = CACurrentMediaTime()
                flush()
                let ms = (CACurrentMediaTime() - t0) * 1000
                try? await Task.sleep(for: .milliseconds(150))
                return ["updateAndDrawMs": ms, "shown": model.visibleItems.count,
                        "callMs": (t1 - t0) * 1000, "listMs": (t2 - t1) * 1000]
            }
        }
        }
        if phases.contains("sort") {
        await phase("sort-capture-time") {
            LibraryCellHost.perf = (0, 0, 0, 0)
            let t0 = CACurrentMediaTime()
            model.setSort(.captureTime, ascending: true)
            flush()
            let ms = (CACurrentMediaTime() - t0) * 1000
            let cells = LibraryCellHost.perf
            try? await Task.sleep(for: .milliseconds(150))
            model.setSort(.fileName, ascending: true)
            flush()
            return ["sortAndDrawMs": ms, "cellsMade": cells.made, "cellsConfigured": cells.configured,
                    "cellLayouts": cells.layouts, "cellLayoutMs": cells.layoutMs]
        }
        }
        // clicking photos in the Grid: each selection until the window has drawn it
        if phases.contains("select") {
            var lat: [Double] = [], calls: [Double] = []
            await phase("grid-select", extra: ["steps": 20]) {
                let shown = model.visibleItems
                for i in 0..<min(20, shown.count) {
                    let t0 = CACurrentMediaTime()
                    model.select(shown[(i * 7 + 3) % shown.count].id)
                    calls.append((CACurrentMediaTime() - t0) * 1000)
                    flush()
                    lat.append((CACurrentMediaTime() - t0) * 1000)
                    try? await Task.sleep(for: .milliseconds(60))
                }
                return stats(lat).reduce(into: stats(calls).reduce(into: [:]) { $0["call_" + $1.key] = $1.value }) { $0["selectAndDraw_" + $1.key] = $1.value }
            }
        }
        // the Grid toolbar's thumbnail size slider
        if phases.contains("cellsize") {
            var lat: [Double] = []
            await phase("grid-cell-size") {
                LibraryCellHost.perf = (0, 0, 0, 0)
                let start = model.gridCellSize
                for size in [120.0, 140, 160, 200, 240, 300, 240, 200, 160, start] {
                    let t0 = CACurrentMediaTime()
                    model.gridCellSize = size
                    flush()
                    lat.append((CACurrentMediaTime() - t0) * 1000)
                    try? await Task.sleep(for: .milliseconds(60))
                }
                let cells = LibraryCellHost.perf
                return stats(lat).reduce(into: ["cellsMade": cells.made, "cellsConfigured": cells.configured,
                                                "cellLayouts": cells.layouts, "cellLayoutMs": cells.layoutMs]) { $0["sizeAndDraw_" + $1.key] = $1.value }
            }
        }
        // marks on a selection of 500 (a copy of the folder: this writes their sidecars), and
        // switching modules
        if phases.contains("marks") { await marks(model) }
        if phases.contains("modules") { await modules(model) }
        await thumbnailsAndSync(model, speed: speed)
        // Develop: step through photos
        model.goToDevelop()
        try? await Task.sleep(for: .milliseconds(800))
        if phases.contains("develop") { await developSteps(model, steps: steps) }
        if CommandLine.arguments.contains("--perf-edit-during-load") { await editDuringLoad(model) }
    }

    /// Rating, flag and label keys on 500 selected photos in the Grid: each until drawn (and the
    /// longest stall while it settles), then back as they were.
    static func marks(_ model: LibraryModel) async {
        model.goToGrid()
        let shown = model.visibleItems
        guard shown.count >= 500, let first = shown.first else { return }
        model.select(first.id)
        model.selection = Set(shown.prefix(500).map(\.id))
        flush()
        try? await Task.sleep(for: .milliseconds(300))
        let edits: [(String, LibraryEdit)] = [("rate-3", .rating(3)), ("flag-pick", .flag(.pick)), ("label-red", .toggleLabel(.red)),
                                              ("label-red-off", .toggleLabel(.red)), ("flag-none", .flag(.none)), ("rate-0", .rating(0))]
        for (name, edit) in edits {
            await phase("marks500-" + name) {
                let t0 = CACurrentMediaTime()
                model.applyLibrary(edit)
                let call = (CACurrentMediaTime() - t0) * 1000
                flush()
                let ms = (CACurrentMediaTime() - t0) * 1000
                try? await Task.sleep(for: .milliseconds(400))
                // what's on disk once the saves are done is what the window shows
                LibraryCatalog.finishWrites()
                try? await Task.sleep(for: .milliseconds(100))
                let sample = Array(shown.prefix(500)).enumerated().filter { $0.offset % 50 == 0 }.map(\.element)
                let matches = sample.filter { Sidecar.metadata(for: $0.id) == model.catalog.own[$0.id] }.count
                return ["callMs": call, "applyAndDrawMs": ms, "selected": model.selection.count, "diskMatches": "\(matches)/\(sample.count)",
                        "rating0": model.metadata(first.id).rating]
            }
        }
        model.select(first.id)
    }

    /// Library ↔ Develop (G, D) on the current photo: each until drawn, and the longest stall.
    static func modules(_ model: LibraryModel) async {
        model.goToGrid()
        flush()
        try? await Task.sleep(for: .milliseconds(500))
        for round in 0..<3 {
            await phase("module-develop-\(round)") {
                let t0 = CACurrentMediaTime()
                model.goToDevelop()
                flush()
                let ms = (CACurrentMediaTime() - t0) * 1000
                try? await Task.sleep(for: .milliseconds(600))
                return ["switchAndDrawMs": ms]
            }
            await phase("module-grid-\(round)") {
                let t0 = CACurrentMediaTime()
                model.goToGrid()
                flush()
                let ms = (CACurrentMediaTime() - t0) * 1000
                try? await Task.sleep(for: .milliseconds(600))
                return ["switchAndDrawMs": ms]
            }
        }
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
        let a = CommandLine.arguments
        let pause = a.firstIndex(of: "--perf-develop-pause").flatMap { $0 + 1 < a.count ? Int(a[$0 + 1]) : nil } ?? 0
        var calls: [Double] = [], ready: [Double] = [], loaded: [Double] = [], drawn: [Double] = [], busy: [Double] = []
        // the busy time by part of the step: until loaded (after the switch's own draw), loaded until
        // its frame is drawn, and after that (the histogram, the Navigator…)
        var busySwitch: [Double] = [], busyToLoad: [Double] = [], busyToFrame: [Double] = [], busyAfter: [Double] = []
        MainBusy.shared.start()
        // the main thread's busy time with nothing happening, over as long as a step with its pause
        // (the harness's own pings and timers): what a step's busy time is compared with
        _ = MainBusy.shared.take()
        try? await Task.sleep(for: .milliseconds(max(pause, 300)))
        let idleBusy = MainBusy.shared.take()
        await phase("develop-switch", extra: ["steps": steps, "pauseMs": pause, "idleBusyMs": idleBusy]) {
            var busyAfterSwitch = 0.0
            for i in 0..<steps {
                // the main thread's busy time since the last step began (that step's whole cost
                // when there's a pause; without one, what comes after its frame lands in the next)
                let b = MainBusy.shared.take()
                if i > 0 { busy.append(b + busyAfterSwitch); busyAfter.append(b) }
                // --perf-sample-part switch|load|after: profile only that part of each step
                let part = samplePart
                if part != nil { PerfSampler.shared.active = part == "switch" }
                let t0 = CACurrentMediaTime()
                model.step(1)
                calls.append((CACurrentMediaTime() - t0) * 1000)
                // the switch, until the window has laid out and drawn it (as a click in the Grid)
                flush()
                drawn.append((CACurrentMediaTime() - t0) * 1000)
                busyAfterSwitch = MainBusy.shared.take()
                busySwitch.append(busyAfterSwitch)
                if part != nil { PerfSampler.shared.active = part == "load" }
                // the new photo's source loaded, then the first frame drawn from it (a frame of the
                // loading preview before that doesn't count)
                while model.source == nil || model.source?.url != model.current?.master, CACurrentMediaTime() - t0 < 10 {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                let t1 = CACurrentMediaTime()
                loaded.append((t1 - t0) * 1000)
                let toLoad = MainBusy.shared.take()
                busyToLoad.append(toLoad); busyAfterSwitch += toLoad
                while FrameClock.shared.lastCompleted < t1, CACurrentMediaTime() - t0 < 10 {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                ready.append((CACurrentMediaTime() - t0) * 1000)
                let toFrame = MainBusy.shared.take()
                busyToFrame.append(toFrame); busyAfterSwitch += toFrame
                if part != nil { PerfSampler.shared.active = part == "after" }
                // --perf-develop-pause ms: a look at each photo before the next, as a person takes
                if pause > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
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
            for (k, v) in stats(loaded) { out["source_" + k] = v }
            for (k, v) in stats(drawn) { out["switchAndDraw_" + k] = v }
            // the last step's: once things have settled
            try? await Task.sleep(for: .milliseconds(max(pause, 300)))
            let last = MainBusy.shared.take()
            busy.append(last + busyAfterSwitch); busyAfter.append(last)
            for (k, v) in stats(busy) { out["mainBusy_" + k] = v }
            for (k, v) in stats(busySwitch) { out["busySwitch_" + k] = v }
            for (k, v) in stats(busyToLoad) { out["busyToLoad_" + k] = v }
            for (k, v) in stats(busyToFrame) { out["busyToFrame_" + k] = v }
            for (k, v) in stats(busyAfter) { out["busyAfterFrame_" + k] = v }
            out["rawContextsAlive"] = PreviewContext.alive
            return out
        }
    }

    /// --perf-edit-during-load: steps to the next photo and moves Exposure (+0.7) before it has
    /// loaded; once it has, checks the edit went to that photo (not the one before) and that the
    /// photo is shown with it: brighter than with the Exposure it had. Then puts it back.
    static func editDuringLoad(_ model: LibraryModel) async {
        let before = model.currentID
        let beforeExposure = model.edit.light.exposure
        // two on with --perf-loading-snapshot: past the photo decoded ahead, so it shows loading
        model.step(CommandLine.arguments.contains("--perf-loading-snapshot") ? 2 : 1)
        guard let id = model.currentID, id != before else { print("perf: edit-during-load no next photo"); return }
        let loadingAtEdit = model.source == nil
        // --perf-loading-snapshot out.png: the photo area while it loads (the embedded preview, "Loading…")
        let a = CommandLine.arguments
        if let out = a.firstIndex(of: "--perf-loading-snapshot").flatMap({ $0 + 1 < a.count ? a[$0 + 1] : nil }) {
            for _ in 0..<100 where model.loadingPreview == nil && model.source == nil { try? await Task.sleep(for: .milliseconds(2)) }
            flush()
            Debug.snapshot(model, to: URL(fileURLWithPath: out))
            print("perf: loading snapshot", out, "showing the embedded preview:", model.source == nil && model.loadingPreview != nil)
        }
        let start = model.edit.light.exposure
        var e = model.edit
        e.light.exposure = start + 0.7
        model.edit = e
        let t0 = CACurrentMediaTime()
        while model.source == nil || model.source?.url != model.current?.master, CACurrentMediaTime() - t0 < 10 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(300))
        func brightness() -> Double {
            guard let p = model.previewImage() else { return -1 }
            let k = 64 / max(p.image.extent.width, p.image.extent.height)
            let small = p.image.transformed(by: CGAffineTransform(scaleX: k, y: k))
            let avg = small.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: small.extent)])
            var px = [Float](repeating: 0, count: 4)
            CIContext().render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return Double(px[0] + px[1] + px[2]) / 3
        }
        let edited = brightness()
        let kept = model.edit.light.exposure
        var back = model.edit
        back.light.exposure = start
        model.edit = back
        try? await Task.sleep(for: .milliseconds(100))
        let plain = brightness()
        let previousUntouched = before.map { model.settings(for: $0).light.exposure == beforeExposure } ?? true
        let ok = loadingAtEdit && abs(kept - (start + 0.7)) < 1e-9 && edited > plain + 0.01 && previousUntouched
        record("edit-during-load", ["photo": id.lastPathComponent, "editedWhileLoading": loadingAtEdit, "exposureKept": kept,
                                    "brightnessEdited": edited, "brightnessWithout": plain, "previousPhotoUntouched": previousUntouched,
                                    "result": ok ? "PASS" : "FAIL"])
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

/// How long the main thread has been busy (not waiting for events), from a run loop observer:
/// the time from each wake to the next sleep, the last commit of the frame included.
@MainActor final class MainBusy {
    static let shared = MainBusy()
    private var observer: CFRunLoopObserver?
    private var since: Double?
    private var total = 0.0

    func start() {
        guard observer == nil else { return }
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                   true, CFIndex.max) { _, activity in
            MainActor.assumeIsolated {
                let me = MainBusy.shared
                let now = CACurrentMediaTime()
                if activity == .afterWaiting { me.since = now } else if let s = me.since { me.total += now - s; me.since = nil }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        since = CACurrentMediaTime()
    }

    /// The busy milliseconds since the last call (the current stretch included).
    func take() -> Double {
        let now = CACurrentMediaTime()
        var t = total
        if let s = since { t += now - s; since = now }
        total = 0
        return t * 1000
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
