import AppKit
import PhotonCore
import SwiftUI

/// `--ps-arrange-suite [folder]`: Window ▸ Arrange, New Window and the panes, with real clicks, drags and scrolls.
/// Prints PASS or FAIL per check, and saves pictures.
@MainActor final class ArrangeSuite {
    private let session = DocumentSession.shared
    private let folder: URL
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-arrange-suite"), a.indices.contains(i + 1), !a[i + 1].hasPrefix("--") else { return }
        let s = ArrangeSuite(folder: URL(fileURLWithPath: a[i + 1]))
        try? FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        await s.run()
        print("arrange: \(s.passed) passed, \(s.failed) failed")
    }
    private init(folder: URL) { self.folder = folder }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func wait(_ ok: () -> Bool) async -> Bool { for _ in 0..<80 { if ok() { return true }; await pause(50) }; return ok() }
    private func near(_ a: CGFloat, _ b: CGFloat, _ by: CGFloat = 0.01) -> Bool { abs(a - b) <= by * max(1, abs(b)) }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    private func picture(_ name: String) async { await pause(500); PSHarness.snapshot(to: folder.appendingPathComponent(name)) }

    private func item(_ title: String) -> (NSMenu, Int)? {
        guard let w = NSApp.mainMenu?.items.first(where: { $0.title == "Window" })?.submenu else { return nil }
        w.delegate?.menuNeedsUpdate?(w); w.update()
        guard let m = w.items.first(where: { $0.title == "Arrange" })?.submenu else { return nil }
        m.delegate?.menuNeedsUpdate?(m); m.update()
        return m.items.firstIndex { $0.title == title || $0.title.hasPrefix(title + " for ") }.map { (m, $0) }
    }
    private func menu(_ title: String) async {
        for _ in 0..<3 {
            if let (m, i) = item(title) { m.performActionForItem(at: i); await pause(500); return }
            await pause(200)
        }
        check("Window ▸ Arrange ▸ \(title) is in the menu", false)
    }

    private func spot(_ name: String) -> CGRect? {
        SuiteSpot.all.allObjects.first { $0.name == name && $0.window === window && $0.window != nil }.map { $0.convert($0.bounds, to: nil) }
    }
    private func mouse(_ from: CGPoint, to: CGPoint? = nil, _ mods: NSEvent.ModifierFlags = []) async {
        guard let w = window else { return }
        var steps: [(NSEvent.EventType, CGPoint)] = [(.leftMouseDown, from)]
        if let to { for i in 1...8 { let t = CGFloat(i) / 8; steps.append((.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))) } }
        steps.append((.leftMouseUp, to ?? from))
        for (t, p) in steps {
            if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await pause(40)
        }
        await pause(300)
    }
    private func middle(_ name: String) -> CGPoint? {
        guard let r = spot(name) else { check("“\(name)” is there", false); return nil }
        return CGPoint(x: r.midX, y: r.midY)
    }

    private func canvas(_ v: DocView) -> DocCanvasNSView? {
        guard let r = spot("Window \(session.title(v))") else { return nil }
        return DocCanvasNSView.everyone.first { $0.window === window && $0.window != nil && $0.convert($0.bounds, to: nil).insetBy(dx: -2, dy: -2).contains(CGPoint(x: r.midX, y: r.midY)) }
    }
    /// What a window shows at a canvas point, as it is drawn.
    private func shown(_ v: DocView, _ p: CGPoint) -> String {
        guard let c = canvas(v), let img = c.snapshotImage() else { return "no canvas" }
        let q = v.mapping(in: c.bounds.size).toView(p), k = CGFloat(img.width) / c.bounds.width
        var px = [UInt8](repeating: 0, count: 4)
        guard let one = img.cropping(to: CGRect(x: (q.x * k).rounded(.down), y: (q.y * k).rounded(.down), width: 1, height: 1)),
              let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "outside" }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return px[0] > 180 && px[1] < 100 ? "red" : px[2] > 180 && px[0] < 100 ? "blue" : px.prefix(3).allSatisfy { $0 > 240 } ? "white" : "\(px)"
    }
    private func box(_ r: CGRect, _ c: RGB, _ name: String) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: r.size)), fill: FillContent(.solid(c)), transform: LayerTransform(x: r.midX, y: r.midY))), name: name)
    }

    private func run() async {
        guard let d = session.active, let one = session.activeView else { check("a document", false); return }
        let red = RGB(1, 0.1, 0.1), blue = RGB(0.1, 0.2, 1)
        d.change(label: "Add") { $0.layers.append(self.box(CGRect(x: 380, y: 200, width: 40, height: 40), red, "Red")) }
        await pause(500)
        check("one document, one window", session.views.count == 1 && !session.panes.isTiled && one.leads)
        check("Tile needs two windows, New Window a document", item("Tile All Vertically").map { !$0.0.items[$0.1].isEnabled } == true && item("New Window").map { $0.0.items[$0.1].isEnabled } == true)

        // two windows of one document
        d.setZoom(1)
        await menu("New Window")
        guard session.views.count == 2, let two = session.activeView, two !== one else { check("New Window opens a second", false, "\(session.views.count)"); return }
        check("New Window opens a second, seen as the first was", session.documents.count == 1 && two.leads && !one.leads && near(two.effectiveZoom, 1) && session.title(two) == "\(d.title):2" && session.title(one) == "\(d.title):1")
        d.setZoom(2)
        check("each window has its own zoom", near(one.effectiveZoom, 1) && near(two.effectiveZoom, 2) && one.zoomLabel == "100%", "\(one.zoomLabel) \(two.zoomLabel)")
        await menu("2-up Vertical")
        check("2-up puts them side by side", session.panes.columns.count == 2 && session.panes.panes.count == 2 && session.activeView === two)
        check("both are drawn", await wait { shown(one, CGPoint(x: 400, y: 220)) == "red" && shown(two, CGPoint(x: 400, y: 220)) == "red" }, "\(shown(one, CGPoint(x: 400, y: 220))) \(shown(two, CGPoint(x: 400, y: 220)))")
        await picture("two-up.png")

        // an edit shows in both
        d.change(label: "Add") { $0.layers.append(self.box(CGRect(x: 420, y: 270, width: 60, height: 60), blue, "Blue")) }
        let mid = CGPoint(x: 450, y: 300)
        check("an edit shows in both windows", await wait { shown(one, mid) == "blue" && shown(two, mid) == "blue" }, "\(shown(one, mid)) \(shown(two, mid))")
        d.beginGesture(label: "Hide")
        d.live { $0.layers[$0.layers.count - 1].visible = false }
        check("so does a drag on its way", await wait { shown(one, mid) == "white" && shown(two, mid) == "white" }, "\(shown(one, mid)) \(shown(two, mid))")
        d.endGesture(); d.undo()
        check("undo shows in both", await wait { shown(one, mid) == "blue" && shown(two, mid) == "blue" })

        // a click makes the other active, and does nothing else
        session.tool = .brush
        let steps = d.document.layers.count
        if let p = middle("Window \(session.title(one))") { await mouse(p) }
        check("a click makes the other window active", session.activeView === one && one.leads && near(d.effectiveZoom, 1), "\(d.effectiveZoom)")
        check("…without painting, and the first keeps its zoom", d.document.layers.count == steps && near(two.effectiveZoom, 2))
        check("the canvas the tools use is the active one's", DocCanvasNSView.live.allObjects.filter { $0.window != nil }.count == 1 && canvas(one).map { DocCanvasNSView.live.contains($0) } == true)

        // scrolling over the other window moves that one
        session.tool = .hand
        let before = (one.centre, two.centre)
        if let c = canvas(two), let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -40, wheel2: -30, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) { c.scrollWheel(with: e) }
        await pause(200)
        check("scrolling over a window moves that one only", one.centre == before.0 && two.centre != before.1, "\(two.centre)")

        // Match
        d.setZoom(3); d.setPan(CGSize(width: 120, height: 80))
        await menu("Match Zoom")
        check("Match Zoom", near(two.effectiveZoom, 3))
        await menu("Match Location")
        check("Match Location", near(two.centre.x, one.centre.x) && near(two.centre.y, one.centre.y), "\(one.centre) \(two.centre)")
        d.setViewRotation(.pi / 6)
        await menu("Match Rotation")
        check("Match Rotation", near(two.state.rotation, .pi / 6))
        d.setViewRotation(0); d.setZoom(2)
        await menu("Match All")
        check("Match All", near(two.effectiveZoom, 2) && two.state.rotation == 0 && near(two.centre.x, one.centre.x))

        // the Hand and Zoom tools with the other windows
        let start = two.centre
        if let p = middle("Window \(session.title(one))") {
            await mouse(p, to: CGPoint(x: p.x + 40, y: p.y))
            check("the Hand moves its own window", two.centre == start && one.centre.x < start.x - 5)
            await mouse(p, to: CGPoint(x: p.x + 40, y: p.y), .shift)
            check("⇧ moves them all", two.centre.x < start.x - 5, "\(two.centre) \(start)")
            session.zoomAll = true; session.tool = .zoom
            await mouse(p)
            check("Zoom All Windows", one.effectiveZoom > 2.5 && near(two.effectiveZoom, one.effectiveZoom), "\(one.effectiveZoom) \(two.effectiveZoom)")
            session.zoomAll = false; session.tool = .hand
        }

        // the divider
        let size = one.size
        if let p = middle("Pane divider 0") { await mouse(p, to: CGPoint(x: p.x + 90, y: p.y)) }
        check("the divider shares the room anew", abs(one.size.width - size.width) > 80 && canvas(one).map { near($0.bounds.width, one.size.width) } == true, "\(size) \(one.size)")

        // another document
        let p = DocumentPackage(directory: folder.appendingPathComponent("blue.photon"))
        let other = PhotonDocument(canvas: DocCanvas(width: 300, height: 200), layers: [box(CGRect(x: 0, y: 0, width: 300, height: 200), blue, "All")])
        do { try p.write(other) } catch { check("a second document", false, "\(error)"); return }
        session.open(p.directory)
        guard await wait({ self.session.documents.count == 2 }), let three = session.activeView, let o = session.active, o !== d else { check("a second document opens", false); return }
        check("it opens as a tab beside the active window", session.panes.pane(of: three.id)?.tabs == [one.id, three.id], "\(session.panes.panes.map(\.tabs.count))")
        await menu("3-up Stacked")
        check("3-up Stacked: one at the left, two at the right", session.panes.columns.map(\.panes.count) == [1, 2] && session.panes.panes[0].front == three.id)
        check("all three are drawn", await wait { shown(three, CGPoint(x: 150, y: 100)) == "blue" && shown(one, CGPoint(x: 450, y: 300)) != "no canvas" && shown(two, CGPoint(x: 450, y: 300)) != "no canvas" })
        await picture("three-up.png")

        // a tab into another pane, ⌃Tab, and closing
        if let a = middle("Tab \(session.title(three))"), let b = middle("Window \(session.title(two))") { await mouse(a, to: b) }
        check("a tab can be dragged to another pane", session.panes.panes.count == 2 && session.panes.pane(of: three.id)?.id == session.panes.pane(of: two.id)?.id && session.activeView === three,
              "\(session.panes.panes.map(\.tabs.count))")
        var seen: [UUID] = []
        for _ in 0..<3 { session.cycleTabs(forward: true); await pause(120); if let v = session.activeView { seen.append(v.id) } }
        check("⌃Tab goes through every window", Set(seen).count == 3)
        await menu("Consolidate All to Tabs")
        check("Consolidate All to Tabs", !session.panes.isTiled && session.panes.windows.count == 3)
        await picture("tabs.png")
        session.activate(two)
        session.close(two); await pause(300)
        check("closing one window leaves the document open", session.documents.count == 2 && session.views.count == 2 && one.leads && session.title(one) == d.title)
        session.remove(o); await pause(300)
        check("closing the last closes the document", session.documents.count == 1 && session.activeView === one && session.active === d && !session.panes.isTiled)
        d.fitOnScreen()
        check("its picture is right", await wait { shown(one, mid) == "blue" && shown(one, CGPoint(x: 400, y: 220)) == "red" && shown(one, CGPoint(x: 50, y: 50)) == "white" })
    }
}
