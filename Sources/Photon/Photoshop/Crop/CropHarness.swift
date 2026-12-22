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
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
        }
        if let x = e(.leftMouseDown, a) { v.mouseDown(with: x) }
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
        guard let img = v.snapshotImage() else { return [] }
        let rep = NSBitmapImageRep(cgImage: img), k = CGFloat(img.width) / v.bounds.width, c = d.document.canvasRect
        return [0.1, 0.5, 0.9].flatMap { t -> [Int] in
            let p = d.mapping.toView(CGPoint(x: c.midX, y: c.height * t))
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
        guard let (d, v) = await document(600, 400) else { check("a second document", false); return }
        d.flatten()
        let flat = d.document
        check("the picture is flattened", flat.layers.count == 1)
        await settle()
        options.settings.fill = .contentAware
        let wide = d.mapping, tl = wide.toView(.zero), left = wide.toView(CGPoint(x: 0, y: 200))
        await drag(v, left, CGPoint(x: max(4, tl.x - 20), y: left.y))
        let grown = d.cropBox.width
        check("the box reaches past the picture", grown > 601, "\(grown)")
        d.commitCrop()
        for _ in 0..<400 where options.working { try? await Task.sleep(for: .milliseconds(100)) }
        check("Content-Aware Fill adds a layer", !options.working && d.document.layers.count == flat.layers.count + 1 && Double(d.document.canvas.width) >= grown - 1,
              "\(d.document.layers.count) layers, \(size(d)), \(session.alert ?? "")")
        await shot("filled", d, v)
        d.undo()
        check("… undone in one step", d.document == flat)
        options.settings = CropSettings()
        options.settings.deletePixels = true
        d.setCropSpec(.ratio(1, 1), showBox: true)
        d.commitCrop()
        for _ in 0..<400 where options.working { try? await Task.sleep(for: .milliseconds(100)) }
        check("Delete Cropped Pixels", size(d) == "400×400" && !options.working, session.alert ?? size(d))
        options.settings = CropSettings()

        // a preset of one's own
        options.save(CropPreset("Suite", .ratio(3, 1)))
        check("a saved preset is in the menu", options.saved.contains { $0.name == "Suite" })
        options.delete("Suite")
        check("… and deleted", !options.saved.contains { $0.name == "Suite" })
    }

    func demo() async {
        guard let (d, _) = await document() else { return }
        d.setCropSpec(.ratio(4, 5), showBox: true)
        d.setCropAngle(6)
        await settle()
    }
}
