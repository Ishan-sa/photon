import AppKit
import PhotonCore

/// `--ps-perspective-warp-suite <dir>`: Edit ▸ Perspective Warp through its canvas handler and keys, on a drawn
/// building seen from its corner with the camera tilted up (1500 × 1000). Prints PASS or FAIL per check and writes pictures.
@MainActor enum PerspectiveWarpHarness {
    static let W = 1500, H = 1000
    static let focal = 1000.0, tilt = 14.0 * .pi / 180
    /// The building, metres (y down, z away): its corner, and which way its faces run.
    static let corner = (x: -0.6, z: 13.0), top = -6.4, ground = 1.6
    static let faces = [(x: -cos(50 * Double.pi / 180), z: sin(50 * Double.pi / 180), long: 9.0), (x: cos(38 * Double.pi / 180), z: sin(38 * Double.pi / 180), long: 11.0)]

    /// The picture's place (px) of a point `s` metres along a face, at height `y`.
    static func place(_ face: Int, _ s: Double, _ y: Double) -> CGPoint {
        let f = faces[face], X = corner.x + f.x * s, Z = corner.z + f.z * s
        let v = y * cos(tilt) + Z * sin(tilt), w = Z * cos(tilt) - y * sin(tilt)
        return CGPoint(x: Double(W) / 2 + focal * X / w, y: Double(H) / 2 + focal * v / w)
    }

