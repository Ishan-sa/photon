import AppKit
import PhotonCore
import SwiftUI

/// `--ps-timeline-suite <dir>`: Window ▸ Timeline on a scratch document: frames made, edited, tweened,
/// played on the canvas (stepped by hand, so a busy Mac changes nothing), and saved as a GIF through
/// Save for Web. Prints PASS or FAIL per check and writes pictures.
@MainActor enum TimelineHarness {
    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-timeline-suite"), i + 1 < a.count, let doc = DocumentSession.shared.active else { return }
        let dir = URL(fileURLWithPath: a[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func until(_ test: () -> Bool) async -> Bool { for _ in 0..<600 { if test() { return true }; await wait(100) }; return false }
        defer { print("timeline suite: \(passed) passed, \(failed) failed") }

        let ws = WorkspaceController.shared
        if !ws.layout.timelineVisible { PSShortcutActions.perform("window.timeline") }
        check("Window ▸ Timeline opens it", ws.showsTimeline)

        // a sign that slides in over a sky, and a sun that comes up
        var sky = DocLayer(.fill(FillContent(.solid(RGB(0.35, 0.62, 0.9)))), name: "Sky")
        sky.visible = true
        let pkg = doc.package, cw = doc.document.canvas.width, ch = doc.document.canvas.height
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch { for x in 0..<cw where hypot(Double(x) - 700, Double(y) - 480) < 80 { let k = (y * cw + x) * 4; px[k] = 255; px[k + 1] = 209; px[k + 2] = 51; px[k + 3] = 255 } }
        doc.change(label: "Set Up") { d in
            _ = try? RefineEdgeDocument.newPixelLayer(RGBABitmap(width: cw, height: ch, pixels: px), matte: SelectionMatte(width: cw, height: ch, fill: 1), asMask: false, name: "Sun", above: nil, in: &d, package: pkg)
        }
        guard let sun = doc.document.layers.last, let y0 = sun.content.transform?.y else { check("the sun is drawn", false); return }
        var title = DocLayer(.text(TextContent(runs: [{ var r = TextRun("OPEN HOUSE"); r.size = 80; r.color = .white; return r }()], transform: LayerTransform(x: 260, y: 200))), name: "Title")
        title.opacity = 0
        doc.change(label: "Set Up") { $0.layers = [sky, sun, title] }
        let W = Double(doc.document.canvas.width)

        doc.createFrameAnimation()
        check("Create Frame Animation", doc.document.animation?.frames.count == 1)
        doc.newFrame()
        doc.change(label: "Move") { d in
            d.update(sun.id) { $0.content.transform?.y = y0 - 340 }
            d.update(title.id) { $0.content.transform?.x = W / 2; $0.opacity = 1 }
        }
        let two = doc.document.animation!.frames.map(\.id)
        check("an edit is the second frame's alone", doc.document.animation?.frames[0][sun.id]?.transform?.y == y0 && doc.document.animation?.frames[1][sun.id]?.transform?.y == y0 - 340)
        let steps = doc.historyLabels.count
        doc.selectFrame(two[0])
        check("a frame is shown without a History step", doc.document.layer(sun.id)?.content.transform?.y == y0 && doc.historyLabels.count == steps)
        doc.selectFrame(two[1], range: true)
        check("⇧-click selects a run", doc.pickedFrames == Set(two))

        TweenDialog.present(doc)
        await wait(400)
        check("Tween opens", PSDialog.isOpen)
        shoot(NSApp.windows.first { $0.isSheet }?.contentView, dir.appendingPathComponent("1-tween.png"))
        PSDialog.closeCurrent()
        var o = TweenOptions(); o.count = 3
        doc.tweenFrames(o)
        let ys = doc.document.animation!.frames.map { $0[sun.id]!.transform!.y }
        check("three frames between: \(ys)", ys == (0..<5).map { y0 - 85 * Double($0) })
        check("the new ones are selected", doc.pickedFrames.count >= 3)
        doc.undo()
        check("undo takes the tween back", doc.document.animation?.frames.count == 2)
        doc.redo()
        check("redo", doc.document.animation?.frames.count == 5)
        doc.selectAllFrames(); doc.setFrameDelay(0.1)
        doc.selectFrame(doc.document.animation!.frames[4].id); doc.setFrameDelay(1)
        check("delays", doc.document.animation?.frames.map(\.delay) == [0.1, 0.1, 0.1, 0.1, 1])

        // playing: the canvas gets each frame, the document stays as it is
        let player = FramePlayer.shared
        doc.setLooping(2)
        let before = doc.document
        player.play(doc, timed: false)
        var seen = [doc.shownDocument.layer(sun.id)?.content.transform?.y ?? -1]
        for _ in 0..<9 { if player.advance() { seen.append(doc.shownDocument.layer(sun.id)?.content.transform?.y ?? -1) } }
        check("plays twice from the first: \(seen.count)", seen == ys + ys && player.isPlaying(doc))
        check("the document isn't touched by playing", doc.document == before)
        check("and then stops", !player.advance() && !player.playing && doc.document == before)
        doc.setLooping(0)
        player.play(doc, timed: false)
        for _ in 0..<7 { player.advance() }
        check("Forever goes round", player.playing)
        player.stop()
        check("the frame it stops on is selected", doc.document.animation?.currentIndex == 2 && doc.document.layer(sun.id)?.content.transform?.y == y0 - 170)
        player.play(doc, timed: false)
        doc.change(label: "Opacity") { $0.update(sky.id) { $0.opacity = 0.9 } }
        check("an edit shows at once and stops it", doc.shownDocument == doc.document && !player.advance() && !player.playing)
        doc.undo()
        player.play(doc)
        check("it moves by itself", await until { player.frame != nil && player.frame != doc.document.animation?.current })
        player.stop()

        // the panel, and Save for Web
        doc.selectFrame(doc.document.animation!.frames[2].id)
        let thumbs = FrameThumbs()
        await thumbs.update(doc, wait: false)
        check("a small picture of each frame", thumbs.images.count == 5)
        for (n, f) in doc.document.animation!.frames.enumerated() { if let img = thumbs.images[f.id] { write(img, dir.appendingPathComponent("2-frame\(n + 1).png")) } }
        await wait(1200)
        shoot(NSApp.windows.first { $0.isVisible && $0.contentView != nil && !$0.isSheet && $0.frame.width > 800 }?.contentView, dir.appendingPathComponent("3-panel.png"))

        let m = SaveForWebModel(doc: doc)
        m.tab = .optimized
        m.panes[0] = WebSettings.preset("GIF 128 Dithered")!
        PSDialog.present { close in SaveForWebView(model: m, close: close) }
        m.start()
        check("Save for Web makes an animated GIF", await until { m.output(0)?.frames == 5 && m.busy.isEmpty })
        check("it opens at the current frame", m.frame == 2 && m.frameCount == 5 && m.writesAnimation)
        let third = m.results[0].map { WebOptimize.rgba($0.image, space: CGColorSpace(name: CGColorSpace.sRGB)!).bytes }
        m.frame = 0
        let first = m.results[0].map { WebOptimize.rgba($0.image, space: CGColorSpace(name: CGColorSpace.sRGB)!).bytes }
        check("another frame is another picture", third != nil && first != nil && third != first)
        m.frame = 3
        await wait(400)
        let web = dir.appendingPathComponent("4-save-for-web.png")
        shoot(NSApp.windows.first { $0.isSheet }?.contentView, web)
        // 900 px at 100% is wider than its pane: under the settings, below the last of them, there's nothing of it
        let beside = (try? Data(contentsOf: web)).flatMap(NSBitmapImageRep.init(data:)).flatMap { r in
            r.colorAt(x: r.pixelsWide * 885 / 1250, y: r.pixelsHigh * 590 / 724)?.usingColorSpace(.sRGB)
        }
        check("Save for Web's picture stays in its pane", m.zoom == 1 && beside.map { $0.blueComponent < 0.3 } == true)
        if let f = m.results[0]?.files.first {
            try? f.output.data.write(to: dir.appendingPathComponent("open-house.gif"))
            let back = WebOptimize.decodeFrames(f.output.data)
            check("the file has the frames and their delays", back.map(\.delay) == [0.1, 0.1, 0.1, 0.1, 1])
            for (n, b) in back.enumerated() { write(b.image, dir.appendingPathComponent("5-gif\(n + 1).png")) }
        }
        var png = WebSettings.preset("PNG-24")!
        m.current = png
        check("a PNG-24 has the one frame", await until { m.busy.isEmpty && m.output(0)?.settings.format == .png24 } && m.output(0)?.frames == 1)
        png.animated = true
        m.current = png
        check("or, with Animated, all of them", await until { m.busy.isEmpty && m.output(0)?.frames == 5 })
        PSDialog.closeCurrent()

        doc.deletePickedFrames()
        check("Delete Frame", doc.document.animation?.frames.count == 4)
        doc.copyFrames(); doc.pasteFrames(.after)
        check("Copy and Paste Frame", doc.document.animation?.frames.count == 5)
        doc.makeFramesFromLayers()
        check("Make Frames From Layers", doc.document.animation?.frames.count == 3)
        doc.deleteFrameAnimation()
        check("Delete Animation", doc.document.animation == nil)
        await VideoTimelineHarness.run(doc, dir, check)
        check("no message was left open", DocumentSession.shared.alert == nil)
    }

    static func write(_ cg: CGImage, _ url: URL) { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url) }
    static func shoot(_ v: NSView?, _ url: URL) {
        guard let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
