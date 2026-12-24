import AppKit
import PhotonCore

/// `--ps-vanishing-suite`: Filter ▸ Vanishing Point through its window's own calls and keys, on a drawn room
/// (two walls that meet at a corner, 900 × 600). Prints PASS or FAIL per check.
/// `--ps-vanishing-png <file>`: the window with a plane on each wall and a copy across the corner.
/// `--ps-vanishing "corners x,y x,y x,y x,y; tear e x,y; tool stamp; source x,y; stroke x,y x,y; snap out.png; ok"`: by hand, on the open document.
@MainActor enum VanishingHarness {
    /// Where the walls meet, and how they run: canvas px of a point `a` along a wall and `b` down it.
    static func wall(_ right: Bool, _ a: Double, _ b: Double) -> CGPoint {
        let n = (0.75 * 0.75 + 0.66 * 0.66).squareRoot(), d = right ? (0.66 / n, -0.75 / n) : (-0.75 / n, -0.66 / n)
        let x = -20 + d.0 * a, y = -220 + b, z = 1040 + d.1 * a
        return CGPoint(x: x / z * 760 + 450, y: y / z * 760 + 300)
    }
    /// Checks on both walls, a red mark at (120, 160) of the right one.
    static func scene() -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: 900 * 600 * 4)
        let n = (0.75 * 0.75 + 0.66 * 0.66).squareRoot()
        for y in 0..<600 { for x in 0..<900 {
            let rx = (Double(x) + 0.5 - 450) / 760, ry = (Double(y) + 0.5 - 300) / 760
            var c = (60, 60, 70)
            for right in [false, true] {
                let d = right ? (0.66 / n, -0.75 / n) : (-0.75 / n, -0.66 / n)
                // the ray meets the wall's plane, whose direction is d
                let k = (-20 * -d.1 + 1040 * d.0) / (rx * -d.1 + d.0), a = (rx * k + 20) * d.0 + (k - 1040) * d.1, b = ry * k + 220
                guard k > 0, a >= 0, (right ? rx * k : -rx * k) >= (right ? -20 : 20) else { continue }
                let on = (Int((a / 48).rounded(.down)) + Int((b / 48).rounded(.down))) % 2 == 0
                c = right && abs(a - 120) < 36 && abs(b - 160) < 36 ? (230, 25, 25) : on ? (180, 180, right ? 130 : 180) : (90, 100, 100)
            }
            let i = (y * 900 + x) * 4
            px[i] = UInt8(c.0); px[i + 1] = UInt8(c.1); px[i + 2] = UInt8(c.2)
        } }
        return RGBABitmap(width: 900, height: 600, pixels: px)
    }

    static func run(_ a: [String]) async {
        guard a.contains(where: { $0.hasPrefix("--ps-vanishing") }), let doc = DocumentSession.shared.active else { return }
        func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        if let s = value("--ps-vanishing") { await script(s, doc) }
        guard a.contains("--ps-vanishing-suite") || value("--ps-vanishing-png") != nil else { return }
        let all = SelectionMatte(width: 900, height: 600, fill: 1), pkg = doc.package
        doc.change(label: "Scene") { d in _ = try? RefineEdgeDocument.newPixelLayer(scene(), matte: all, asMask: false, name: "Scene", above: nil, in: &d, package: pkg) }
        if let l = doc.document.layers.last { doc.select([l.id]) }
        if let f = value("--ps-vanishing-png") { await picture(doc, URL(fileURLWithPath: f)) }
        if a.contains("--ps-vanishing-suite") { await suite(doc) }
    }

    private static func opened(_ doc: DocumentModel) async -> VanishingWorkspace? {
        VanishingWorkspace.open(in: doc)
        for _ in 0..<200 where VanishingWorkspace.current?.model.loaded != true { try? await Task.sleep(for: .milliseconds(50)) }
        return VanishingWorkspace.current
    }

    static func closed() async -> Bool {
        for _ in 0..<400 where VanishingWorkspace.isOpen { try? await Task.sleep(for: .milliseconds(50)) }
        return !VanishingWorkspace.isOpen
    }

    private static func drag(_ m: VanishingModel, _ p: [CGPoint], _ mods: VanishingModel.Mods = []) {
        m.down(p[0], mods)
        for i in 1..<max(p.count, 1) where p.count > 1 { for k in 1...6 {
            let t = CGFloat(k) / 6
            m.dragged(CGPoint(x: p[i - 1].x + (p[i].x - p[i - 1].x) * t, y: p[i - 1].y + (p[i].y - p[i - 1].y) * t), mods)
        } }
        m.up()
    }

    /// Four clicks round 0–400 along the right wall, then the left one pulled out of its corner edge.
    private static func walls(_ m: VanishingModel) {
        m.tool = .create
        for p in [wall(true, 0, 40), wall(true, 400, 40), wall(true, 400, 440), wall(true, 0, 440)] { m.down(p); m.up() }
        let e = CGPoint(x: (wall(true, 0, 40).x + wall(true, 0, 440).x) / 2, y: (wall(true, 0, 40).y + wall(true, 0, 440).y) / 2)
        drag(m, [e, wall(false, 300, 240)], .command)
    }

    private static func picture(_ doc: DocumentModel, _ url: URL) async {
        guard let w = await opened(doc) else { return }
        let m = w.model
        walls(m)
        try? await Task.sleep(for: .milliseconds(400))
        w.snapshot(to: url.deletingPathExtension().appendingPathExtension("planes.png"))
        m.tool = .marquee
        drag(m, [wall(true, 72, 112), wall(true, 168, 208)])
        drag(m, [wall(true, 120, 160), wall(true, 2, 300)], .option)
        try? await Task.sleep(for: .milliseconds(400))
        w.snapshot(to: url)
        m.tool = .stamp; m.hover = wall(true, 250, 200)
        try? await Task.sleep(for: .milliseconds(400))
        w.snapshot(to: url.deletingPathExtension().appendingPathExtension("stamp.png"))
        m.altDown = false
        w.cancel()
        _ = await closed()
    }

    private static func script(_ s: String, _ doc: DocumentModel) async {
        guard let w = await opened(doc) else { print("vanishing: didn't open"); return }
        let m = w.model
        try? await Task.sleep(for: .milliseconds(300))
        for line in s.split(separator: ";") {
            let t = line.split(separator: " ").map(String.init), p = t.dropFirst().compactMap { x -> CGPoint? in
                let n = x.split(separator: ",").compactMap { Double($0) }
                return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil
            }
            let start = Date()
            switch t.first {
            case "corners": m.tool = .create; for q in p { m.down(q); m.up() }
            case "tear": if let id = m.selected, let c = m.engine?.corners(of: id), c.count == 4, t.count > 2, let e = Int(t[1]) {
                m.tool = .edit; drag(m, [CGPoint(x: (c[e].x + c[(e + 1) % 4].x) / 2, y: (c[e].y + c[(e + 1) % 4].y) / 2), p[0]], .command)
            }
            case "tool": if let x = VanishingTool(rawValue: t[1]) { m.tool = x }
            case "size": m.stamp.diameter = Double(t[1]) ?? 100; m.brush.diameter = m.stamp.diameter
            case "heal": let h = PlaneHeal(rawValue: t[1]) ?? .off; m.stamp.heal = h; m.brush.heal = h; m.heal = h
            case "feather": m.feather = Double(t[1]) ?? 1
            case "source": m.tool = .stamp; m.down(p[0], .option); m.up()
            case "stroke": drag(m, p)
            case "copy": m.tool = .marquee; drag(m, [p[0], p[1]]); drag(m, [p[2], p[3]], .option)
            case "hover": m.hover = p[0]
            case "snap": try? await Task.sleep(for: .milliseconds(300)); w.snapshot(to: URL(fileURLWithPath: t[1]))
            case "ok": w.commit(); print("vanishing: closed", await closed())
            default: print("vanishing: ?", line)
            }
            print("vanishing:", line.prefix(40), String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000), "planes:", m.engine?.planes.count ?? 0, m.selected.flatMap { m.engine?.quality(of: $0).rawValue } ?? "-")
        }
    }

    // MARK: The suite

    private static func suite(_ doc: DocumentModel) async {
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func press(_ k: String) async { await PSHarness.press(k); try? await Task.sleep(for: .milliseconds(80)) }
        let red = RGB(230 / 255, 25 / 255, 25 / 255)
        func close(_ c: RGB?, _ d: RGB, _ by: Double = 0.06) -> Bool { c.map { abs($0.r - d.r) < by && abs($0.g - d.g) < by && abs($0.b - d.b) < by } ?? false }

        VanishingModel.lastStamp = .init(diameter: 100, hardness: 50); VanishingModel.lastBrush = .init(diameter: 100, hardness: 50)
        await press("opt+cmd+v")
        for _ in 0..<200 where VanishingWorkspace.current?.model.loaded != true { try? await Task.sleep(for: .milliseconds(50)) }
        guard let w = VanishingWorkspace.current, let m = w.model.engine.map({ _ in w.model }), let e = m.engine else { check("⌥⌘V opens Vanishing Point", false); print("vanishing suite: 0 passed, 1 failed"); return }
        check("⌥⌘V opens Vanishing Point", true)
        check("with no planes, on the Create Plane tool", m.tool == .create && e.planes.isEmpty)
        check("Liquify can't open over it", !LiquifyWorkspace.canOpen(doc))

        // planes
        m.down(wall(true, 0, 40)); m.up(); m.down(wall(true, 400, 40)); m.up()
        await press("delete")
        check("Backspace takes the last corner back", m.nodes.count == 1)
        m.nodes = []
        for p in [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 10), CGPoint(x: 10, y: 100)] { m.down(p); m.up() }
        check("crossed corners make no plane", e.planes.isEmpty && m.nodes.count == 3)
        await press("esc")
        check("Esc drops the corners, not the window", m.nodes.isEmpty && VanishingWorkspace.isOpen)
        walls(m)
        check("four clicks make a plane, and the tool goes to Edit Plane", e.planes.count == 2 && m.tool == .edit)
        check("⌘-drag on an edge pulls out a plane square to it", [90, 270].contains(e.planes.last?.fold?.angle ?? 0) && m.selected == e.planes.last?.id)
        check("the grid is blue", e.planes.allSatisfy { e.quality(of: $0.id) == .good })
        let folded = e.planes
        await press("cmd+z")
        check("⌘Z takes the second plane away", e.planes.count == 1)
        await press("shift+cmd+z")
        check("⇧⌘Z brings it back", e.planes == folded)
        let angle = m.angle ?? 0
        m.angleBegan(); m.angle = angle + 20
        check("Angle turns it", e.planes.last?.fold?.angle == angle + 20)
        m.undo()
        check("undone", m.angle == angle)
        // the left wall's place: the lens isn't known, so its far edge is set by hand with the angle
        let first = e.planes[0].id, far = e.corners(of: first)[1]
        drag(m, [CGPoint(x: (far.x + e.corners(of: first)[2].x) / 2, y: (far.y + e.corners(of: first)[2].y) / 2), wall(true, 300, 240)])
        check("dragging an edge follows the perspective", hypot(e.corners(of: first)[1].x - wall(true, 300, 40).x, e.corners(of: first)[1].y - wall(true, 300, 40).y) < 2)
        m.undo()
        m.down(far); m.dragged(CGPoint(x: far.x, y: far.y + 700)); m.up()
        check("a corner dragged too far isn't a plane", e.quality(of: first) == .invalid)
        m.undo()
        check("undone too", e.planes == folded)

        // marquee
        await press("m")
        check("M is the Marquee tool", m.tool == .marquee)
        drag(m, [wall(true, 72, 112), wall(true, 168, 208)])
        check("a drag selects on the plane", e.marquee != nil && e.isSelected(wall(true, 120, 160)) && !e.isSelected(wall(true, 200, 160)))
        drag(m, [wall(true, 120, 160), wall(true, 300, 330)], .option)
        check("⌥-drag copies it", e.piece != nil && close(e.color(at: wall(true, 300, 330)), red) && close(e.color(at: wall(true, 120, 160)), red))
        drag(m, [wall(true, 300, 330), wall(true, 1, 330)])
        check("it bends round the corner", close(e.color(at: wall(true, 16, 330)), red) && close(e.color(at: wall(false, 16, 330)), red))
        check("and leaves where it was", !close(e.color(at: wall(true, 300, 330)), red))
        await press("t")
        check("T is the Transform tool, with eight handles", m.tool == .transform && m.handles().count == 8 && e.piece != nil)
        let was = e.piece!.place
        if let h = m.handles().first(where: { $0.x == 1 && $0.y == 1 }), let c = m.handles().first(where: { $0.x == -1 && $0.y == -1 }) {
            drag(m, [h.at, CGPoint(x: (h.at.x + c.at.x) / 2, y: (h.at.y + c.at.y) / 2)])
        }
        check("a corner scales it", (e.piece?.place.a ?? 1) < 0.8)
        m.undo()
        check("undone", e.piece?.place == was)
        await press("cmd+d")
        check("⌘D puts it down", e.piece == nil && e.marquee == nil && close(e.color(at: wall(true, 16, 330)), red))
        m.undo(); m.undo(); m.undo()
        await press("m")
        m.down(wall(true, 200, 200), clicks: 2); m.up()
        check("a double-click selects the plane", e.isSelected(wall(true, 10, 50)) && e.isSelected(wall(true, 390, 430)))
        await press("cmd+d")
        drag(m, [wall(true, 252, 252), wall(true, 324, 324)])
        drag(m, [wall(true, 288, 288), wall(true, 120, 160)], .command)
        check("⌘-drag fills it from there", close(e.color(at: wall(true, 288, 288)), red))
        await press("delete")
        check("Backspace throws it away", e.piece == nil && !close(e.color(at: wall(true, 288, 288)), red))

        // stamp
        await press("s")
        m.stamp.diameter = 120; m.stamp.hardness = 100
        await press("]")
        check("] makes the brush bigger", m.stamp.diameter > 120)
        m.stamp.diameter = 120
        m.down(wall(true, 120, 160)); m.up()
        check("without a source nothing is stamped", close(e.color(at: wall(true, 120, 160)), red))
        m.down(wall(true, 120 + 96, 160 + 96), .option); m.up()
        drag(m, [wall(true, 118, 160), wall(true, 122, 160)])
        check("⌥-click, then paint: the mark is gone", !close(e.color(at: wall(true, 120, 160)), red, 0.3) && !close(e.color(at: wall(true, 100, 140)), red, 0.3))
        m.undo()
        check("undone in one step", close(e.color(at: wall(true, 120, 160)), red))

        // brush, eyedropper
        await press("i")
        m.down(wall(true, 120, 160)); m.up()
        check("the Eyedropper sets the brush's colour", close(m.color, red))
        await press("b")
        m.color = RGB(0, 1, 0); m.brush = .init(diameter: 60, hardness: 100)
        drag(m, [wall(true, 200, 300), wall(true, 320, 300)])
        check("the Brush paints along the wall", close(e.color(at: wall(true, 260, 300)), m.color) && !close(e.color(at: wall(true, 260, 360)), m.color))

        // measure
        await press("r")
        drag(m, [wall(true, 40, 100), wall(true, 240, 100)])
        m.length = 5
        check("a measurement takes a true length", abs((m.length ?? 0) - 5) < 0.01)
        drag(m, [wall(true, 40, 200), wall(true, 140, 200)])
        check("and the next goes by it", abs((m.length ?? 0) - 2.5) < 0.05)

        // paste
        let ctx = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        m.paste(ctx.makeImage()!)
        check("a pasted picture floats at the top left", close(e.color(at: CGPoint(x: 40, y: 30)), RGB(0, 0, 1)) && m.tool == .marquee)
        drag(m, [CGPoint(x: 40, y: 30), wall(true, 330, 120)])
        check("and goes onto the plane it's dragged to", e.piece?.root == first && close(e.color(at: wall(true, 330, 120)), RGB(0, 0, 1)) && !close(e.color(at: CGPoint(x: 40, y: 30)), RGB(0, 0, 1)))

        // OK, and again
        let layers = doc.document.layers.count, steps = doc.historyLabels.count
        w.commit()
        check("OK closes it", await closed())
        check("into the pixel layer, one History step", doc.document.layers.count == layers && doc.historyLabels.count == steps + 1 && doc.historyLabels.last == "Vanishing Point")
        check("the planes are kept", doc.document.planes == folded)
        let now = doc.renderer.cgImage(doc.renderer.render(doc.document, scale: 1), colorSpace: doc.document.canvas.colorSpace)
        let seen = now.map { VanishingPoint(CIImage(cgImage: $0), canvas: doc.document.canvas) }
        check("the document shows it", close(seen?.color(at: wall(true, 260, 300)), RGB(0, 1, 0)) && close(seen?.color(at: wall(true, 330, 120)), RGB(0, 0, 1)) && close(seen?.color(at: wall(true, 120, 160)), red))
        doc.undo()
        check("undone in one step", doc.document.planes.isEmpty && doc.historyLabels.count == steps + 1)
        doc.redo()
        // an empty layer above: the picture below shows, and the result goes on the empty one
        doc.newPixelLayer()
        let empty = doc.activeLayerID, old = doc.document.layers.first { $0.name == "Scene" }
        guard let w2 = await opened(doc) else { check("it opens again", false); print("vanishing suite: \(passed) passed, \(failed + 1) failed"); return }
        check("it opens again with its planes, on Edit Plane", w2.model.tool == .edit && w2.model.engine?.planes == folded)
        check("an empty layer shows what's below it", close(w2.model.engine?.color(at: wall(true, 120, 160)), red))
        w2.model.tool = .brush; w2.model.color = RGB(1, 1, 0); w2.model.brush = .init(diameter: 60, hardness: 100)
        drag(w2.model, [wall(true, 200, 200), wall(true, 210, 200)])
        w2.commit()
        _ = await closed()
        check("and takes the result", doc.activeLayerID == empty && doc.document.layers.count == layers + 1 && doc.document.layers.first { $0.name == "Scene" } == old)
        if let w3 = await opened(doc) {
            w3.model.tool = .brush
            drag(w3.model, [wall(true, 300, 200), wall(true, 310, 200)])
            let before = doc.document
            await press("esc")
            check("Esc cancels: nothing changes", await closed() && doc.document == before)
        }
        print("vanishing suite: \(passed) passed, \(failed) failed")
    }
}