    static func scene() -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H { for x in 0..<W {
            var sum = (0.0, 0.0, 0.0)
            for s in 0..<4 {
                let u = (Double(x) + (s % 2 == 0 ? 0.25 : 0.75) - Double(W) / 2) / focal, v = (Double(y) + (s < 2 ? 0.25 : 0.75) - Double(H) / 2) / focal
                let c = colour(u, v * cos(tilt) - sin(tilt), cos(tilt) + v * sin(tilt))
                sum.0 += c.0; sum.1 += c.1; sum.2 += c.2
            }
            let i = (y * W + x) * 4
            px[i] = UInt8(sum.0 / 4); px[i + 1] = UInt8(sum.1 / 4); px[i + 2] = UInt8(sum.2 / 4)
        } }
        return RGBABitmap(width: W, height: H, pixels: px)
    }

    private static func colour(_ dx: Double, _ dy: Double, _ dz: Double) -> (Double, Double, Double) {
        for (i, f) in faces.enumerated() {
            let d = dx * f.z - dz * f.x, t = (corner.x * f.z - corner.z * f.x) / d, s = f.x * (t * dx - corner.x) + f.z * (t * dz - corner.z), y = t * dy
            guard t > 0, s >= 0, s <= f.long, y >= top, y <= ground else { continue }
            let shade = i == 0 ? 0.78 : 1.0, a = s / 1.5, b = (y - top) / 1.6, u = a - a.rounded(.down), v = b - b.rounded(.down)
            func c(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) { (r * shade, g * shade, b * shade) }
            if y < top + 0.18 { return c(120, 70, 55) }                                 // the cornice
            if u > 0.25, u < 0.75, v > 0.25, v < 0.78 { return u < 0.3 || u > 0.7 || v < 0.3 || v > 0.73 || abs(u - 0.5) < 0.02 ? c(245, 243, 238) : c(75, 100, 125) }
            return v < 0.03 ? c(170, 130, 105) : c(214, 178, 148)
        }
        if dy > 0 { let k = ground / dy, X = dx * k, Z = dz * k; return abs((X / 2) - (X / 2).rounded()) < 0.015 || abs((Z / 2) - (Z / 2).rounded()) < 0.015 ? (125, 125, 122) : (158, 157, 152) }
        let k = min(max(-dy * 1.4, 0), 1)
        return (205 - 95 * k, 222 - 62 * k, 238 - 20 * k)
    }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-perspective-warp-suite"), i + 1 < a.count, let doc = DocumentSession.shared.active else { return }
        let dir = URL(fileURLWithPath: a[i + 1], isDirectory: true), session = DocumentSession.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool, _ why: @autoclosure () -> String = "") { print(ok ? "PASS" : "FAIL", n, ok ? "" : why()); if ok { passed += 1 } else { failed += 1 } }
        func pause(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) async { await PSHarness.press(k); await pause(60) }
        func shot(_ n: String) async { await pause(3000); PSHarness.snapshot(to: dir.appendingPathComponent(n + ".png")) }
        defer { print("perspective warp suite: \(passed) passed, \(failed) failed") }

        let pkg = doc.package
        doc.change(label: "Scene") { d in
            d.canvas.width = W; d.canvas.height = H
            _ = try? RefineEdgeDocument.newPixelLayer(scene(), matte: SelectionMatte(width: W, height: H, fill: 1), asMask: false, name: "Building", above: nil, in: &d, package: pkg)
        }
        guard let layer = doc.document.layers.last else { check("the building is drawn", false); return }
        doc.select([layer.id])
        session.tool = .move
        doc.fitOnScreen()
        await pause(400)
        save(doc, dir.appendingPathComponent("01-building.png"))

        // what a mouse does, through the canvas's own handler
        func ev(_ p: CGPoint, _ m: NSEvent.ModifierFlags = []) -> CanvasEvent { CanvasEvent(point: p, viewPoint: doc.mapping.toView(p), modifiers: m) }
        func drag(_ p: CGPoint, _ q: CGPoint, _ m: NSEvent.ModifierFlags = [], hold: Bool = false) async {
            guard let h = CanvasTools.handler(for: session.tool, doc: doc) else { return }
            h.hover(ev(p, m), doc: doc, session: session)
            h.down(ev(p, m), doc: doc, session: session)
            for i in 1...10 { let t = CGFloat(i) / 10; h.drag(ev(CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t), m), doc: doc, session: session) }
            if !hold { h.up(ev(q, m), doc: doc, session: session) }
            await pause(30)
        }
        func click(_ p: CGPoint, _ m: NSEvent.ModifierFlags = []) async {
            guard let h = CanvasTools.handler(for: session.tool, doc: doc) else { return }
            h.hover(ev(p, m), doc: doc, session: session); h.down(ev(p, m), doc: doc, session: session); h.up(ev(p, m), doc: doc, session: session)
            await pause(30)
        }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        func near(_ a: CGPoint, _ b: CGPoint, _ d: Double = 0.01) -> Bool { Double(hypot(a.x - b.x, a.y - b.y)) <= d }

        // opening
        let menu = CanvasContextMenuProbe.menu(doc, session: session, at: CGPoint(x: 750, y: 500)).items.map(\.title)
        check("the canvas menu has it after Puppet Warp", menu.firstIndex(of: "Perspective Warp") == menu.firstIndex(of: "Puppet Warp").map { $0 + 1 }, "\(menu)")
        check("Edit ▸ Perspective Warp opens it", PSShortcutActions.perform("edit.perspectiveWarp") && PerspectiveWarpWorkspace.isActive(doc))
        guard let s = PerspectiveWarpWorkspace.session(doc) else { return }
        check("in Layout, with no planes", s.mode == .layout && s.warp.planes.isEmpty && s.destructive)
        check("Puppet Warp and Blur Gallery can't open over it", !PuppetWarpWorkspace.canOpen(doc) && !BlurGalleryWorkspace.canOpen(doc))
        await press("w")
        check("W needs a plane", s.mode == .layout)
        await shot("02-layout-empty")

        // the left face
        let l = [place(0, 9, top), place(0, 0, top), place(0, 0, ground), place(0, 9, ground)], r = [l[1], place(1, 11, top), place(1, 11, ground), l[2]]
        await drag(CGPoint(x: l[0].x + 40, y: 300), CGPoint(x: l[1].x - 40, y: 640))
        check("a drag draws a plane", s.warp.planes.count == 1)
        guard s.warp.planes.count == 1 else { return }
        for k in 0..<4 { await drag(s.warp.corners(s.warp.planes[0], .layout)[k], l[k]) }
        check("its corners go where they're dragged", zip(s.warp.corners(s.warp.planes[0], .layout), l).allSatisfy { near($0, $1) }, "\(s.warp.corners(s.warp.planes[0], .layout)) \(l)")
        // the right one, drawn beside it: near sides light up and join
        let beside = CGPoint(x: l[1].x + 6, y: l[1].y + 4)
        await drag(CGPoint(x: r[1].x - 60, y: r[2].y - 20), beside, hold: true)
        check("beside a plane its side lights up", s.near.count == 2, "\(s.near.count) \(s.draft ?? [])")
        await shot("03-layout-joining")
        CanvasTools.handler(for: session.tool, doc: doc)?.up(ev(beside), doc: doc, session: session)
        check("and joins when let go", s.warp.planes.count == 2 && s.warp.pins.count == 6 && s.warp.joints.count == 1, s.warp.summary)
        guard s.warp.planes.count == 2 else { return }
        for k in [1, 2] { await drag(s.warp.corners(s.warp.planes[1], .layout)[k], r[k]) }
        check("the right face is laid too", zip(s.warp.corners(s.warp.planes[1], .layout), r).allSatisfy { near($0, $1) }, "\(s.warp.corners(s.warp.planes[1], .layout)) \(r)")
        await drag(l[1], CGPoint(x: l[1].x + 30, y: l[1].y - 20))
        check("a joined corner moves in both", s.warp.corners(s.warp.planes[0], .layout)[1] == s.warp.corners(s.warp.planes[1], .layout)[0] && !near(s.warp.corners(s.warp.planes[1], .layout)[0], l[1]))
        await press("cmd+z")
        check("⌘Z takes that back", near(s.warp.corners(s.warp.planes[1], .layout)[0], l[1]) && PerspectiveWarpWorkspace.isActive(doc))
        await press("shift+cmd+z"); await press("cmd+z")
        check("⇧⌘Z and ⌘Z again", near(s.warp.corners(s.warp.planes[1], .layout)[0], l[1]))
        // ⇧ along a side
        let side = middle(r[1], r[2]), out = place(1, 12.5, (top + ground) / 2)
        await drag(side, out, .shift)
        let longer = s.warp.corners(s.warp.planes[1], .layout)
        check("⇧-dragging a side runs it on in perspective", near(longer[1], place(1, 12.5, top), 1.5) && near(longer[2], place(1, 12.5, ground), 1.5), "\(longer) \(place(1, 12.5, top))")
        await press("cmd+z")
        // Delete
        await click(CGPoint(x: middle(r[0], r[2]).x + 20, y: middle(r[0], r[2]).y))
        await press("delete")
        check("Delete takes the plane clicked away", s.warp.planes.count == 1 && s.warp.pins.count == 4)
        await press("cmd+z")
        check("two again", s.warp.planes.count == 2)
        await shot("04-layout")

        // Warp
        await press("return")
        check("Return goes on to Warp", s.mode == .warp && PerspectiveWarpWorkspace.isActive(doc))
        await press("l"); let layout = s.mode; await press("w")
        check("L and W switch", layout == .layout && s.mode == .warp)
        await click(middle(l[0], l[3]), .shift)
        let left = s.warp.planes[0]
        func upright(_ p: PerspectiveWarp.Plane, _ a: Int, _ b: Int) -> Double { let c = s.warp.corners(p, .warp); return Double(abs(c[a].x - c[b].x)) }
        check("⇧-click straightens a side", upright(left, 0, 3) < 1e-6 && s.warp.straight.count == 1 && abs(l[0].x - l[3].x) > 15)
        let c0 = s.warp.corners(left, .warp)[0]
        await drag(c0, CGPoint(x: c0.x - 40, y: c0.y + 5))
        check("and it stays straight when a pin is dragged", upright(left, 0, 3) < 1e-6 && near(s.warp.corners(left, .warp)[0], CGPoint(x: c0.x - 40, y: c0.y + 5)))
        await shot("05-warp-one-straight")
        await click(middle(s.warp.corners(left, .warp)[0], s.warp.corners(left, .warp)[3]), .shift)
        check("⇧-click again frees it", s.warp.straight.isEmpty)
        PerspectiveWarpWorkspace.removeWarp(doc)
        check("Remove Warp puts the pins back", s.warp.isIdentity && s.warp.planes.count == 2)
        PerspectiveWarpWorkspace.auto(doc, vertical: true, horizontal: false)
        check("Auto-straighten vertical lines", s.warp.straight.count == 3 && s.warp.planes.allSatisfy { upright($0, 0, 3) < 1e-6 && upright($0, 1, 2) < 1e-6 })
        // every upright of the building, windows' too, is upright now
        func off(_ face: Int, _ m: Double) -> Double {
            let k = PerspectiveWarpSolution.of(s.warp), p = (0...20).map { k.forward(place(face, m, top + 0.05 + (ground - top - 0.1) * Double($0) / 20)) }
            return Double(p.map(\.x).max()! - p.map(\.x).min()!)
        }
        let uprights = [(0, 1.5), (0, 4.5), (0, 7.5), (1, 1.5), (1, 6), (1, 9)].map { off($0.0, $0.1) }
        check("the building's own uprights are within \(String(format: "%.2f", uprights.max()!)) px of upright", uprights.max()! < 0.5)
        await shot("06-warp-verticals")
        // arrows
        let p1 = s.warp.corners(left, .warp)[1]
        await click(p1)
        await press("up"); await press("shift+up"); await press("shift+up")
        check("the arrows move the pin 1 px, ⇧ 10", near(s.warp.corners(left, .warp)[1], CGPoint(x: p1.x, y: p1.y - 21), 1e-6), "\(s.warp.corners(left, .warp)[1]) \(p1)")
        for _ in 0..<3 { await press("cmd+z") }
        await press("h")
        check("H hides the grid", s.gridHidden)
        await shot("07-warp-grid-hidden")
        await press("h")
        // timing of a drag, as the picture follows it
        let t0 = ContinuousClock.now
        await drag(p1, CGPoint(x: p1.x, y: p1.y + 30))
        print("a drag of 10 moves: \(ContinuousClock.now - t0)")
        await press("cmd+z")
        PerspectiveWarpWorkspace.auto(doc, vertical: false, horizontal: true)
        check("then Auto-level horizontal lines", s.warp.straight.count == 7)
        await shot("08-warp-both")
        await press("cmd+z")
        let warped = s.warp
        await press("return")
        await pause(600)
        check("Return commits: the pixels changed, one step", !PerspectiveWarpWorkspace.isActive(doc) && doc.undoLabel == "Perspective Warp" && doc.document.layer(layer.id)?.filters.isEmpty == true && doc.document.layer(layer.id)?.content != layer.content)
        save(doc, dir.appendingPathComponent("09-committed.png"))
        doc.undo()
        check("Undo takes it back", doc.document.layer(layer.id)?.content == layer.content)

        // a smart object
        doc.convertToSmartObject()
        await pause(300)
        _ = PSShortcutActions.perform("edit.perspectiveWarp")
        guard let id = doc.activeLayerID, let s2 = PerspectiveWarpWorkspace.session(doc) else { check("it opens on a smart object", false); return }
        check("on a smart object it's a smart filter", !s2.destructive)
        PerspectiveWarpWorkspace.change(doc) { $0 = warped }
        await press("return"); await press("return")
        let f = doc.document.layer(id)?.filters.first
        check("Perspective Warp under Smart Filters", f?.kind == .perspectiveWarp && f?.perspectiveWarp == warped && doc.document.layer(id)?.filterMask != nil)
        await shot("10-smart-filter")
        SmartFilterDialog.edit(layer: id, index: 0, in: doc)
        let s3 = PerspectiveWarpWorkspace.session(doc)
        check("a double-click opens it again with its planes and pins", s3?.warp == warped && s3?.mode == .warp)
        PerspectiveWarpWorkspace.auto(doc, vertical: true, horizontal: true)
        await press("esc")
        check("Esc leaves it as it was", !PerspectiveWarpWorkspace.isActive(doc) && doc.document.layer(id)?.filters.first?.perspectiveWarp == warped)
    }

    private static func save(_ doc: DocumentModel, _ url: URL) {
        guard let cg = doc.renderer.cgImage(doc.renderer.render(doc.document, scale: 1), colorSpace: doc.document.canvas.colorSpace) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }
}
