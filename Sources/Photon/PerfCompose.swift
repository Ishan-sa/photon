import AppKit
import PhotonCore
import QuartzCore

/// Compose-mode measurements for PerfHarness (docs/performance.md).
@MainActor enum PerfCompose {
    static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        let s = DocumentSession.shared
        s.library = model
        CanvasClock.shared.watch()

        if let file = value("--perf-compose-open") {
            await PerfHarness.phase("compose-open", extra: ["file": (file as NSString).lastPathComponent]) {
                let t0 = CACurrentMediaTime()
                s.open(URL(fileURLWithPath: file))
                let call = (CACurrentMediaTime() - t0) * 1000
                let shown = await CanvasClock.shared.waitForRender(of: s.active, since: t0)
                return ["openCallMs": call, "firstRenderMs": shown, "canvas": size(s.active)]
            }
        }
        if a.contains("--perf-edit-in-compose") {
            for _ in 0..<600 where model.current == nil { try? await Task.sleep(for: .milliseconds(50)) }
            await PerfHarness.phase("edit-in-compose", extra: ["photo": model.current?.master.lastPathComponent ?? "-"]) {
                let t0 = CACurrentMediaTime()
                s.editInPhotoshop(from: model)
                let call = (CACurrentMediaTime() - t0) * 1000
                let shown = await CanvasClock.shared.waitForRender(of: s.active, since: t0)
                return ["callMs": call, "firstRenderMs": shown, "canvas": size(s.active),
                        "bits": s.active?.document.canvas.bitDepth ?? 0, "space": s.active.map { "\($0.document.canvas.colorSpace)" } ?? "-"]
            }
        }
        if let spec = value("--perf-layers20") {
            let dims = spec.split(separator: "x").compactMap { Int($0) }
            let photos = (model.items.prefix(4)).map(\.master)
            await PerfHarness.phase("layers20-build", extra: ["canvas": spec]) {
                let t0 = CACurrentMediaTime()
                build20(s, width: dims.first ?? 6000, height: dims.count > 1 ? dims[1] : 4000, photos: photos)
                let call = (CACurrentMediaTime() - t0) * 1000
                let shown = await CanvasClock.shared.waitForRender(of: s.active, since: CACurrentMediaTime())
                var slow: [String: Double] = [:]
                for (n, ms) in buildSteps { slow[n, default: 0] = max(slow[n, default: 0], ms) }
                let top = slow.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key):\(Int($0.value))" }.joined(separator: ",")
                let stamps = buildSteps.filter { $0.0 == "stampVisible" }.map { String(Int($0.1)) }.joined(separator: "/")
                return ["buildMs": call, "renderMs": shown, "slowestStepMs": top, "stampVisibleMs": stamps, "layers": s.active?.document.allLayers.count ?? 0,
                        "kinds": Set(s.active?.document.allLayers.map(\.kindLabel) ?? []).sorted().joined(separator: "/")]
            }
        }
        if a.contains("--perf-brush") {
            await PerfBrush.run(s, spec: value("--perf-brush").flatMap { $0.hasPrefix("--") ? nil : $0 }, photos: model.items.prefix(1).map(\.master))
        }
        if a.contains("--perf-zoom"), let d = s.active { await zoomPan(d) }
        if let dir = value("--perf-save"), let d = s.active { await saveReopen(s, d, dir: URL(fileURLWithPath: dir)) }
        if a.contains("--perf-close") {
            try? await Task.sleep(for: .milliseconds(500))
            await PerfHarness.phase("close-all", extra: ["docs": s.documents.count]) {
                // only saved documents (an unsaved one would ask)
                let weakDocs = s.documents.map { WeakDoc(doc: $0, renderer: $0.renderer) }
                for d in s.documents where !d.isDirty { _ = s.close(d) }
                // what the process gives back once the documents are gone
                for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(300)) }
                return ["docsLeft": s.documents.count, "modelsAlive": weakDocs.filter { $0.doc != nil }.count,
                        "renderersAlive": weakDocs.filter { $0.renderer != nil }.count]
            }
        }
    }

    static func size(_ d: DocumentModel?) -> String {
        d.map { "\($0.document.canvas.width)x\($0.document.canvas.height)" } ?? "-"
    }

    /// A 16-bit ProPhoto document with 20 layers: placed photos (two as smart objects), adjustment
    /// and fill layers, type, stamped pixel layers, empty pixel layers and masks.
    /// Main-thread time of each step of the last `build20` (ms), slowest first.
    static var buildSteps: [(String, Double)] = []

    static func build20(_ s: DocumentSession, width: Int, height: Int, photos: [URL]) {
        buildSteps = []
        func step(_ name: String, _ body: () -> Void) {
            let t0 = CACurrentMediaTime()
            body()
            buildSteps.append((name, (CACurrentMediaTime() - t0) * 1000))
        }
        step("new") { s.newDocument(width: width, height: height, ppi: 300, background: .white, color: RGB(1, 1, 1), colorSpace: .proPhotoRGB, bitDepth: 16) }
        guard let d = s.active else { return }
        for p in photos { step("place") { s.place([p], into: d, at: nil) } }
        // two of the photos as smart objects
        let images = d.document.layers.filter { $0.kindLabel != "Background" }.prefix(2)
        for l in images { step("smartObject") { d.select([l.id]); d.convertToSmartObject() } }
        for k: Adjustment.Kind in [.curves, .levels, .hueSaturation, .exposure, .vibrance] { step("adjustment") { d.newAdjustmentLayer(k) } }
        step("solidFill") { d.newFillLayer(.solid(RGB(0.2, 0.4, 0.8))) }
        step("mask") { d.addMask(revealAll: true) }
        step("gradientFill") { d.newFillLayer(.gradient(GradientFill())) }
        for i in 0..<3 {
            step("type") {
                d.change(label: "Type") { doc in
                    var run = TextRun("Performance \(i + 1)")
                    run.size = Double(height) / 12
                    var t = LayerTransform.centred(in: doc.canvas)
                    t.y = Double(height) * (0.25 + 0.25 * Double(i))
                    doc.layers.append(DocLayer(.text(TextContent(runs: [run], transform: t)), name: "Type \(i + 1)"))
                }
            }
        }
        for _ in 0..<3 { step("stampVisible") { d.stampVisible() } }
        step("mask") { d.addMask(revealAll: true) }
        step("pixelLayer") { d.newPixelLayer() }
        step("pixelLayer") { d.newPixelLayer() }
        step("mask") { d.addMask(revealAll: true) }
    }

    static func zoomPan(_ d: DocumentModel) async {
        var times: [Double] = []
        await PerfHarness.phase("compose-zoom", extra: ["canvas": size(d)]) {
            for z: CGFloat in [0.25, 0.5, 1, 2, 1, 0.5] {
                let t0 = CACurrentMediaTime()
                d.setZoom(z)
                PerfHarness.flush()
                times.append(await CanvasClock.shared.waitForRender(of: d, since: t0, settle: true))
            }
            return PerfHarness.stats(times).reduce(into: [:]) { $0["render_" + $1.key] = $1.value }
        }
        d.setZoom(1)
        PerfHarness.flush()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        times = []
        var work: [Double] = []
        await PerfHarness.phase("compose-pan-100pct") {
            for i in 0..<60 {
                let t0 = CACurrentMediaTime()
                d.panBy(i % 20 < 10 ? 60 : -60, 25)
                PerfHarness.flush()
                work.append((CACurrentMediaTime() - t0) * 1000)
                try? await Task.sleep(for: .milliseconds(16))
            }
            times.append(await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true))
            var out = PerfHarness.stats(work).reduce(into: [String: Any]()) { $0["work_" + $1.key] = $1.value }
            out["settleMs"] = times.last ?? 0
            return out
        }
        d.fitOnScreen()
    }

    static var closedDoc = WeakDoc()

    static func saveReopen(_ s: DocumentSession, _ d: DocumentModel, dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("perf-\(Int(Date().timeIntervalSince1970)).photon")
        await PerfHarness.phase("compose-save", extra: ["canvas": size(d)]) {
            let t0 = CACurrentMediaTime()
            let ok = s.saveAs(d, to: target)
            let saveMs = (CACurrentMediaTime() - t0) * 1000
            // the package's preview is rendered in the background (PackagePreviews)
            await Task.detached { PackagePreviews.shared.waitForPending() }.value
            let previewMs = (CACurrentMediaTime() - t0) * 1000
            let hasPreview = FileManager.default.fileExists(atPath: DocumentPackage(directory: target).previewURL.path)
            return ["ok": ok, "saveMs": saveMs, "previewReadyMs": previewMs, "preview": hasPreview, "packageMB": folderMB(target)]
        }
        let psd = dir.appendingPathComponent(target.deletingPathExtension().lastPathComponent + ".psd")
        await PerfHarness.phase("compose-psd-export") {
            let t0 = CACurrentMediaTime()
            let r: String
            switch await DocumentSession.writePSD(d.document, renderer: d.renderer, to: psd) {
            case .success(let x): r = "\(x.width)x\(x.height) layers \(x.layers)"
            case .failure(let e): r = "failed: \(e.localizedDescription)"
            }
            return ["result": r, "ms": (CACurrentMediaTime() - t0) * 1000, "psdMB": folderMB(psd)]
        }
        await PerfHarness.phase("compose-close-reopen") {
            let t0 = CACurrentMediaTime()
            _ = s.close(d)
            let closeMs = (CACurrentMediaTime() - t0) * 1000
            closedDoc = WeakDoc(doc: d, renderer: d.renderer)
            try? await Task.sleep(for: .milliseconds(500))
            let afterClose = Probe.footprintMB
            let t1 = CACurrentMediaTime()
            s.open(target)
            let open = (CACurrentMediaTime() - t1) * 1000
            let shown = await CanvasClock.shared.waitForRender(of: s.active, since: t1)
            return ["closeMs": closeMs, "afterCloseMB": afterClose, "reopenCallMs": open, "firstRenderMs": shown,
                    "closedModelAlive": closedDoc.doc != nil, "closedRendererAlive": closedDoc.renderer != nil,
                    "layers": s.active?.document.allLayers.count ?? 0]
        }
    }

    static func folderMB(_ url: URL) -> Double {
        let fm = FileManager.default
        var total = 0
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e { total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 }
        } else {
            total = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        }
        if total == 0 { total = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
        return Double(total) / 1_048_576
    }
}

