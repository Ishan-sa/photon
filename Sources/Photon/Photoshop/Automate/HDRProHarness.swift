import AppKit
import PhotonCore

/// Merge to HDR Pro's part of `--ps-automate`: both dialogs on a made bracket, and the documents that come out.
@MainActor enum HDRProHarness {
    static func run(_ check: (String, Bool, String) -> Void, picture: (String) -> Void) async {
        func wait(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func until(_ ok: () -> Bool) async { for _ in 0..<600 where !ok() { await wait(50) } }
        let session = DocumentSession.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hdrpro-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let made = await Task.detached { () -> PhotoMergeSynth.Bracket? in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let scene = dir.appendingPathComponent("scene.jpg")
            try? PhotoMergeSynth.writeScene(to: scene, width: 1500, height: 1000)
            return try? PhotoMergeSynth.bracket(from: scene, to: dir, maxEdge: nil)
        }.value
        guard let b = made else { return check("a bracket to work on", false, "") }
        HDRProModel.last = HDRPro()

        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for t in ["File", "Automate", "Merge to HDR Pro…"] {
            if let m = menu { m.delegate?.menuNeedsUpdate?(m); m.update(); hit = m.items.first { $0.title == t }; menu = hit?.submenu }
        }
        check("File ▸ Automate ▸ Merge to HDR Pro… is there", hit?.isEnabled == true, "")
        if let hit, let m = hit.menu { m.performActionForItem(at: m.index(of: hit)) }
        await wait(500)
        guard let m = HDRProModel.current else { return check("it opens", false, "") }
        m.use = .files
        check("it asks for the photos first", PSDialog.isOpen && !m.merging && m.photos.isEmpty, "")
        m.add([b.urls[0]]); m.start()
        check("one photo isn't a bracket", !m.merging, "")
        m.add(b.urls)
        check("a photo is in the list once", m.photos.map(\.url) == b.urls, "\(m.photos.count)")
        await wait(); picture("hdrpro-source")
        m.addOpen()
        check("Add Open Files adds the open documents", m.photos.count == 3 + session.documents.count && m.problem == nil, m.problem ?? "\(m.photos.count)")
        for p in m.photos.dropFirst(3) { m.picked = p.url; m.remove() }

        m.start(); await until { m.preview != nil && !m.working && !m.isDrawing && m.photos.allSatisfy { $0.thumbnail != nil } }
        let evs = m.photos.compactMap(\.ev)
        check("the merge shows, with each photo's exposure", m.preview != nil && evs.count == 3 && zip(evs, b.evs).allSatisfy { abs($0 - $1) < 0.2 }, "\(evs) \(m.problem ?? "")")
        check("a histogram of the light", m.histogram.count == 100 && m.histogram.max() == 1, "")
        await wait(); picture("hdrpro-32")
        func mean() -> Double {
            guard let i = m.preview else { return 0 }
            let p = MergePixels(CIImage(cgImage: i))
            return Double((0..<(p.w * p.h)).reduce(Float(0)) { $0 + p.lum($1) }) / Double(p.w * p.h)
        }
        let plain = mean()
        m.options.whitePoint = -2; await until { !m.isDrawing }
        check("the white point changes how it's shown", mean() < plain * 0.6, "\(plain) → \(mean())")
        m.options.removeGhosts = true; await until { !m.working && !m.isDrawing }
        check("Remove ghosts starts from the middle exposure", m.shownBase == 1, "\(m.shownBase)")
        m.options.base = 2; await until { !m.working && !m.isDrawing }
        check("another photo can be the one that counts", m.shownBase == 2 && m.canFinish, "\(m.shownBase)")
        m.toggle(2); await until { !m.working && !m.isDrawing }
        check("a photo can be left out", m.photos.map(\.on) == [true, true, false] && m.photos[2].ev == nil && m.options.base == nil && m.canFinish, "")
        m.toggle(1)
        check("two photos are the least", m.photos[1].on, "")
        m.toggle(2); m.options.bits = 16; await until { !m.working && !m.isDrawing }
        await wait(); picture("hdrpro-16")
        let count = session.documents.count
        m.options.bits = 32; m.options.whitePoint = -1; await until { m.canFinish && !m.isDrawing }
        m.run { HDRProModel.current?.stop(); HDRProModel.current = nil; PSDialog.closeCurrent() }
        await until { !m.making }; await wait(500)
        let d = session.active
        check("OK opens a 32-bit document", session.documents.count == count + 1 && d?.title == "Untitled_HDR" && d?.canvas.modeLabel == "RGB/32" && d?.document.layers.count == 1
              && d?.canvas.floatPreview?.exposure == -1 && d?.isDirty == true && !PSDialog.isOpen, "\(d?.title ?? "-") \(d?.canvas.modeLabel ?? "-") \(m.problem ?? "")")

        // again, to 8 bits: the settings are as they were left
        HDRProDialog.present(); await wait(400)
        guard let n = HDRProModel.current else { return check("it opens again", false, "") }
        check("the settings are as they were left", n.options.removeGhosts && n.options.whitePoint == -1 && n.options.base == nil, "")
        n.use = .files; n.add(b.urls); n.options.bits = 8; n.start(); await until { n.canFinish && !n.isDrawing }
        n.run { HDRProModel.current?.stop(); HDRProModel.current = nil; PSDialog.closeCurrent() }
        await until { !n.making }; await wait(400)
        check("to 8 bits, toned", session.active?.title == "Untitled_HDR2" && session.active?.canvas.modeLabel == "RGB/8" && session.active?.canvas.floatPreview == nil, session.active?.title ?? "-")

        // Cancel
        let open = session.documents.count
        HDRProDialog.present(); await wait(300)
        if let c = HDRProModel.current { c.use = .files; c.add(b.urls); c.start(); c.stop() }
        HDRProModel.current = nil; PSDialog.closeCurrent(); await wait(300)
        check("Cancel opens nothing", session.documents.count == open && !PSDialog.isOpen && session.alert == nil, session.alert ?? "")
        HDRProModel.last = HDRPro()
    }
}
