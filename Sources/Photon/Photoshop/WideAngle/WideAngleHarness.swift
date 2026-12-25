import AppKit
import PhotonCore

/// `--ps-wide-angle-suite <dir>`: Filter ▸ Adaptive Wide Angle through its window's own calls and keys, on a drawn
/// room seen through a fisheye lens (15 mm, 1500 × 1000). Prints PASS or FAIL per check and writes pictures.
@MainActor enum WideAngleHarness {
    static let W = 1500, H = 1000
    /// The room: 5 × 2.8 m, its back wall 3 m away, tiles of 40 cm on the floor and pictures on the wall.
    static let X = 2.5, Y = 1.4, Z = 3.0
    static let focal = 15.0

    /// The picture's place (px) of a point in space: equisolid, as fisheye lenses are.
    static func place(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let n = (x * x + y * y + z * z).squareRoot(), t = acos(z / n), d = max((x * x + y * y).squareRoot(), 1e-9)
        let R = (Double(W * W + H * H)).squareRoot() / 2, r = 2 * focal / 21.6333 * sin(t / 2) * R
        return CGPoint(x: Double(W) / 2 + x / d * r, y: Double(H) / 2 + y / d * r)
    }

    static func scene() -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: W * H * 4)
        let R = (Double(W * W + H * H)).squareRoot() / 2, f = focal / 21.6333 * R
        for y in 0..<H { for x in 0..<W {
            var sum = (0.0, 0.0, 0.0)
            for s in 0..<4 {
                let u = Double(x) + (s % 2 == 0 ? 0.25 : 0.75) - Double(W) / 2, v = Double(y) + (s < 2 ? 0.25 : 0.75) - Double(H) / 2
                let r = max((u * u + v * v).squareRoot(), 1e-9), t = 2 * asin(min(r / (2 * f), 1))
                let c = colour(sin(t) * u / r, sin(t) * v / r, cos(t))
                sum.0 += c.0; sum.1 += c.1; sum.2 += c.2
            }
            let i = (y * W + x) * 4
            px[i] = UInt8(sum.0 / 4); px[i + 1] = UInt8(sum.1 / 4); px[i + 2] = UInt8(sum.2 / 4)
        } }
        return RGBABitmap(width: W, height: H, pixels: px)
    }

    private static func colour(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double, Double) {
        let kx = X / max(abs(x), 1e-9), ky = Y / max(abs(y), 1e-9), kz = z > 0 ? Z / z : .infinity, k = min(kx, ky, kz)
        let a = x * k, b = y * k, c = z * k
        func line(_ v: Double, _ every: Double, _ w: Double) -> Bool { abs(v / every - (v / every).rounded()) * every < w }
        if k == kz {
            for m in [-1.4, 0, 1.4] where abs(a - m) < 0.45 && abs(b + 0.15) < 0.55 { return abs(a - m) > 0.4 || abs(b + 0.15) > 0.5 ? (60, 50, 45) : (120, 150 + 30 * m, 190) }
            // a ball in each corner of the wall: round in life
            if hypot(abs(a) - 2.1, b + 1.05) < 0.2 { return (200, 90, 60) }
            return b > Y - 0.12 ? (245, 245, 245) : (215, 208, 196)
        }
        if k == ky { return y > 0 ? (line(a, 0.4, 0.012) || line(c, 0.4, 0.012) ? (120, 95, 75) : (185, 150, 118)) : (238, 238, 236) }
        // side walls: a door with an upright frame
        if abs(c - 1.7) < 0.45, b > -0.7 { return abs(c - 1.7) > 0.38 || b < -0.63 ? (250, 250, 250) : (150, 165, 160) }
        return b > Y - 0.12 ? (245, 245, 245) : (200, 192, 180)
    }

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-wide-angle-suite"), i + 1 < a.count, let doc = DocumentSession.shared.active else { return }
        let dir = URL(fileURLWithPath: a[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func press(_ k: String) async { await PSHarness.press(k); try? await Task.sleep(for: .milliseconds(60)) }
        defer { print("wide angle suite: \(passed) passed, \(failed) failed") }

        let pkg = doc.package
        doc.change(label: "Scene") { d in
            d.canvas.width = W; d.canvas.height = H
            _ = try? RefineEdgeDocument.newPixelLayer(scene(), matte: SelectionMatte(width: W, height: H, fill: 1), asMask: false, name: "Room", above: nil, in: &d, package: pkg)
        }
        guard let layer = doc.document.layers.last else { check("the room is drawn", false); return }
        doc.select([layer.id])
        save(doc, dir.appendingPathComponent("1-room.png"))

        await press("opt+shift+cmd+a")
        for _ in 0..<600 where WideAngleWorkspace.current?.model.settled != true { try? await Task.sleep(for: .milliseconds(50)) }
        guard let w = WideAngleWorkspace.current else { check("⌥⇧⌘A opens Adaptive Wide Angle", false); return }
        let m = w.model
        func settle() async { for _ in 0..<1200 where !m.settled { try? await Task.sleep(for: .milliseconds(25)) } }
        check("⌥⇧⌘A opens Adaptive Wide Angle", m.loaded && m.tool == .constraint)
        check("a picture with no metadata starts on Perspective, and As Shot is off", m.correction == .perspective && m.shot == nil && !m.asShot)
        check("Liquify and Vanishing Point can't open over it", !LiquifyWorkspace.canOpen(doc) && !VanishingWorkspace.canOpen(doc))
        check("Full Spherical and Auto say why they can't be used", m.problem(.spherical) != nil && m.problem(.auto) != nil)
        m.correction = .spherical
        check("and can't be chosen", m.correction == .perspective)
        m.correction = .fisheye
        m.keep(); m.filter["focal"] = focal
        await settle()
        w.snapshot(to: dir.appendingPathComponent("2-window-no-constraints.png"))

        /// How far a line of the room strays from straight in the result, px of the document.
        func stray(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> (off: Double, angle: Double) {
            let q = (0...100).map { k -> CGPoint in
                let t = Double(k) / 100, p = place(a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
                return m.place(.init((p.x - m.frame.minX) / m.frame.width, (p.y - m.frame.minY) / m.frame.height))
            }
            let d = CGPoint(x: q[100].x - q[0].x, y: q[100].y - q[0].y), n = hypot(d.x, d.y)
            return (q.map { abs(($0.x - q[0].x) * d.y - ($0.y - q[0].y) * d.x) / n }.max()!, atan2(d.y, d.x) * 180 / .pi)
        }
        /// A drag between two of the room's points, where the window shows them now.
        func drag(_ a: (Double, Double, Double), _ b: (Double, Double, Double), shift: Bool = false) async {
            func at(_ p: (Double, Double, Double)) -> CGPoint { let q = place(p.0, p.1, p.2); return m.place(.init((q.x - m.frame.minX) / m.frame.width, (q.y - m.frame.minY) / m.frame.height)) }
            let p = at(a), q = at(b)
            m.down(p)
            for i in 1...8 { let t = CGFloat(i) / 8; m.dragged(CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t), shift: shift) }
            m.up(shift: shift)
            await settle()
        }
        let top = ((-X, -Y, Z), (X, -Y, Z)), bottom = ((-X, Y, Z), (X, Y, Z)), // the uprights stop short of the corners, where a drag would pick up an end of the lines already there
            left = ((-X, -0.85 * Y, Z), (-X, 0.85 * Y, Z)), right = ((X, -0.85 * Y, Z), (X, 0.85 * Y, Z))
        let was = stray(top.0, top.1).off
        check("the wall's top edge is bent before (\(String(format: "%.1f", was)) px)", was > 10)
        await drag(top.0, top.1)
        check("a line drawn along it makes it straight (\(String(format: "%.3f", stray(top.0, top.1).off)) px)", stray(top.0, top.1).off < 0.25 && m.geometry.lines.count == 1)
        check("it's in hand, and unconstrained", m.selected == m.geometry.lines.first?.id && m.geometry.lines.first?.orientation == .free)
        await drag(bottom.0, bottom.1, shift: true)
        check("⇧ makes it level too", m.geometry.lines.last?.orientation == .horizontal && abs(stray(bottom.0, bottom.1).angle) < 0.02)
        await drag(left.0, left.1, shift: true)
        await drag(right.0, right.1, shift: true)
        check("⇧ along a wall's corner makes it upright", m.geometry.lines.suffix(2).allSatisfy { $0.orientation == .vertical } && abs(stray(left.0, left.1).angle - 90) < 0.02 && abs(stray(right.0, right.1).angle - 90) < 0.02)
        check("four constraints", m.geometry.lines.count == 4)
        guard m.geometry.lines.count == 4 else { return }
        for (n, e) in [("top", top), ("bottom", bottom), ("left", left), ("right", right)] { check("\(n) edge within a quarter of a pixel (\(String(format: "%.3f", stray(e.0, e.1).off)))", stray(e.0, e.1).off < 0.25) }
        m.hover = m.place(m.geometry.lines[2].a)
        try? await Task.sleep(for: .milliseconds(200))
        w.snapshot(to: dir.appendingPathComponent("3-window-constraints.png"))

        // editing
        let id = m.geometry.lines[0].id
        m.setOrientation(id, .horizontal); await settle()
        check("a constraint can be made level afterwards", abs(stray(top.0, top.1).angle) < 0.02)
        let before = m.geometry
        m.selected = id
        m.down(m.place(m.geometry.lines[0].b)); let to = place(1.5, -Y, Z)
        m.dragged(m.place(.init(to.x / m.frame.width, to.y / m.frame.height))); m.up(); await settle()
        check("dragging an end moves it", m.geometry.lines[0].b != before.lines[0].b && m.geometry.lines[0].a == before.lines[0].a)
        await press("cmd+z"); await settle()
        check("⌘Z puts it back", m.geometry == before)
        await press("shift+cmd+z"); await settle()
        check("⇧⌘Z does it again", m.geometry != before)
        await press("cmd+z"); await settle()
        m.selected = id
        let turn = m.turners(m.geometry.lines[0])[0], mid = m.middle(m.geometry.lines[0])
        m.down(turn)
        let r = hypot(turn.x - mid.x, turn.y - mid.y), t = 100 * Double.pi / 180
        m.dragged(CGPoint(x: mid.x + cos(t) * r, y: mid.y + sin(t) * r)); m.up(); await settle()
        check("a round handle turns it to an angle", { if case .fixed(let a) = m.geometry.lines[0].orientation { return abs(a - 10) < 0.2 }; return false }() && abs(stray(top.0, top.1).angle - 10) < 0.2)
        await press("cmd+z"); await settle()
        m.selected = id
        let middle = m.middle(m.geometry.lines[0])
        m.down(middle); m.dragged(CGPoint(x: middle.x, y: middle.y + 12)); m.up(); await settle()
        check("dragging its middle bends the curve it follows", abs(m.geometry.lines[0].bend) > 0.005)
        await press("cmd+z"); await settle()
        m.down(m.middle(m.geometry.lines[3]), option: true); m.up(); await settle()
        check("⌥-click deletes a constraint", m.geometry.lines.count == 3)
        await press("cmd+z"); await settle()
        m.selected = m.geometry.lines[3].id
        await press("delete"); await settle()
        check("so does Delete", m.geometry.lines.count == 3 && m.selected == nil)
        await press("cmd+z"); await settle()
        check("four again", m.geometry == before)

        // the polygon, on a door
        await press("y")
        check("Y is the Polygon Constraint tool", m.tool == .polygon)
        let door = [(X, -0.7, 2.15), (X, -0.7, 1.25), (X, Y, 1.25), (X, Y, 2.15)].map { place($0.0, $0.1, $0.2) }.map { WideAngle.Point($0.x / Double(W), $0.y / Double(H)) }
        for p in door.prefix(2) { m.down(m.place(p)); m.up() }
        await press("delete")
        check("Backspace takes the last corner back", m.corners.count == 1)
        for p in door.dropFirst() { m.down(m.place(p)); m.up() }
        w.snapshot(to: dir.appendingPathComponent("4-window-polygon.png"))
        m.down(m.place(door[0])); m.up(); await settle()
        check("clicking the first corner closes it", m.geometry.polygons.count == 1 && m.corners.isEmpty && m.result?.polygonValid == [true])
        check("the door's sides are straight", stray((X, -0.7, 1.25), (X, Y, 1.25)).off < 0.5 && stray((X, -0.7, 2.15), (X, -0.7, 1.25)).off < 0.5)

        // the view, and the picture moved
        await press("m")
        let g = m.geometry
        m.down(CGPoint(x: 700, y: 500)); m.dragged(CGPoint(x: 730, y: 480)); m.up(); await settle()
        check("M moves the picture", abs(m.geometry.moveX - 30.0 / Double(W)) < 1e-9 && abs(m.geometry.moveY + 20.0 / Double(H)) < 1e-9)
        await press("cmd+z"); await settle()
        check("undone", m.geometry == g)
        await press("e"); await press("p")
        check("E shows the mesh, P hides the preview", m.showMesh && !m.preview)
        await press("p")
        m.keep(); m.filter["scale"] = 115; await settle()
        try? await Task.sleep(for: .milliseconds(150))
        w.snapshot(to: dir.appendingPathComponent("5-window-mesh.png"))
        await press("e"); await press("c")
        m.altDown = true; w.cancel(); m.altDown = false; await settle()
        check("⌥ Cancel resets without closing", WideAngleWorkspace.isOpen && m.geometry.isEmpty)
        await press("cmd+z"); await settle()

        // OK, and again from the filter's row
        let final = m.filter
        w.commit()
        check("OK closes it and puts one filter on the layer", !WideAngleWorkspace.isOpen && doc.document.layer(layer.id)?.filters.map(\.kind) == [.adaptiveWideAngle])
        check("one History step", doc.historyLabels.last == "Adaptive Wide Angle")
        save(doc, dir.appendingPathComponent("6-result.png"))
        SmartFilterDialog.edit(layer: layer.id, index: 0, in: doc)
        for _ in 0..<600 where WideAngleWorkspace.current?.model.settled != true { try? await Task.sleep(for: .milliseconds(50)) }
        if let w = WideAngleWorkspace.current {
            check("its row opens the window with its constraints", w.model.filter.wideAngle == final.wideAngle && w.model.filter.values == final.values)
            w.commit()
            check("OK with nothing changed makes no step", doc.historyLabels.last == "Adaptive Wide Angle")
        } else { check("its row opens the window with its constraints", false) }
        await press("cmd+z")
        check("⌘Z in the document takes the filter off", doc.document.layer(layer.id)?.filters.isEmpty == true)
    }

    private static func save(_ doc: DocumentModel, _ url: URL) {
        guard let cg = doc.renderer.cgImage(doc.renderer.render(doc.document, scale: 1), colorSpace: doc.document.canvas.colorSpace) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }
}