/// Times from a change to the Compose canvas showing it (the canvas posts each render it shows).
@MainActor final class CanvasClock {
    static let shared = CanvasClock()
    private var shownAt: [UUID: Double] = [:]
    private var watching = false
    /// Renders shown since it was last set to 0.
    var shows = 0

    func watch() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: .psCanvasShowedRevision, object: nil, queue: .main) { n in
            guard let id = n.userInfo?["doc"] as? UUID else { return }
            let t = CACurrentMediaTime()
            MainActor.assumeIsolated { CanvasClock.shared.shownAt[id] = t; CanvasClock.shared.shows += 1 }
        }
    }

    /// Ms from `since` until the canvas showed a render of `doc` (with `settle`: until renders
    /// stop coming for 150 ms, i.e. the view is up to date; 0 when the view needed no new render
    /// within 400 ms, e.g. zooming between 100% and 200% reuses the 100% render). -1 after 60 s.
    func waitForRender(of doc: DocumentModel?, since t0: Double, settle: Bool = false) async -> Double {
        guard let doc else { return -1 }
        while CACurrentMediaTime() - t0 < 60 {
            if let t = shownAt[doc.id], t >= t0 {
                if !settle { return (t - t0) * 1000 }
                if CACurrentMediaTime() - t > 0.15 { return (t - t0) * 1000 }
            } else if settle, CACurrentMediaTime() - t0 > 0.4, !DocCanvasNSView.live.allObjects.contains(where: { $0.isRendering }) {
                return 0
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return -1
    }
}

struct WeakDoc {
    weak var doc: DocumentModel?
    weak var renderer: DocumentRenderer?
}
