import AppKit
import PhotonCore

extension PSHarness {
    /// The photos of the folder opened with `--open`, for the frames suite.
    static func frameFiles(_ a: [String]) -> [URL] {
        guard let i = a.firstIndex(of: "--open"), a.indices.contains(i + 1) else { return [] }
        let f = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: a[i + 1]), includingPropertiesForKeys: nil)) ?? []
        return f.filter(DocumentFactory.isPhoto).sorted { $0.path < $1.path }
    }
}

/// `--ps-frames`: the Frame tool through its canvas events, placing and dropping photos, on a
/// scratch document. Prints PASS or FAIL per check and leaves frames up for the picture.
enum FramesHarness {
    @MainActor static func run(_ a: [String], files: [URL]) async {
        let session = DocumentSession.shared
        guard a.contains("--ps-frames"), let doc = session.active else { return }
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 200) async { try? await Task.sleep(for: .milliseconds(ms)) }
        guard let photo = files.first else { print("frames suite: 0 passed, 1 failed (no photo in the folder)"); return }
        let tool = FrameToolHandler.shared
        func event(_ x: Double, _ y: Double, _ m: NSEvent.ModifierFlags = [], clicks: Int = 1) -> CanvasEvent {
            let p = CGPoint(x: x, y: y); return CanvasEvent(point: p, viewPoint: doc.mapping.toView(p), modifiers: m, clickCount: clicks)
        }
        func go(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double, _ m: NSEvent.ModifierFlags = []) {
            tool.down(event(x, y, m), doc: doc, session: session)
            for k in [0.5, 1.0] { tool.drag(event(x + (x2 - x) * k, y + (y2 - y) * k, m), doc: doc, session: session) }
            tool.up(event(x2, y2, m), doc: doc, session: session)
        }
        var active: DocLayer? { doc.activeLayer }
        func box() -> CGRect? { active.flatMap { FrameOps.rect(of: $0, in: doc.document) } }
        func isAt(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool {
            box().map { abs($0.minX - x) < 0.001 && abs($0.minY - y) < 0.001 && abs($0.width - w) < 0.001 && abs($0.height - h) < 0.001 } == true
        }
        func picture() -> CGRect? { active.flatMap { DocumentRenderer.bounds(of: $0, in: doc.document) } }
        let snap = PSViewOptions.shared.snap
        PSViewOptions.shared.snap = false
        defer { PSViewOptions.shared.snap = snap }

        session.tool = .frame
        await wait(400)
        let start = doc.document
        go(50, 60, 350, 260)
        check("a drag draws an empty frame", active?.isEmptyFrame == true && active?.name == "Frame 1" && isAt(50, 60, 300, 200))
        doc.undo()
        check("one step to undo", doc.document == start)
        doc.redo()
        if let f = doc.document.allLayers.first(where: \.isFrame) { doc.select([f.id]) }
        go(350, 260, 370, 290)
        check("a handle sizes it", isAt(50, 60, 320, 230))
        go(100, 100, 130, 90)
        check("a drag inside moves it", isAt(80, 50, 320, 230))
        session.place([photo], into: doc, at: CGPoint(x: 200, y: 150))
        let fills = picture()
        check("a photo dropped on it goes in and fills it", active?.isFrame == true && active?.isEmptyFrame == false && fills?.insetBy(dx: -0.5, dy: -0.5).contains(box() ?? .infinite) == true
              && isAt(80, 50, 320, 230) && !doc.transformState.isActive)
        check("named after it", active?.name == photo.deletingPathExtension().lastPathComponent + " Frame")
        go(200, 150, 230, 170)
        check("the frame and photo move together", isAt(110, 70, 320, 230) && abs((picture()?.midX ?? 0) - (fills?.midX ?? 0) - 30) < 0.01)
        tool.down(event(200, 150, clicks: 2), doc: doc, session: session); tool.up(event(200, 150, clicks: 2), doc: doc, session: session)
        let before = picture()
        go(200, 150, 180, 150)
        check("after a double-click the photo moves inside", isAt(110, 70, 320, 230) && abs((picture()?.midX ?? 0) - (before?.midX ?? 0) + 20) < 0.01)
        tool.down(event(200, 150, clicks: 2), doc: doc, session: session); tool.up(event(200, 150, clicks: 2), doc: doc, session: session)
        check("and again both", active?.vectorMask?.linked == true && box().map { abs($0.minX - 110) + abs($0.width - 320) < 0.01 } == true)
        if let id = active?.id { doc.frameEdit("Fit in Frame") { try FrameOps.fit(.fit, id, in: &$0) } }
        check("Fit in Frame shows it whole", picture().map { (box() ?? .zero).insetBy(dx: -0.5, dy: -0.5).contains($0) } == true)
        if let id = active?.id { doc.frameEdit("Fill Frame") { try FrameOps.fit(.fill, id, in: &$0) } }

        FrameUI.shared.shape = .ellipse
        go(480, 60, 680, 160, .shift)
        check("⇧ draws a circle", active?.frame?.shape == .ellipse && isAt(480, 60, 200, 200))
        session.place([photo], into: doc, at: nil)
        check("Place goes into the selected frame", active?.frame?.shape == .ellipse && active?.isEmptyFrame == false)
        FrameUI.shared.shape = .rectangle
        go(700, 350, 760, 400, .option)
        check("⌥ draws from the middle", active?.isEmptyFrame == true && isAt(640, 300, 120, 100))

        // a photo layer taken into a frame
        doc.select(doc.document.layers.first.map { [$0.id] } ?? [])
        session.place([photo], into: doc, at: CGPoint(x: 300, y: 450))
        doc.cancelTransform()
        let loose = active, was = picture()
        check("dropped beside the frames it's a layer", loose?.isFrame == false && loose.map(FrameOps.takes) == true)
        doc.updateLayer(loose?.id ?? UUID(), label: "Transform") { $0.content.transform?.scaleX = 0.1; $0.content.transform?.scaleY = 0.1 }
        let small = picture() ?? .zero
        go(small.minX + 5, small.minY + 5, small.maxX - 5, small.maxY - 5)
        check("a frame drawn over a photo layer takes it", active?.id == loose?.id && active?.isFrame == true && picture() == small && was != nil)
        if let id = active?.id { doc.removeFrame(id) }
        check("Remove Frame leaves the photo", active?.isFrame == false && active?.vectorMask == nil && active?.name == loose?.name)
        doc.undo()
        if let id = loose?.id { doc.select([id]) }
        await wait(700)
        print("frames suite: \(passed) passed, \(failed) failed")
    }
}
