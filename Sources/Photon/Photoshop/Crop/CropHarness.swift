import AppKit
import PhotonCore
import SwiftUI

// Harness checks of the Crop tool, with real mouse events on the canvas view.
//
//   --ps-crop-suite          every way to crop, and the options bar's settings
//   --ps-crop-shots <dir>    pictures of the canvas with the crop up, in the states worth looking at
//   --ps-crop-demo           leaves a turned 4 : 5 crop up (for --snapshot-window)

extension PSHarness {
    static func crop(_ a: [String], session: DocumentSession) async {
        guard a.contains("--ps-crop-suite") || a.contains("--ps-crop-demo") else { return }
        let suite = CropSuite(session: session, shots: value(a, "--ps-crop-shots").map { URL(fileURLWithPath: $0) })
        if a.contains("--ps-crop-suite") {
            await suite.run()
            await suite.perspective()
            await suite.ruler()
            await suite.smartGuides()
            print("ps-crop-suite: \(suite.passed) passed, \(suite.failed) failed")
        }
        if a.contains("--ps-crop-demo") { await suite.demo() }
    }
}

@MainActor final class CropSuite {
    let session: DocumentSession
    let shots: URL?
    private(set) var passed = 0, failed = 0
    private var options: CropToolOptions { .shared }

    init(session: DocumentSession, shots: URL?) { self.session = session; self.shots = shots }

    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", name) } else { failed += 1; print("FAIL", name, detail()) }
    }

    // MARK: Driving it

    private func document(_ w: Int = 1200, _ h: Int = 800) async -> (DocumentModel, DocCanvasNSView)? {
        let d = PSHarness.testDocument(width: w, height: h, index: 0)
        session.add(d)
        session.tool = .crop
        options.settings = CropSettings()
        for _ in 0..<60 {
            CanvasClock.shared.watch()
            if let v = DocCanvasNSView.live.allObjects.first(where: { $0.doc === d && $0.window != nil && $0.bounds.width > 50 }) {
                d.fitOnScreen()
                await settle()
                return (d, v)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private func settle() async { PerfHarness.flush(); try? await Task.sleep(for: .milliseconds(30)); PerfHarness.flush() }

    /// Presses at `a`, drags to `b` in steps and lets go; view points.
    private func drag(_ v: DocCanvasNSView, _ a: CGPoint, _ b: CGPoint, _ mods: NSEvent.ModifierFlags = [], clicks: Int = 1, during: (() async -> Void)? = nil) async {
        var mods = mods
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
        }
        // ⌃ goes down once the drag is on: before it, it's a right-click
        let held = mods
        mods.remove(.control)
        if let x = e(.leftMouseDown, a) { v.mouseDown(with: x) }
        mods = held
        if a != b {
            for i in 1...12 {
                let t = CGFloat(i) / 12
                if let x = e(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { v.mouseDragged(with: x) }
            }
        }
        if let during { await settle(); await during() }
        if let x = e(.leftMouseUp, b) { v.mouseUp(with: x) }
        await settle()
    }

    private func cursor(_ v: DocCanvasNSView, _ d: DocumentModel, at p: CGPoint, _ mods: NSEvent.ModifierFlags = []) -> NSCursor {
        let c = CanvasCursorContext(modifiers: mods, point: d.mapping.toCanvas(p), viewPoint: p, mapping: d.mapping)
        return PSCropToolHandler.shared.cursor(c, doc: d, session: session)
    }

    private func corners(_ d: DocumentModel) -> [CGPoint] { d.cropBox.corners.map(d.mapping.toView) }
    private func size(_ d: DocumentModel) -> String { "\(d.document.canvas.width)×\(d.document.canvas.height)" }
    private func near(_ a: Double, _ b: Double, _ e: Double = 0.01) -> Bool { abs(a - b) <= e }
    private func upright(_ c: [CGPoint]) -> Bool { abs(c[0].y - c[1].y) < 0.01 && abs(c[0].x - c[3].x) < 0.01 }

    private func shot(_ name: String, _ d: DocumentModel, _ v: DocCanvasNSView) async {
        guard let shots else { return }
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        await settle()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        PSHarness.snapshot(to: shots.appendingPathComponent("\(name).png"))
    }

    /// The canvas's colours on screen near the top, in the middle and near the bottom.
    private func colours(_ v: DocCanvasNSView, _ d: DocumentModel) -> [Int] {
        let c = d.document.canvasRect
        return colours(v, d, at: [0.1, 0.5, 0.9].map { CGPoint(x: c.midX, y: c.height * $0) })
    }

    private func colours(_ v: DocCanvasNSView, _ d: DocumentModel, at points: [CGPoint]) -> [Int] {
        guard let img = v.snapshotImage() else { return [] }
        let rep = NSBitmapImageRep(cgImage: img), k = CGFloat(img.width) / v.bounds.width
        return points.flatMap { q -> [Int] in
            let p = d.mapping.toView(q)
            guard let x = rep.colorAt(x: Int(p.x * k), y: Int(p.y * k)) else { return [] }
            return [x.redComponent, x.greenComponent, x.blueComponent].map { Int($0 * 255) }
        }
    }

    // MARK: The checks

    func run() async {
        guard let (d, v) = await document() else { check("a document with a canvas", false); return }
        let full = d.document.canvasRect

        // the pointer, before anything is dragged
        let c0 = corners(d), middle = CGPoint(x: (c0[0].x + c0[2].x) / 2, y: (c0[0].y + c0[2].y) / 2)
        let outside = CGPoint(x: c0[1].x + 25, y: c0[1].y - 25)
        let rotate = cursor(v, d, at: outside)
        check("just outside a corner the pointer turns the crop", rotate !== cursor(v, d, at: middle) && rotate !== cursor(v, d, at: c0[1]))
        check("nothing to commit yet", !d.isCropping && d.cropBox.uprightRect == full)

        // turning from outside a corner, first thing
        let r = hypot(outside.x - middle.x, outside.y - middle.y), a0 = atan2(outside.y - middle.y, outside.x - middle.x)
        func around(_ deg: CGFloat) -> CGPoint { CGPoint(x: middle.x + cos(a0 + deg * .pi / 180) * r, y: middle.y + sin(a0 + deg * .pi / 180) * r) }
        await drag(v, outside, around(10)) { await self.shot("rotating", d, v) }
        check("a drag outside turns the picture with the pointer", near(d.cropBox.rotation, -10, 0.3), "\(d.cropBox.rotation)")
        check("… the box stays upright on screen", upright(corners(d)), "\(corners(d))")
        check("… and on the picture, no empty corners", CropBoxGeometry.isInside(d.cropBox, full) && near(d.cropBox.width / d.cropBox.height, 1.5, 1e-6))
        check("… and in the middle of the window", near(Double(corners(d)[0].x + corners(d)[2].x) / 2, Double(v.bounds.midX), 1))
        await shot("rotated", d, v)
        d.setCropAngle(0)
        check("turned back it's the whole picture again", near(d.cropBox.width, 1200) && near(d.cropBox.height, 800), "\(d.cropBox)")
        d.undo()
        check("⌘Z takes back the last change to the box", near(d.cropBox.rotation, -10, 0.3))
        await PSHarness.press("esc")
        check("Esc drops the crop", !d.isCropping && d.cropBox.uprightRect == full)
        await settle()

        // drawing, moving, resizing
        let m = d.mapping
        await drag(v, m.toView(CGPoint(x: 200, y: 200)), m.toView(CGPoint(x: 800, y: 600)))
        check("a drag inside draws a box", near(d.cropBox.width, 600, 2) && near(d.cropBox.height, 400, 2) && near(d.cropBox.center.x, 500, 2), "\(d.cropBox)")
        await shot("drawn", d, v)
        let box = d.cropBox, mid = d.mapping.toView(box.center), k = Double(d.mapping.scale)
        await drag(v, mid, CGPoint(x: mid.x + 40, y: mid.y))
        check("a drag inside a box moves the picture under it", near(d.cropBox.center.x, box.center.x - 40 / k, 0.5) && d.cropBox.width == box.width)
        let br = corners(d)[2], w0 = d.cropBox.width
        await drag(v, br, CGPoint(x: br.x - 30, y: br.y - 10))
        check("a corner resizes it", near(d.cropBox.width, w0 - 30 / k, 1), "\(d.cropBox.width) from \(w0)")
        let was = d.document
        await PSHarness.press("return")
        check("Return crops", near(Double(d.document.canvas.width), w0 - 30 / k, 1.5) && !d.cropState.isActive, size(d))
        check("… as one step", d.canUndo)
        d.undo()
        check("… undone", d.document == was)

        // no jump: until the crop is drawn, the picture on screen is already where it will be
        d.flatten()                                          // a gradient fill layer would fit itself to the new canvas
        await settle()
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        for (name, angle) in [("a crop", 0.0), ("a turned crop", 20)] {
            d.cropState.box = TransformBox(center: CGPoint(x: 700, y: 560), width: 500, height: 300, rotation: angle)
            d.commitCrop()
            PerfHarness.flush()
            let waiting = v.isRendering, now = colours(v, d)
            await settle()
            _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
            let then = colours(v, d), off = zip(now, then).map { abs($0 - $1) }.max() ?? 999
            check("\(name) doesn't jump while it's being drawn", waiting && now.count == 9 && off <= 6, "drawing \(waiting), off by \(off): \(now) \(then)")
            // the same for Undo (what was cropped away isn't on screen until it's drawn) and Redo
            let kept = [CGPoint(x: 700, y: 470), CGPoint(x: 700, y: 560), CGPoint(x: 700, y: 650)]
            for (step, go, at) in [("undone", { d.undo() }, kept), ("redone", { d.redo() }, [0.1, 0.5, 0.9].map { CGPoint(x: 250, y: 300 * $0) })] as [(String, () -> Void, [CGPoint])] {
                go()
                PerfHarness.flush()
                let waiting = v.isRendering, now = colours(v, d, at: at)
                await settle()
                _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
                let then = colours(v, d, at: at), off = zip(now, then).map { abs($0 - $1) }.max() ?? 999
                check("\(name) \(step) doesn't jump either", waiting && now.count == 9 && off <= 6, "drawing \(waiting), off by \(off): \(now) \(then)")
            }
            d.undo()
            _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        }
        d.undo()

        // presets and fields
        d.setCropSpec(.ratio(1, 1), showBox: true)
        check("1 : 1 shows a square", d.cropBox.width == 800 && d.cropBox.height == 800 && options.title(canvas: d.document.canvas) == "1 : 1 (Square)")
        d.setCropSpec(.ratio(4, 5), showBox: true)
        check("4 : 5", near(d.cropBox.width, 640) && near(d.cropBox.height, 800))
        await PSHarness.press("x")
        check("X swaps it", near(d.cropBox.width / d.cropBox.height, 1.25, 1e-6) && options.settings.spec == .ratio(5, 4), "\(d.cropBox) \(options.settings.spec)")
        let br2 = corners(d)[2]
        await drag(v, br2, CGPoint(x: br2.x - 60, y: br2.y - 5))
        check("a ratio holds while resizing", near(d.cropBox.width / d.cropBox.height, 1.25, 1e-6))
        d.resetCrop()
        check("Reset empties the box and the fields", !d.isCropping && options.settings.spec.isEmpty)
        d.setCropSpec(.size(CropLength(4, .inch), CropLength(5, .inch), ppi: 300), showBox: true)
        d.commitCrop()
        check("4 x 5 in 300 ppi", size(d) == "1200×1500" && d.document.canvas.ppi == 300, size(d))
        d.undo()
        check("… undone", d.document == was)
        options.settings.spec = CropSpec()

        // straighten: the button, and ⌘-drag
        await settle()
        let m2 = d.mapping, p1 = m2.toView(CGPoint(x: 200, y: 400)), p2 = m2.toView(CGPoint(x: 1000, y: 470))
        d.cropState.straightening = true
        await drag(v, p1, p2) { await self.shot("straighten", d, v) }
        check("Straighten levels the line", near(d.cropBox.rotation, 5.0, 0.1) && !d.cropState.straightening, "\(d.cropBox.rotation)")
        let q1 = d.mapping.toView(CGPoint(x: 200, y: 400)), q2 = d.mapping.toView(CGPoint(x: 1000, y: 470))
        check("… on screen", near(Double(q1.y), Double(q2.y), 1), "\(q1) \(q2)")
        d.cancelCrop(); await settle()
        await drag(v, p1, p2, .command)
        check("⌘-drag does too", near(d.cropBox.rotation, 5.0, 0.1))
        d.commitCrop()
        check("… committed without empty corners", d.document.canvas.width < 1200 && d.document.canvas.width > 1050, size(d))
        d.undo(); await settle()

        // keys while cropping, which are tools and views elsewhere
        d.setCropSpec(.ratio(16, 9), showBox: true)
        await PSHarness.press("o")
        check("O steps the overlay", options.settings.overlay == .grid && session.tool == .crop, "\(options.settings.overlay) \(session.tool)")
        options.settings.overlay = .goldenSpiral
        await PSHarness.press("shift+o")
        check("⇧O turns it", options.settings.overlayOrientation == 1 && session.tool == .crop)
        await shot("spiral", d, v)
        await PSHarness.press("h")
        check("H hides what's cropped", !options.settings.showCroppedArea && session.tool == .crop)
        await PSHarness.press("h")
        await PSHarness.press("p")
        check("P: Classic Mode", options.settings.classic && session.tool == .crop && d.cropState.viewOffset == nil)
        await settle()
        let classic = d.mapping, cc = corners(d), cm = CGPoint(x: (cc[0].x + cc[2].x) / 2, y: (cc[0].y + cc[2].y) / 2)
        let from = CGPoint(x: cc[1].x + 20, y: cc[1].y - 20), t0 = atan2(from.y - cm.y, from.x - cm.x), rr = hypot(from.x - cm.x, from.y - cm.y)
        await drag(v, from, CGPoint(x: cm.x + cos(t0 + 0.2) * rr, y: cm.y + sin(t0 + 0.2) * rr))
        check("Classic: the box turns, the picture stays", near(d.cropBox.rotation, 0.2 * 180 / .pi, 0.3) && d.mapping.rotation == classic.rotation && d.mapping.center == classic.center)
        await shot("classic", d, v)
        d.cancelCrop()
        options.settings = CropSettings()

        // another tool and back: the box waits; Hand keeps it on screen
        d.setCropSpec(.ratio(1, 1), showBox: true)
        session.tool = .hand; await settle()
        check("the box stays up under the Hand", PSCropToolHandler.overlayTool(.hand, doc: d) == .crop)
        session.tool = .brush; await settle()
        check("… not under the Brush", PSCropToolHandler.overlayTool(.brush, doc: d) == .brush && d.cropState.viewOffset == nil)
        session.tool = .crop; await settle()
        check("… and is there again with the Crop tool", d.cropState.box?.width == 800)

        // double-click inside commits
        let c = d.mapping.toView(d.cropBox.center)
        await drag(v, c, c)
        await drag(v, c, c, clicks: 2)
        check("a double-click inside crops", size(d) == "800×800", size(d))
        d.undo()
        options.settings = CropSettings()

        // pixels: Delete Cropped Pixels, Content-Aware Fill (a picture that ends, not fill layers)
        guard let (d, v) = await document(300, 200) else { check("a second document", false); return }
        d.flatten()
        let flat = d.document
        check("the picture is flattened", flat.layers.count == 1)
        await settle()
        options.settings.fill = .contentAware
        let wide = d.mapping, tl = wide.toView(.zero), left = wide.toView(CGPoint(x: 0, y: 100))
        await drag(v, left, CGPoint(x: max(4, tl.x - 20), y: left.y))
        let grown = d.cropBox.width
        check("the box reaches past the picture", grown > 301, "\(grown)")
        let began = CACurrentMediaTime()
        d.commitCrop()
        let started = options.working
        for _ in 0..<1500 where options.working { try? await Task.sleep(for: .milliseconds(100)) }
        let took = CACurrentMediaTime() - began
        check("Content-Aware Fill adds a layer", !options.working && d.document.layers.count == flat.layers.count + 1 && Double(d.document.canvas.width) >= grown - 1,
              "\(d.document.layers.count) layers, \(size(d)), \(session.alert ?? "no alert"), started \(started), working \(options.working) after \(String(format: "%.1f", took)) s, box \(String(describing: d.cropState.box))")
        await shot("filled", d, v)
        d.undo()
        check("… undone in one step", d.document == flat)
        options.settings = CropSettings()
        options.settings.deletePixels = true
        d.setCropSpec(.ratio(1, 1), showBox: true)
        d.commitCrop()
        for _ in 0..<1500 where options.working { try? await Task.sleep(for: .milliseconds(100)) }
        check("Delete Cropped Pixels", size(d) == "200×200" && !options.working, session.alert ?? size(d))
        options.settings = CropSettings()

        // a preset of one's own
        options.save(CropPreset("Suite", .ratio(3, 1)))
        check("a saved preset is in the menu", options.saved.contains { $0.name == "Suite" })
        options.delete("Suite")
        check("… and deleted", !options.saved.contains { $0.name == "Suite" })
    }

    // MARK: Perspective Crop

    func perspective() async {
        guard let (d, v) = await document() else { check("perspective: a document", false); return }
        let o = PerspectiveCropOptions.shared
        o.settings = .init()
        session.tool = .crop
        await PSHarness.press("shift+c")
        check("⇧C: the Perspective Crop tool", session.tool == .perspectiveCrop, "\(session.tool)")
        await settle()
        let was = d.document, tool = PerspectiveCropToolHandler.shared
        let want = [CGPoint(x: 300, y: 150), CGPoint(x: 900, y: 250), CGPoint(x: 860, y: 640), CGPoint(x: 340, y: 700)]
        func at(_ p: CGPoint) -> CGPoint { d.mapping.toView(p) }
        func quadIs(_ q: [CGPoint], _ e: CGFloat = 2) -> Bool { d.perspectiveCrop.quad.map { zip($0, q).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) <= e } } ?? false }
        func click(_ p: CGPoint) async { await drag(v, at(p), at(p)) }
        func done() async { for _ in 0..<400 where o.working { try? await Task.sleep(for: .milliseconds(25)) }; await settle() }

        // clicking the corners, starting anywhere
        for i in [2, 3, 0] { await click(want[i]) }
        check("three clicks: three corners, nothing to commit", d.perspectiveCrop.marks.count == 3 && d.perspectiveCrop.quad == nil)
        await shot("persp-marks", d, v)
        d.undo()
        check("⌘Z takes back the last corner", d.perspectiveCrop.marks.count == 2 && d.document == was)
        await click(want[0]); await click(want[1])
        check("the fourth makes the area", quadIs(want) && d.perspectiveCrop.marks.isEmpty, "\(d.perspectiveCrop)")
        await shot("persp-clicked", d, v)
        await PSHarness.press("esc")
        check("Esc drops it", !d.perspectiveCrop.isActive && d.document == was)

        // dragging a box, then its corners and sides
        await drag(v, at(CGPoint(x: 350, y: 200)), at(CGPoint(x: 800, y: 600)))
        check("a drag draws a box", quadIs([CGPoint(x: 350, y: 200), CGPoint(x: 800, y: 200), CGPoint(x: 800, y: 600), CGPoint(x: 350, y: 600)]), "\(d.perspectiveCrop)")
        for i in 0..<4 { if let q = d.perspectiveCrop.quad { await drag(v, at(q[i]), at(want[i])) } }
        check("its corners go where they're dragged", quadIs(want), "\(d.perspectiveCrop)")
        if let q = d.perspectiveCrop.quad {
            await drag(v, at(q[0]), at(CGPoint(x: 1000, y: 690)))
            check("a corner can't cross the shape", d.perspectiveCrop.quad.map(PerspectiveCrop.isUsable) == true)
            while d.perspectiveCrop.quad != q, d.perspectiveCrop.canStepBack { d.undo() }
            let mid = PerspectiveCropToolHandler.middle(q, 1)
            await drag(v, at(mid), at(CGPoint(x: mid.x + 60, y: mid.y)))
            let n = d.perspectiveCrop.quad ?? q
            check("a side moves along the ones beside it", n[0] == q[0] && n[3] == q[3] && n[1].x > q[1].x + 40 && n[2].x > q[2].x + 40, "\(n)")
            d.undo()
            let c = CGPoint(x: 600, y: 430)
            await drag(v, at(c), at(CGPoint(x: 640, y: 450)))
            check("a drag inside moves it", quadIs(q.map { CGPoint(x: $0.x + 40, y: $0.y + 20) }), "\(d.perspectiveCrop)")
            d.undo()
            check("⌘Z puts it back", d.perspectiveCrop.quad == q)
            await drag(v, at(CGPoint(x: 1050, y: 200)), at(CGPoint(x: 1080, y: 300)))
            let turned = d.perspectiveCrop.quad ?? q
            check("a drag outside turns it", turned != q && near(PerspectiveCrop.naturalSize(turned).width, PerspectiveCrop.naturalSize(q).width, 1), "\(turned)")
            d.undo()
            func pointer(_ p: CGPoint) -> NSCursor { tool.cursor(CanvasCursorContext(modifiers: [], point: p, viewPoint: at(p), mapping: d.mapping), doc: d, session: session) }
            check("the pointer says which", pointer(q[0]) === PSCursors.cursor(.whiteArrow) && pointer(c) === PSCursors.cursor(.blackArrow)
                  && pointer(mid) !== pointer(c) && pointer(CGPoint(x: 1050, y: 200)) !== pointer(c))
        }

        // tools that only move the view keep it up
        session.tool = .hand; await settle()
        check("it stays up under the Hand", PSCropToolHandler.overlayTool(.hand, doc: d) == .perspectiveCrop)
        session.tool = .brush; await settle()
        check("… not under the Brush, and ⌘Z is the document's again", PSCropToolHandler.overlayTool(.brush, doc: d) == .brush && !d.perspectiveCrop.canStepBack)
        session.tool = .perspectiveCrop; await settle()
        check("… and it's there again", d.perspectiveCrop.shown && quadIs(want))
        o.settings.showGrid = false
        await shot("persp-nogrid", d, v)
        o.settings.showGrid = true

        // Return, with the selection along
        d.selection = DocumentSelection.rect(CGRect(x: 500, y: 350, width: 150, height: 150), canvas: d.document.size)
        _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
        guard let q = d.perspectiveCrop.quad else { return }
        let n = PerspectiveCrop.naturalSize(q)
        await PSHarness.press("return")
        await done()
        check("Return squares it up", size(d) == "\(Int(n.width))×\(Int(n.height))" && !d.perspectiveCrop.isActive, size(d) + (session.alert ?? ""))
        check("… as one step", d.undoLabel == "Perspective Crop", d.undoLabel ?? "")
        let sel = d.selection.flatMap { DocumentSelection.bounds($0, canvas: d.document.size, rasters: DocumentSelection.rasters(d.renderer.package)) }
        check("… the selection went along", sel.map { $0.width > 100 && $0.width < 300 && $0.minX > 50 } == true, "\(String(describing: sel))")
        await shot("persp-done", d, v)
        let cropped = d.document, corners = [CGPoint(x: 0, y: 0), CGPoint(x: n.width, y: 0), CGPoint(x: n.width, y: n.height), CGPoint(x: 0, y: n.height)]
        // until it's drawn, the picture that was there is held where the other one will be
        for (name, go, doc, from, to) in [("undone", { d.undo() }, was, corners, q), ("redone", { d.redo() }, cropped, q, corners)] as [(String, () -> Void, PhotonDocument, [CGPoint], [CGPoint])] {
            _ = await CanvasClock.shared.waitForRender(of: d, since: CACurrentMediaTime(), settle: true)
            await settle()
            go()
            PerfHarness.flush()
            let waiting = v.isRendering, s = d.mapping.scale, held = from.compactMap { v.shownAt($0) }
            let off = held.count == 4 ? zip(held, to).map { hypot($0.x - $1.x * s, $0.y - $1.y * s) }.max() ?? 999 : 999
            check(name, d.document == doc)
            check("… without a jump while it's being drawn", waiting && off < 1, "drawing \(waiting), off by \(off): \(held)")
        }
        d.undo(); await settle()
        d.selection = nil

        // a size of its own; a double-click commits
        o.settings.spec = .size(CropLength(6, .inch), CropLength(4, .inch), ppi: 150)
        for p in want { await click(p) }
        let c = at(CGPoint(x: 600, y: 430))
        await drag(v, c, c, clicks: 2)
        await done()
        check("W, H and Resolution set the size; a double-click crops", size(d) == "900×600" && d.document.canvas.ppi == 150, size(d))
        d.undo()
        o.settings = .init()

        // the right-click menu
        for p in want { await click(p) }
        let menu = CanvasMenuModel.menu(CanvasContextMenu.state(doc: d, session: session, point: CGPoint(x: 600, y: 430), viewPoint: c))
        if case .items(let items) = menu { check("right-click: Crop, Cancel, Show Grid", items.filter(\.enabled).map(\.title).filter { !$0.isEmpty && $0 != "—" } == ["Crop", "Cancel", "Show Grid"], "\(items.map(\.title))") } else { check("right-click menu", false) }
        d.cancelPerspectiveCrop()
        check("cancelled", !d.perspectiveCrop.isActive && d.document == was)
        session.tool = .crop
    }

    // MARK: The Ruler

    func ruler() async {
        guard let (d, v) = await document() else { check("ruler: a canvas", false); return }
        d.document.layers.append(DocLayer(.paint(PaintContent(width: 500, height: 300, transform: LayerTransform(x: 550, y: 400))), name: "Px"))
        session.tool = .ruler
        await settle()
        let was = d.document
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { d.mapping.toView(CGPoint(x: x, y: y)) }
        func ends(_ a: CGPoint, _ b: CGPoint) -> Bool { d.ruler.map { hypot($0.start.x - a.x, $0.start.y - a.y) <= 1 && hypot($0.end.x - b.x, $0.end.y - b.y) <= 1 } == true }
        func pointer(_ p: CGPoint, _ mods: NSEvent.ModifierFlags = []) -> NSCursor {
            RulerToolHandler.shared.cursor(CanvasCursorContext(modifiers: mods, point: d.mapping.toCanvas(p), viewPoint: p, mapping: d.mapping), doc: d, session: session)
        }
        let a = CGPoint(x: 200, y: 200), b = CGPoint(x: 900, y: 260)
        await drag(v, at(a.x, a.y), at(b.x, b.y))
        check("Ruler: a drag draws a line", ends(a, b), "\(String(describing: d.ruler))")
        check("… and leaves the document alone", d.document == was && !d.canUndo)
        await shot("ruler", d, v)
        check("… the arrow over it, the ruler elsewhere", pointer(at(550, 230)) === PSCursors.cursor(.blackArrow) && pointer(at(550, 500)) === PSCursors.cursor(.ruler))
        check("… ⌥ over an end draws", pointer(at(b.x, b.y), .option) === PSCursors.cursor(.ruler))
        await drag(v, at(b.x, b.y), at(900, 300))
        check("an end moves", ends(a, CGPoint(x: 900, y: 300)), "\(String(describing: d.ruler))")
        await drag(v, at(900, 300), at(880, 215), .shift)
        check("⇧ keeps it level", d.ruler?.end.y == d.ruler?.start.y, "\(String(describing: d.ruler))")
        d.ruler = RulerMeasure(a, b); await settle()
        await drag(v, at(550, 230), at(600, 330))
        check("the line moves", ends(CGPoint(x: 250, y: 300), CGPoint(x: 950, y: 360)), "\(String(describing: d.ruler))")
        await drag(v, at(250, 300), at(250, 600), .option)
        check("⌥-drag from an end: a protractor", d.ruler.map { $0.arm != nil && near($0.angle, 85.1, 0.4) } == true, "\(String(describing: d.ruler?.angle))")
        await shot("ruler-protractor", d, v)
        await drag(v, at(700, 700), at(700, 700))
        check("a click clears it", d.ruler == nil)

        // Straighten Layer
        session.tool = .ruler
        d.ruler = RulerMeasure(a, b)
        let by = d.ruler?.leveling ?? 0
        d.selectedLayerIDs = d.document.movableLayers(for: d.document.layers.map(\.id)).prefix(1).map { $0 }
        guard let id = d.selectedLayerIDs.first, let r0 = d.document.layer(id)?.content.transform?.rotation else { check("Straighten Layer: a layer to turn", false); return }
        d.straightenLayer(); await settle()
        check("Straighten Layer turns the layer", near(d.document.layer(id)?.content.transform?.rotation ?? 99, r0 + by) && d.ruler == nil && d.document.canvas == was.canvas)
        check("… as one step", d.undoLabel == "Straighten Layer")
        d.undo(); await settle()
        check("… undone", d.document == was)

        // Image Rotation ▸ Arbitrary, and the line and the samplers go along
        d.ruler = RulerMeasure(a, b)
        ColorSamplers.shared.clear(d); ColorSamplers.shared.add(a, to: d)
        d.rotateCanvas(degrees: by); await settle()
        check("Arbitrary makes the line level", d.ruler.map { near($0.start.y, $0.end.y, 0.01) } == true && d.document.canvas.width > was.canvas.width && d.document.canvas.height > was.canvas.height, size(d))
        check("… a colour sampler stays on its spot", ColorSamplers.shared.of(d).first.map { p in d.ruler.map { hypot(p.x - $0.start.x, p.y - $0.start.y) < 0.01 } == true } == true)
        await shot("ruler-arbitrary", d, v)
        d.undo(); await settle()
        check("… undone, and the line is back", d.document == was && ends(a, b))
        ColorSamplers.shared.clear(d)
        session.sheet = .rotateArbitrary; await settle(); try? await Task.sleep(for: .milliseconds(500))
        await shot("ruler-dialog", d, v)
        session.sheet = nil; d.ruler = nil; await settle()
        session.tool = .crop
    }

    // MARK: Smart Guides and Snap To

    func smartGuides() async {
        guard let (d, v) = await document() else { check("smart guides: a canvas", false); return }
        let o = PSViewOptions.shared
        func px(_ r: CGRect, _ n: String) -> DocLayer {
            DocLayer(.shape(ShapeGeometry.make(.rectangle(width: r.width, height: r.height, radii: [0, 0, 0, 0]), centre: CGPoint(x: r.midX, y: r.midY), fill: ShapeOptions.shared.fill.fill, stroke: nil)), name: n)
        }
        let a = px(CGRect(x: 100, y: 100, width: 200, height: 120), "A"), b = px(CGRect(x: 700, y: 120, width: 160, height: 100), "B")
        let m = px(CGRect(x: 420, y: 480, width: 100, height: 80), "M")
        d.document.layers += [a, b, m]
        session.tool = .move
        let controls = MoveToolSettings.showTransformControls, auto = session.autoSelect
        MoveToolSettings.showTransformControls = false; session.autoSelect = false
        defer { MoveToolSettings.showTransformControls = controls; session.autoSelect = auto; session.tool = .crop }
        d.activeLayerID = m.id
        await settle()
        let was = d.document
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { d.mapping.toView(CGPoint(x: x, y: y)) }
        func box(_ id: UUID = m.id) -> CGRect { d.document.layer(id).flatMap { d.document.bounds(of: $0) } ?? .null }
        /// Drags M's middle by (dx, dy) and looks while the button is down.
        func move(_ dx: CGFloat, _ dy: CGFloat, _ mods: NSEvent.ModifierFlags = [], shot name: String? = nil) async -> SmartGuides? {
            var g: SmartGuides?
            await drag(v, at(470, 520), at(470 + dx, 520 + dy), mods) { g = d.smartGuides; if let name { await self.shot(name, d, v) } }
            return g
        }
        func back() async { while d.document != was, d.canUndo { d.undo() }; d.activeLayerID = m.id; await settle() }
        check("Smart Guides: nothing to start with", d.smartGuides == nil && o.showsSmartGuides)

        var g = await move(-317, 0, shot: "smart-guides-left")
        check("a drag lands on another layer's left edge", near(box().minX, 100, 0.01), "\(box())")
        check("… with a line down both", g?.lines.contains { $0.vertical && near($0.position, 100, 0.01) && near($0.from, 100, 0.01) && near($0.to, 560, 0.01) } == true, "\(String(describing: g))")
        check("… gone when the button is up", d.smartGuides == nil)
        await back()

        g = await move(27, -360, shot: "smart-guides-spacing")
        check("evenly between two layers", near(box().minX - 300, 700 - box().maxX, 0.01), "\(box())")
        check("… with both distances", g?.gaps.filter { !$0.vertical }.map { Int($0.length.rounded()) } == [150, 150], "\(String(describing: g?.gaps))")
        await back()

        _ = await move(-317, 0, .control)
        check("⌃ held: no snapping", near(box().minX, 103, 1.2) && !near(box().minX, 100, 0.2), "\(box())")
        await back()
        o.snapToLayers = false
        g = await move(-317, 0)
        check("Snap To ▸ Layers off: no snapping", !near(box().minX, 100, 0.2), "\(box())")
        o.snapToLayers = true
        await back()
        o.smartGuides = false
        g = await move(-317, 0)
        check("Smart Guides off: it still snaps, without lines", g == nil && near(box().minX, 100, 0.01), "\(box())")
        o.smartGuides = true
        await back()
        _ = await move(-317, 4, .shift)
        check("⇧ keeps it level and it still lands", near(box().minX, 100, 0.01) && near(box().minY, 480, 0.01), "\(box())")
        await back()

        g = await move(200, 0, .option, shot: "smart-guides-copy")
        check("⌥-drag: how far the copy is", g?.gaps.contains { !$0.vertical && near($0.length, Double(box(d.activeLayerID ?? m.id).minX) - 520, 0.6) } == true, "\(String(describing: g?.gaps))")
        await back()

        // ⌘ over a layer, and over the empty canvas
        func hover(_ p: CGPoint, _ mods: NSEvent.ModifierFlags) { MoveToolHandler.shared.hover(CanvasEvent(point: p, viewPoint: d.mapping.toView(p), modifiers: mods), doc: d, session: session) }
        d.activeLayerID = a.id
        hover(CGPoint(x: 780, y: 170), .command)
        check("⌘ over a layer: the distance to it", d.smartGuides?.gaps.first.map { near($0.length, 400, 0.01) } == true, "\(String(describing: d.smartGuides))")
        await shot("smart-guides-distance", d, v)
        hover(CGPoint(x: 600, y: 700), .command)
        check("… over the canvas: to its edges", d.smartGuides?.gaps.map { Int($0.length) } == [100, 900, 100, 580], "\(String(describing: d.smartGuides?.gaps))")
        hover(CGPoint(x: 780, y: 170), [])
        check("… gone without ⌘", d.smartGuides == nil)

        // Free Transform: moving, a side, a corner in proportion
        d.activeLayerID = m.id
        func transform(_ from: CGPoint, _ to: CGPoint, _ mods: NSEvent.ModifierFlags = [], _ name: String? = nil) async -> SmartGuides? {
            var g: SmartGuides?
            d.beginFreeTransform(); await settle()
            await drag(v, at(from.x, from.y), at(to.x, to.y), mods) { g = d.smartGuides; if let name { await self.shot(name, d, v) } }
            d.commitTransform(); await settle()
            return g
        }
        g = await transform(CGPoint(x: 480, y: 530), CGPoint(x: 163, y: 530))
        check("Free Transform: a move snaps", near(box().minX, 100, 0.05) && g != nil, "\(box())")
        await back()
        g = await transform(CGPoint(x: 520, y: 520), CGPoint(x: 697, y: 520), .shift, "smart-guides-side")
        check("… a side lands on a layer's edge", near(box().maxX, 700, 0.05) && near(box().minX, 420, 0.05) && near(box().height, 80, 0.05) && g != nil, "\(box())")
        await back()
        g = await transform(CGPoint(x: 520, y: 480), CGPoint(x: 696, y: 339))
        check("… a corner too, in proportion", near(box().maxX, 700, 0.05) && near(box().width / box().height, 1.25, 0.001), "\(box())")
        await back()

        // the marquee and a new shape
        session.tool = .rectMarquee; await settle()
        await drag(v, at(97, 300), at(303, 400))
        let sel = d.selection.flatMap { s in DocumentRenderer.context.createCGImage(MaskRenderer.render(s, base: CIImage(color: .white).cropped(to: d.document.canvasRect), subject: nil), from: CGRect(x: 90, y: 440, width: 220, height: 1)) }
        check("the marquee lands on layer edges", sel.map { Self.white($0) } == [10, 210], "\(String(describing: sel.map { Self.white($0) }))")
        d.setSelection(nil); await settle()
        session.tool = .rectangle; ShapeOptions.shared.mode = .shape; await settle()
        await drag(v, at(97, 300), at(303, 400)) { g = d.smartGuides }
        check("… and so does a new rectangle", d.activeLayer.flatMap { d.document.bounds(of: $0) }.map { near($0.minX, 100, 1.1) && near($0.maxX, 300, 1.1) } == true && g?.lines.isEmpty == false, "\(String(describing: d.activeLayer.flatMap { d.document.bounds(of: $0) }))")
        await back()

        // a painted layer goes by its pixels, not by its canvas-sized sheet
        do {
            var c = PaintContent(width: 1200, height: 800, transform: LayerTransform(x: 600, y: 400))
            c.items = [.fill(PaintFill(color: RGB(0.1, 0.5, 0.9), area: DocumentSelection.rect(CGRect(x: 420, y: 480, width: 100, height: 80), canvas: d.document.size)))]
            let p = DocLayer(.paint(c), name: "Painted")
            d.change(label: "Paint") { $0.layers.removeAll { $0.id == m.id }; $0.layers.append(p) }
            session.tool = .move; d.activeLayerID = p.id; await settle()
            func seen() -> CGRect { d.document.layer(p.id).flatMap { d.renderer.visibleBounds(of: $0, in: d.document) } ?? .null }
            check("a painted layer's box is round its pixels", near(seen().minX, 420, 1) && near(seen().width, 100, 1) && d.transformBoxForSelection().map { near($0.width, 100, 1) } == true, "\(seen())")
            var g: SmartGuides?
            await drag(v, at(470, 520), at(153, 520)) { g = d.smartGuides }
            check("… and it lands on another layer's edge", near(seen().minX, 100, 0.05) && g?.lines.isEmpty == false, "\(seen())")
            d.undo(); await settle()
            check("Auto-Select: its empty part lets the click through", d.layerHit(CGPoint(x: 470, y: 520)) == p.id && d.layerHit(CGPoint(x: 200, y: 150)) == a.id)
            d.beginFreeTransform(); await settle()
            await shot("transform-painted", d, v)
            await drag(v, at(520, 560), at(620, 640)) {}
            d.commitTransform(); await settle()
            check("Free Transform scales it from its own corner", near(seen().minX, 420, 1) && near(seen().minY, 480, 1) && near(seen().width, 200, 2), "\(seen())")
            let scaled = seen()
            d.beginFreeTransform(); await settle()
            await drag(v, at(500, 540), at(540, 560), .control) {}
            d.beginWarp()                                    // from Free Transform to Warp: nothing jumps
            d.applyTransformBox(); await settle()
            check("… and nothing jumps going on to Warp", near(seen().minX, scaled.minX + 40, 1.5) && near(seen().width, scaled.width, 1.5), "\(seen()) from \(scaled)")
            check("Warp's grid is round its pixels", d.transformState.session.map { near($0.box.width, scaled.width, 1.5) } == true, "\(d.transformState.session?.box.width ?? 0)")
            d.cancelTransform(); await settle()
            let whole = d.document
            d.beginWarp(); await settle()
            d.commitTransform(); await settle()
            check("Warp with nothing done leaves the layer as it was", d.document == whole)
            d.beginWarp()
            d.transformState.session?.warp = LayerWarp(style: .arc)
            d.applySessionWarp(); d.commitTransform(); await settle()
            await shot("warp-painted", d, v)
            let bent = d.document.layer(p.id).flatMap { d.document.bounds(of: $0) } ?? .null
            check("an Arc bends the pixels, where they are", d.undoLabel == "Warp" && abs(bent.midX - scaled.midX) < scaled.width && bent.width < scaled.width * 2, "\(bent)")
        }
        await back()

        // Distribute ▸ Horizontally, Align To: Canvas
        session.tool = .move
        d.selectedLayerIDs = [a.id, m.id, b.id]
        d.distributeSpacing(horizontal: true); await settle()
        check("Distribute Horizontally evens the gaps", near(box(m.id).minX - 300, 700 - box(m.id).maxX, 0.01) && d.undoLabel == "Distribute", "\(box())")
        MoveToolSettings.shared.alignToCanvas = true
        d.align(.left); await settle()
        check("Align To Canvas", [a.id, m.id, b.id].allSatisfy { near(box($0).minX, 0, 0.01) })
        MoveToolSettings.shared.alignToCanvas = false
        await shot("align-options", d, v)
        await back()
    }

    /// The first and last-plus-one white pixels of a one-line picture.
    private static func white(_ img: CGImage) -> [Int] {
        let rep = NSBitmapImageRep(cgImage: img)
        let on = (0..<img.width).filter { (rep.colorAt(x: $0, y: 0)?.redComponent ?? 0) > 0.5 }
        return on.first.map { [$0, on.last! + 1] } ?? []
    }

    func demo() async {
        guard let (d, _) = await document() else { return }
        d.setCropSpec(.ratio(4, 5), showBox: true)
        d.setCropAngle(6)
        await settle()
    }
}
