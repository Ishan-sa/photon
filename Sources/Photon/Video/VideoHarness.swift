import AppKit
import CoreImage
import PhotonCore
import SwiftUI

/// Harness suite for clips in Photos mode, with PHOTON_LIBRARY_DIR set to a scratch folder:
///   --lr-video-suite <dir>   makes clips in <dir>, prints PASS/FAIL lines and leaves snapshots in <dir>/snapshots
/// Nothing in it makes a sound: `VideoSession` is silent in every harness run, which it checks.
enum VideoHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-video-suite"), i + 1 < a.count else { return }
        await VideoSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true).standardizedFileURL, m: model).run()
    }
}

@MainActor private final class VideoSuite {
    let dir: URL, m: LibraryModel
    var failures = 0, passes = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    var v: VideoSession { .shared }
    private var clips: URL { dir.appendingPathComponent("Harbour", isDirectory: true) }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passes += 1 } else { failures += 1 } }
    func settle(_ ms: Int = 600) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 40, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 40) where !done() { try? await Task.sleep(for: .milliseconds(25)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    func item(_ name: String) -> PhotoItem? { m.items.first { $0.id.lastPathComponent == name } }
    func press(_ k: String) async { LibraryHarness.press(k); await settle(250) }

    /// The frame the Loupe shows, at the clip's own size.
    func shown() -> CGImage? {
        let s = v.info.size
        guard s.width > 0 else { return nil }
        return CIContext().createCGImage(v.screen.snapshot(size: s), from: CGRect(origin: .zero, size: s), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
    func number() -> Int? { shown().flatMap(VideoSynth.number) }
    private func atRest() async { await wait("the seek") { !v.isSeeking }; await settle(150) }

    private func difference(_ a: CGImage?, _ b: CGImage?) -> Double {
        guard let a, let b else { return 1 }
        return (0..<VideoSynth.patches.count).compactMap { i in
            guard let x = VideoSynth.patch(i, of: a), let y = VideoSynth.patch(i, of: b) else { return nil }
            return max(abs(x.r - y.r), abs(x.g - y.g), abs(x.b - y.b))
        }.max() ?? 1
    }

    private func make() throws {
        let fm = FileManager.default
        for u in [clips, dir.appendingPathComponent("snapshots"), dir.appendingPathComponent("Out")] { try? fm.removeItem(at: u); try fm.createDirectory(at: u, withIntermediateDirectories: true) }
        func clip(_ n: String, _ set: (inout VideoSynth.Options) -> Void) throws {
            var o = VideoSynth.Options()
            set(&o)
            try VideoSynth.write(to: clips.appendingPathComponent(n), o)
        }
        try clip("boats.mov") { $0.size = CGSize(width: 1280, height: 720); $0.seconds = 4; $0.sound = true; $0.captureDate = Date(timeIntervalSince1970: 1_714_581_012); $0.camera = "Test Camera" }
        try clip("pier.mp4") { $0.size = CGSize(width: 640, height: 360); $0.seconds = 75; $0.frameRate = 10; $0.turn = 90 }
        try clip("tide.mov") { $0.size = CGSize(width: 3840, height: 2160); $0.seconds = 6; $0.codec = .hevc; $0.busy = true; $0.sound = true }
        try Data("not a film".utf8).write(to: clips.appendingPathComponent("damaged.mov"))
        try Data().write(to: clips.appendingPathComponent("empty.mp4"))
        for i in 1...3 { try PhotoMergeSynth.writeScene(to: clips.appendingPathComponent("photo\(i).jpg"), width: 900, height: 600, seed: UInt64(i * 11)) }
    }

    func run() async {
        guard ProcessInfo.processInfo.environment["PHOTON_LIBRARY_DIR"] != nil else { print("FAIL set PHOTON_LIBRARY_DIR to a scratch folder"); return }
        do { try make() } catch { check(false, "the clips are made: \(error.localizedDescription)"); return }
        let originals = Dictionary(uniqueKeysWithValues: ["boats.mov", "pier.mp4", "tide.mov", "damaged.mov", "empty.mp4"].map { ($0, try? Data(contentsOf: clips.appendingPathComponent($0))) })
        v.showsFrames = false; v.muted = false; v.volume = 1                     // as loud as it goes: still silent here
        m.open(clips)
        await settle(900)
        await grid()
        await loupe()
        await trim()
        await capture()
        await settings()
        await develop()
        await export()
        await broken()
        await big()
        v.close()
        m.flushSaves()
        check(originals.allSatisfy { n, d in (try? Data(contentsOf: clips.appendingPathComponent(n))) == d }, "no clip's file was touched")
        print("video suite: \(passes) passed, \(failures) failed")
    }

    // MARK: Grid

    private func grid() async {
        m.goToGrid()
        await wait("the thumbnails") { VideoLibrary.shared.clips.count == 5 && m.thumbnails.count >= 6 }
        await settle(800)
        check(m.items.count == 8 && m.items.filter(\.isVideo).count == 5, "clips are listed with the photos: \(m.items.count)")
        let info = VideoLibrary.shared.clips
        check(info[clips.appendingPathComponent("pier.mp4")]?.info.duration.rounded() == 75, "the badges have the lengths")
        check(info[clips.appendingPathComponent("damaged.mov")]?.info.isPlayable == false && info[clips.appendingPathComponent("empty.mp4")]?.info.isPlayable == false, "a damaged and an empty clip are listed and marked")
        snap("grid")
        m.catalog.updateFilter { $0.kinds = [.video] }
        await settle(300)
        check(m.visibleItems.count == 5 && m.visibleItems.allSatisfy(\.isVideo), "the Kind filter shows the videos")
        m.catalog.clearFilter()
        // hover-scrub: a fast pointer, then where it stopped
        guard let boats = item("boats.mov") else { check(false, "boats.mov is there"); return }
        let hover = VideoHover.shared, before = hover.made
        var last: CGImage?
        // a busy Mac can hold the pointer still for longer than a rest: each of those may have its very frame
        var rests = 0, asked = ContinuousClock.now
        for i in 0...60 {
            if i > 0, ContinuousClock.now - asked >= VideoHover.rest { rests += 1 }
            asked = .now
            hover.ask(boats, m.settings(for: boats.id), at: Double(i) / 120) { last = $0 }
            try? await Task.sleep(for: .milliseconds(6))
        }
        await wait("the frame", seconds: 3) { last.flatMap(VideoSynth.number) == 60 }
        let n = last.flatMap(VideoSynth.number) ?? -1
        check(n == 60, "hover-scrub ends on the frame under the pointer: \(n) of 60")
        check(hover.made - before <= 62 + rests, "and made \(hover.made - before) pictures for 61 moves (\(rests) long pauses)")
        hover.stop()
    }

    // MARK: Loupe

    private func loupe() async {
        guard let boats = item("boats.mov") else { return }
        m.select(boats.id)
        m.goToLoupe()
        await wait("the clip") { v.id == boats.id && !v.isLoading && v.info.isPlayable }
        await atRest()
        await settle(500)
        check(number() == 0 && !v.isPlaying, "the Loupe opens a clip on its poster frame: \(number() ?? -1)")
        check(v.player != nil && v.isSilent, "nothing is heard in a harness run")
        snap("loupe")
        await press("space")
        check(v.isPlaying, "Space plays")
        await wait("a second of it", seconds: 5) { v.time > 1.2 }
        snap("loupe-playing")
        await press("space")
        let c = v.screen.counts
        check(!v.isPlaying && v.time > 0.8, String(format: "Space pauses, at %.2f s", v.time))
        check(c.shown > 25 && c.dropped <= c.shown / 10, String(format: "720p: %d frames shown, %d dropped, started after %.2f s, a frame %.1f ms, the slowest %.0f, the display %.0f", c.shown, c.dropped, c.started, 1000 * c.total / Double(max(1, c.shown)), 1000 * c.slowest, 1000 * c.waited))
        // scrub, step
        v.scrub(to: 2.01)
        await atRest()
        check(number() == 60, "the scrub bar shows the frame there: \(number() ?? -1)")
        v.step(1); await atRest()
        check(number() == 61, "one frame on: \(number() ?? -1)")
        v.step(-1); await atRest(); v.step(-1); await atRest()
        check(number() == 59, "two back: \(number() ?? -1)")
        // to the end
        v.scrub(to: 3.6)
        await atRest()
        v.play()
        await wait("the end", seconds: 5) { !v.isPlaying }
        check(!v.isPlaying && abs(v.time - 4) < 0.1 && (number() ?? 0) >= 118, String(format: "it stops at the end: %.2f s, frame %d", v.time, number() ?? -1))
        v.play(); await settle(300)
        check(v.isPlaying && v.time < 1, "and plays from the beginning again")
        v.pause()
    }

    private func trim() async {
        let steps = m.currentID.flatMap { m.history[$0]?.undo.count } ?? 0
        v.showsFrames = true
        await wait("the strip") { v.strip.count == VideoSession.stripCount }
        v.beginTrim(); for t in [0.3, 0.7, 1.0] { v.trim(start: t); await settle(40) }; v.endTrim()
        v.beginTrim(); for t in [3.5, 2.8, 2.5] { v.trim(end: t); await settle(40) }; v.endTrim()
        await atRest()
        check(m.edit.clip.trimStart == 1 && m.edit.clip.trimEnd == 2.5, "the handles trim it: \(m.edit.clip)")
        check((m.currentID.flatMap { m.history[$0]?.undo.count } ?? 0) == steps + 2, "one step in History for each drag: \(m.currentID.flatMap { m.history[$0]?.undo.map(\.label) } ?? [])")
        snap("trim")
        v.scrub(to: 0); await atRest()
        check(number() == 30, "scrubbing stays in the trim: \(number() ?? -1)")
        v.play()
        await wait("the end", seconds: 6) { !v.isPlaying }
        await settle(200)
        check(abs(v.time - 2.5) < 0.1 && abs((number() ?? 0) - 74) <= 1, String(format: "playing ends at the trim: %.2f s, frame %d", v.time, number() ?? -1))
        v.scrub(to: 2.01); await atRest()
        v.setPoster()
        func thumbnail() -> Int? { m.currentID.flatMap(m.thumbnail)?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(VideoSynth.number) }
        await wait("its thumbnail", seconds: 10) { thumbnail() == 60 }
        check(m.edit.clip.poster.map { abs($0 - 2) < 0.02 } == true, "Set Poster Frame: \(m.edit.clip.poster ?? -1)")
        check(thumbnail() == 60, "the thumbnail is that frame: \(thumbnail() ?? -1)")
    }

    private func capture() async {
        guard let boats = item("boats.mov") else { return }
        m.quickNudge(.exposure, by: 0.33); m.quickNudge(.vibrance, by: 20)
        await atRest()
        await settle(300)
        let clip = shown()
        v.capture()
        await wait("the capture") { !v.isCapturing && item("boats-frame-1.jpg") != nil }
        await settle(900)
        guard let made = item("boats-frame-1.jpg") else { check(false, "Capture Frame makes a photo: \(m.alert ?? "-")"); return }
        check(m.currentID == boats.id, "the clip stays open")
        let a = m.metadata(boats.id).stack, b = m.metadata(made.id).stack
        check(a != nil && a?.id == b?.id && a?.top == true && b?.top == false, "it's stacked under the clip")
        let e = m.settings(for: made.id)
        check(e.light.exposure == m.edit.light.exposure && e.video == nil, "it has the clip's settings")
        if let src = try? SourceImage(url: made.master, isRAW: false) {
            let img = Pipeline.render(src, e, maxDimension: nil)
            let cg = CIContext().createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let d = difference(clip, cg)
            check(d < 0.02 && cg.flatMap(VideoSynth.number) == 60, String(format: "and looks as the clip does: %.3f apart", d))
        } else { check(false, "the captured frame opens") }
    }

    // MARK: Settings

    private func settings() async {
        guard let boats = item("boats.mov"), let photo = item("photo1.jpg") else { return }
        // while it plays
        v.scrub(to: 0); await atRest()
        let was = shown()
        v.play()
        m.quickNudge(.exposure, by: 1)
        var changed = false
        while v.isPlaying, !changed { changed = difference(was, shown()) > 0.05; await settle(20) }
        check(changed, "a change shows while it plays")
        v.pause()
        snap("quick-develop")
        let before = m.edit
        m.quickNudge(.clarity, by: 20)
        await settle(150)
        check(m.edit == before && m.catalog.toast?.text.contains("Clarity") == true, "Clarity says that it isn't for video: \(m.catalog.toast?.text ?? "-")")
        m.rotate(clockwise: true)
        check(m.edit == before && m.catalog.toast?.text.contains("Rotate") == true, "so does Rotate")
        // from a photo to a clip
        m.select(photo.id); await settle(500)
        var e = EditSettings()
        e.light.contrast = 30; e.light.shadows = 40; e.light.saturation = 15; e.crop.w = 0.5
        m.edit = e
        m.copySettings()
        m.select(boats.id); await settle(400)
        m.pasteSettings()
        await settle(200)
        check(m.edit.light.contrast == 30 && m.edit.light.saturation == 15 && m.edit.light.shadows == 0 && m.edit.clip == before.clip, "settings paste onto a clip, its trim stays")
        check(m.catalog.toast?.text.contains("Shadows") == true, "and what didn't go along is said: \(m.catalog.toast?.text ?? "-")")
        m.undoLast()
        await settle(200)
        check(m.edit == before, "⌘Z takes it back")
        m.quickAuto(tone: true)
        await wait("Auto") { !m.quickAutoRunning }
        await settle(200)
        check(m.edit.light.highlights == 0 && m.edit.light.shadows == 0 && m.edit != before, "Auto Tone uses what video has")
        m.undoLast()
    }

    private func develop() async {
        m.goToDevelop()
        await settle(900)
        check(v.id == nil, "Develop lets the clip go")
        snap("develop")
        let e = m.edit
        m.edit.light.dehaze = 40
        check(m.edit == e, "Develop changes nothing on it")
        m.goToLoupe()
        await settle(400)
    }

    private func export() async {
        guard let boats = item("boats.mov"), let photo = item("photo2.jpg") else { return }
        ExportHarness.session = nil
        m.selection = [boats.id, photo.id]
        m.exportSheet = true
        await wait("the dialog", seconds: 5) { ExportHarness.session != nil }
        guard let s = ExportHarness.session else { check(false, "Export… opens"); return }
        await settle(1200)
        s.options.video = VideoExportOptions(format: .h264, quality: .medium)
        s.destination = ExportDestination(.folder, path: dir.appendingPathComponent("Out").path, subfolder: "")
        await settle(700)
        snap("export-dialog")
        s.begin([boats, photo], model: m)
        await wait("the export", seconds: 90) { s.outcomes != nil }
        await settle(500)
        snap("export-done")
        let out = dir.appendingPathComponent("Out"), files = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted()
        check(files == ["boats.mp4", "photo2.jpg"], "the clip and the photo: \(files)")
        let i = VideoInfo.read(out.appendingPathComponent("boats.mp4"))
        check(abs(i.duration - 1.5) < 0.05 && i.size == CGSize(width: 1280, height: 720) && i.audio != nil, "trimmed, with its sound: \(i.duration) s \(i.sizeLabel) \(i.audio ?? "silent")")
        check(abs((i.captureDate ?? .distantPast).timeIntervalSince1970 - 1_714_581_012) <= 1, "with its capture date")
        let a = VideoFrames.thumbnail(out.appendingPathComponent("boats.mp4"), at: 1, maxPixel: 1280)
        v.open(boats, m)
        await wait("the clip") { !v.isLoading && v.info.isPlayable }
        v.scrub(to: 2); await atRest()
        let d = difference(a, shown())
        check(d < 0.03 && a.flatMap(VideoSynth.number) == 60, String(format: "and it looks as the Loupe does: %.3f apart, frame %d", d, a.flatMap(VideoSynth.number) ?? -1))
        m.exportSheet = false
        await settle(600)
        // stopped part of the way through a clip
        guard let tide = item("tide.mov") else { return }
        let half = dir.appendingPathComponent("Half", isDirectory: true)
        try? FileManager.default.removeItem(at: half)
        ExportHarness.session = nil
        m.exportSheet = true
        await wait("the dialog", seconds: 5) { ExportHarness.session != nil }
        guard let t = ExportHarness.session else { return }
        t.options.video = VideoExportOptions(format: .hevc)
        t.destination = ExportDestination(.folder, path: half.path, subfolder: "")
        t.begin([tide], model: m)
        await wait("some of it", seconds: 30) { (VideoExporter.current?.done ?? 0) > 0.05 }
        await settle(550)
        snap("export-running")
        t.cancel()
        await wait("the end of it", seconds: 20) { t.outcomes != nil }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: half.path)) ?? []
        check(t.outcomes?.allSatisfy { $0.exported == 0 } == true && left.isEmpty, "cancelled in the middle of a clip, nothing is left: \(left)")
        m.exportSheet = false
        await settle(600)
        // the Import window
        m.importPhotos(from: .folder(clips))
        await wait("its list", seconds: 10) { (m.importSession?.candidates.count ?? 0) > 0 }
        await settle(1200)
        check(m.importSession?.candidates.filter { PhotoScanner.isVideo($0.master) }.count == 5, "Import lists the clips")
        snap("import")
        m.importSession = nil
        await settle(600)
        // Metadata, and the views that show clips by their poster frame
        let panel = NSHostingView(rootView: MetadataPanel(model: m, item: boats).frame(width: 290).padding(8).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
        await wait("its facts", seconds: 5) { m.photoInfo(boats).video != nil }
        panel.frame = CGRect(origin: .zero, size: panel.fittingSize)
        panel.layoutSubtreeIfNeeded()
        if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
            panel.cacheDisplay(in: panel.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshots/metadata.png"))
        }
        check(m.photoInfo(boats).video?.audio != nil && m.photoInfo(boats).captureDate != nil, "Metadata knows its sound and date")
        m.select(boats.id); m.select(photo.id, extend: true)
        for (key, name) in [("c", "compare"), ("n", "survey")] {
            await press(key)
            await settle(900)
            snap(name)
            check(v.id == nil, "\(name.capitalized) shows the poster frame, and nothing plays")
        }
        m.select(boats.id)
        m.goToLoupe()
        await settle(400)
    }

    private func broken() async {
        for n in ["damaged.mov", "empty.mp4"] {
            guard let i = item(n) else { check(false, "\(n) is listed"); continue }
            m.select(i.id)
            await wait("it") { v.id == i.id && !v.isLoading }
            await settle(400)
            v.toggle(); v.step(1); v.scrub(to: 1); v.setPoster(); v.capture()
            check(!v.isPlaying && v.info.problem != nil && m.edit.isDefault, "\(n): \(v.info.problem ?? "-")")
            check(m.alert == nil, "no alert: \(m.alert ?? "-")")
        }
        snap("damaged")
    }

    // MARK: 4K

    private func big() async {
        guard let tide = item("tide.mov") else { return }
        m.select(tide.id)
        await wait("the clip") { v.id == tide.id && !v.isLoading && v.info.isPlayable }
        var e = EditSettings()
        e.light.exposure = 0.4; e.light.contrast = 20; e.light.vibrance = 25; e.light.temperature = 8; e.light.whites = 10; e.light.blacks = -10
        e.toneCurve.lights = 12; e.toneCurve.darks = -8
        e.colorGrading.shadows.hue = 220; e.colorGrading.shadows.saturation = 18
        m.edit = e
        await atRest()
        for name in ["", " again"] {
            v.play()
            await wait("the end", seconds: 12) { !v.isPlaying }
            let c = v.screen.counts
            print(String(format: "  4K30 with settings%@: %d shown, %d dropped, a frame takes %.1f ms on average and %.1f at most, the display's longest wait %.0f ms, started after %.2f s, view %.0f px wide", name, c.shown, c.dropped, 1000 * c.total / Double(max(1, c.shown)), 1000 * c.slowest, 1000 * c.waited, c.started, v.screen.layer.drawableSize.width))
            if !name.isEmpty { check(c.shown + c.dropped > 150 && c.dropped <= 9, "4K with settings plays smoothly: \(c.dropped) of \(c.shown + c.dropped) frames dropped") }
        }
        snap("4k")
        // the same frame for a window as wide as a large screen, all of the GPU's work
        let wide = CIContext(mtlDevice: PreviewContext.device, options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh]), box = CGSize(width: 3456, height: 1944)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(box.width), Int(box.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pb)
        if let pb {
            var times: [Double] = []
            for _ in 0..<12 {
                let from = CACurrentMediaTime(), d = CIRenderDestination(pixelBuffer: pb)
                _ = try? wide.startTask(toRender: v.screen.snapshot(size: box), to: d).waitUntilCompleted()
                times.append(1000 * (CACurrentMediaTime() - from))
            }
            let mid = times.dropFirst(2).sorted()[5]
            check(mid < 33, String(format: "a frame for a view 3456 px wide takes %.1f ms, GPU included (33 to spare)", mid))
        }
        let from = Probe.footprintMB
        var most = from
        for i in 0..<300 {
            v.scrub(to: Double((i * 37) % 180) / 30)
            try? await Task.sleep(for: .milliseconds(12))
            most = max(most, Probe.footprintMB)
        }
        await atRest()
        check(most - from < 500, String(format: "scrubbing 4K 300 times takes %.0f MB more at most, %.0f after", most - from, Probe.footprintMB - from))
        let hover = VideoHover.shared, at = Probe.footprintMB
        for i in 0..<200 { hover.ask(tide, m.edit, at: Double(i % 100) / 100) { _ in }; try? await Task.sleep(for: .milliseconds(8)) }
        await settle(400)
        hover.stop()
        check(Probe.footprintMB - at < 300, String(format: "and hovering takes %.0f MB", Probe.footprintMB - at))
    }
}
