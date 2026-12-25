import AppKit
import PhotonCore
import SwiftUI

/// The video timeline's part of `--ps-timeline-suite`: bars, keyframes, a clip with sound, playing
/// (stepped by hand; nothing is ever heard), and Render Video. The clip is made here.
@MainActor enum VideoTimelineHarness {
    static func run(_ doc: DocumentModel, _ dir: URL, _ check: (String, Bool) -> Void) async {
        func wait(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func until(_ test: () -> Bool) async -> Bool { for _ in 0..<600 { if test() { return true }; await wait(100) }; return false }
        let W = Double(doc.document.canvas.width), H = Double(doc.document.canvas.height)
        let sky = DocLayer(.fill(FillContent(.solid(RGB(0.10, 0.16, 0.30)))), name: "Sky")
        let title = DocLayer(.text(TextContent(runs: [{ var r = TextRun("FOR SALE"); r.size = 80; r.color = .white; return r }()], transform: LayerTransform(x: W * 0.25, y: H * 0.85))), name: "Title")
        doc.change(label: "Set Up") { $0.layers = [sky, title] }
        doc.createVideoTimeline()
        check("Create Video Timeline: a bar for each layer", doc.document.video?.tracks.count == 2 && doc.document.video?.duration == 5)

        // keyframes, by editing with the stopwatch on
        doc.selectedLayerIDs = [title.id]
        doc.toggleStopwatch(title.id, .transform); doc.toggleStopwatch(title.id, .opacity)
        let steps = doc.historyLabels.count
        doc.movePlayhead(2)
        check("moving the playhead isn't a History step", doc.document.video?.time == 2 && doc.historyLabels.count == steps)
        doc.change(label: "Move") { $0.update(title.id) { $0.content.transform?.x = W * 0.75; $0.opacity = 0.5 } }
        check("an edit makes keyframes there", doc.document.video?[title.id]?.times(.transform) == [0, 2] && doc.document.video?[title.id]?.times(.opacity) == [0, 2])
        doc.movePlayhead(1)
        check("half way it's half way", abs((doc.document.layer(title.id)?.content.transform?.x ?? 0) - W / 2) < 0.01 && abs((doc.document.layer(title.id)?.opacity ?? 0) - 0.75) < 1e-9)
        doc.goToKeyframe(title.id, .transform, next: true)
        check("Go to next keyframe", doc.document.video?.time == 2)
        doc.toggleKeyframe(title.id, .opacity)
        check("the diamond takes one away", doc.document.video?[title.id]?.times(.opacity) == [0])
        doc.undo()
        check("undo", doc.document.video?[title.id]?.times(.opacity) == [0, 2])

        // a clip
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent("timeline-check-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: clip) }
        var o = VideoSynth.Options(); o.sound = true
        do { try VideoSynth.write(to: clip, o) } catch { check("a clip is made: \(error.localizedDescription)", false); return }
        doc.movePlayhead(0.5)
        doc.selectedLayerIDs = [sky.id]
        await doc.addVideoLayer(clip)
        guard let film = doc.activeLayer, let bar = doc.document.video?[film.id] else { check("New Video Layer", false); return }
        check("New Video Layer: above the active one, from the playhead", doc.document.layers.map(\.id) == [sky.id, film.id, title.id] && bar.start == 0.5 && bar.end == 2.5)
        await doc.addAudio(clip)
        check("Add Audio", doc.document.video?.audio.first?.start == 0.5)
        if let a = doc.document.video?.audio.first { doc.videoStep("Audio") { try $0.moveAudio(a.id, to: 2.5); try $0.setAudioFade(a.id, out: 0.5) } }

        // dragging a bar and its ends (what the panel does when a drag ends)
        doc.videoStep("Trim Clip") { try VideoTimelineView.finish(.init(id: film.id, part: .end, by: 9), &$0) }
        check("a clip's bar can't be longer than the clip", doc.document.video?[film.id]?.end == 2.5)
        doc.videoStep("Trim Clip") { try VideoTimelineView.finish(.init(id: film.id, part: .start, by: 0.5), &$0) }
        check("trimming the start goes into the clip", doc.document.video?[film.id]?.start == 1 && doc.document.video?[film.id]?.media?.sourceStart == 0.5)
        doc.videoStep("Fade") { try $0.setFade(film.id, in: 0.5, out: 0.5) }
        doc.movePlayhead(2)
        doc.splitAtPlayhead()
        check("Split at Playhead", doc.document.video?.tracks.filter { $0.media != nil }.map(\.start).sorted() == [1, 2] && doc.activeLayerID != film.id)
        doc.undo()
        check("undo puts it together", doc.document.video?.tracks.filter { $0.media != nil }.count == 1)

        // the picture on the canvas
        func picture(_ t: Double) -> [UInt8] {
            doc.movePlayhead(t)
            guard let cg = doc.renderer.cgImage(doc.renderer.render(doc.shownDocument, scale: 0.5), colorSpace: doc.document.canvas.colorSpace) else { return [] }
            TimelineHarness.write(cg, dir.appendingPathComponent("6-video-\(Int(t * 10)).png"))
            return WebOptimize.rgba(cg, space: CGColorSpace(name: CGColorSpace.sRGB)!).bytes
        }
        let shots = [0.5, 1.2, 1.6, 2.2].map(picture)
        check("the canvas follows the playhead", shots.allSatisfy { !$0.isEmpty } && Set(shots).count == 4)

        // playing
        let player = TimelinePlayer.shared
        doc.movePlayhead(0)
        let before = doc.document
        player.play(doc, timed: false)
        player.show(at: 1.02)
        check("playing shows the moment on the canvas", player.time == 1 && abs((doc.shownDocument.layer(title.id)?.content.transform?.x ?? 0) - W / 2) < 0.01)
        check("the document isn't touched by it", doc.document == before)
        check("at the end it stops, on the last frame", !player.show(at: 5) && !player.playing && doc.document.video?.time == doc.document.video?.lastFrame)
        player.loops = true
        player.play(doc, timed: false)
        check("Loop Playback goes round", player.show(at: 5) && player.time == 0)
        player.loops = false
        doc.change(label: "Opacity") { $0.update(sky.id) { $0.opacity = 0.9 } }
        check("an edit stops it", !player.show(at: 1) && !player.playing)
        doc.undo()
        doc.movePlayhead(0)
        player.play(doc)
        check("it moves by itself", await until { player.time > 0.2 })
        check("and no sound player was made", !player.hasSound)
        player.stop()

        // the panel, opened at the title's keyframes, and the dialogs
        doc.movePlayhead(1.5)
        doc.selectedLayerIDs = [title.id]
        await wait(1200)
        TimelineHarness.shoot(NSApp.windows.first { $0.isVisible && $0.contentView != nil && !$0.isSheet && $0.frame.width > 800 }?.contentView, dir.appendingPathComponent("7-video-panel.png"))
        let v = NSHostingView(rootView: VideoTimelineView(doc: doc, open: [title.id]).frame(width: 1000, height: 236).background(PSLook.dock).environment(\.colorScheme, .dark))
        v.frame = NSRect(x: 0, y: 0, width: 1000, height: 236)
        let holder = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)   // never shown
        holder.appearance = NSAppearance(named: .darkAqua)
        holder.contentView = v
        await wait(800)
        TimelineHarness.shoot(v, dir.appendingPathComponent("8-video-keyframes.png"))
        FadeDialog.present(doc, film.id)
        await wait(400)
        check("Fade opens", PSDialog.isOpen)
        TimelineHarness.shoot(NSApp.windows.first { $0.isSheet }?.contentView, dir.appendingPathComponent("9-fade.png"))
        PSDialog.closeCurrent()
        RenderVideoDialog.present(doc)
        await wait(400)
        check("Render Video opens", PSDialog.isOpen)
        TimelineHarness.shoot(NSApp.windows.first { $0.isSheet }?.contentView, dir.appendingPathComponent("10-render.png"))
        PSDialog.closeCurrent()

        // the movie
        let m = RenderVideoModel(doc), out = dir.appendingPathComponent("for-sale.mp4")
        m.o.width = 450; m.o.format = .hevc
        check("Render Video writes it", await m.render(to: out))
        let info = VideoInfo.read(out)
        check("every frame, at the size, with sound: \(m.made?.frames ?? 0)", m.made?.frames == 150 && m.made?.size.width == 450 && info.audio != nil && abs(info.duration - 5) < 0.05)
        let task = Task { await m.render(to: dir.appendingPathComponent("stopped.mp4")) }
        _ = await until { (m.progress ?? 0) > 0 }
        m.cancel()
        let finished = await task.value
        check("Cancel leaves nothing", !finished && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("stopped.mp4").path))

        doc.deleteVideoTimeline()
        check("Delete Timeline", doc.document.video == nil)
        doc.createFrameAnimation(); doc.newFrame()
        doc.change(label: "Hide") { $0.update(title.id) { $0.visible = false } }
        doc.selectAllFrames(); doc.setFrameDelay(0.5)
        doc.convertToVideoTimeline()
        check("Convert to Video Timeline", doc.document.animation == nil && doc.document.video?.duration == 1 && doc.document.video?[title.id]?.times(.opacity) == [0, 0.5])
        doc.convertToFrameAnimation()
        check("Convert to Frame Animation", doc.document.video == nil && doc.document.animation?.frames.map(\.delay) == [0.5, 0.5])
        doc.deleteFrameAnimation()
    }
}
