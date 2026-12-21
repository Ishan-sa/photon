import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Harness flags for Puppet Warp, Split Warp, custom shapes, linked layers and
// Layer ▸ Rasterize (run hidden: PHOTON_WINDOW_SCREEN=LG … --harness … --quit).
//
//   --t3-select A,B            select layers by name (the last is active)
//   --t3-link                  the chain button on the selection · --t3-select-linked · --t3-link-off <name> (⇧-click)
//   --t3-move dx,dy            Move-tool drag of the selection (linked layers follow)
//   --t3-active <name>        then select just that layer (after the moves)
//   --t3-rasterize <kind>      Layer ▸ Rasterize ▸ kind (type, shape, fillContent, vectorMask, smartObject, layerStyle, layer, allLayers)
//   (more in the sections below)

extension PSHarness {
    static func track3(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active else { return }
        if let v = value(a, "--t3-select") {
            let names = v.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let ids = names.compactMap { n in doc.document.allLayers.first { $0.name == n }?.id }
            doc.select(ids)
            print("t3-select:", doc.selectedLayers.map(\.name))
        }
        if a.contains("--t3-link") {
            doc.toggleLinkLayers()
            print("t3-link:", doc.document.linkGroups.map { $0.compactMap { doc.document.layer($0)?.name } }, "history:", doc.historyLabels)
        }
        if let n = value(a, "--t3-link-off"), let l = doc.document.allLayers.first(where: { $0.name == n }) {
            doc.toggleLinkEnabled(l.id)
            print("t3-link-off:", n, doc.document.layer(l.id)?.linkDisabled ?? false)
        }
        if a.contains("--t3-select-linked") {
            doc.selectLinkedLayers()
            print("t3-select-linked:", doc.selectedLayers.map(\.name))
        }
        if let v = value(a, "--t3-move") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count == 2, let b = doc.transformBoxForSelection() {
                func ev(_ p: CGPoint) -> CanvasEvent { CanvasEvent(point: p, viewPoint: .zero, modifiers: []) }
                let c = b.center
                let was = session.autoSelect
                session.autoSelect = false
                MoveToolHandler.shared.down(ev(c), doc: doc, session: session)
                MoveToolHandler.shared.drag(ev(CGPoint(x: c.x + n[0], y: c.y + n[1])), doc: doc, session: session)
                MoveToolHandler.shared.up(ev(CGPoint(x: c.x + n[0], y: c.y + n[1])), doc: doc, session: session)
                session.autoSelect = was
                print("t3-move:", doc.document.allLayers.compactMap { l in l.content.transform.map { "\(l.name)@\(Int($0.x)),\(Int($0.y))" } })
            }
        }
        if let n = value(a, "--t3-active"), let l = doc.document.allLayers.first(where: { $0.name == n }) { doc.select([l.id]) }
        if let k = value(a, "--t3-rasterize") {
            if let kind = LayerRasterize.Kind.named(k) {
                doc.rasterize(kind)
                print("t3-rasterize:", kind.label, doc.activeLayer.map { "\($0.name) \($0.kindLabel) styles=\($0.styles.count)" } ?? "-",
                      "history:", doc.historyLabels.suffix(2))
            } else { print("t3-rasterize: unknown kind", k) }
        }
        await track3Shapes(a, session: session)
        await track3Warps(a, session: session)
    }
}

// MARK: - Shapes

extension PSHarness {
    /// --t3-tool triangle|customShape · --t3-shape-pick <name or id> · --t3-shape-sizing unconstrained|definedProportions|definedSize
    /// --t3-triangle-radius r · --t3-shape-drag x1,y1,x2,y2[:shift|opt] (the shape tool's handler, canvas px; repeatable)
    /// --t3-define-shape <name> (Edit ▸ Define Custom Shape… from the active layer / current path; the
    /// harness keeps defined shapes in a temporary folder, never the user's presets)
    static func track3Shapes(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active, a.contains(where: { $0.hasPrefix("--t3-") }) else { return }
        CustomShapeLibrary.shared = CustomShapeLibrary(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("photon-harness-shapes-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true))
        let st = CustomShapeSettings.shared
        if let t = value(a, "--t3-tool").flatMap(PSTool.init(rawValue:)) { session.tool = t }
        if let v = value(a, "--t3-shape-sizing").flatMap(CustomShapeSizing.init(rawValue:)) { st.sizing = v }
        if let v = value(a, "--t3-triangle-radius").flatMap(Double.init) { st.triangleCorner = v }
        if let n = value(a, "--t3-define-shape") {
            if let p = doc.definableShapePath, let s = DefineCustomShapeDialog.define(name: n, path: p) {
                print("t3-define-shape:", s.name, s.id, "size:", Int(s.size.width), Int(s.size.height))
            } else { print("t3-define-shape: nothing to define") }
        }
        if let k = value(a, "--t3-shape-pick") {
            if let s = CustomShapeLibrary.shared.find(k) { st.shapeID = s.id }
            print("t3-shape-pick:", st.shape.name)
        }
        let drags = values(a, "--t3-shape-drag")
        if !drags.isEmpty {
            for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
            ShapeToolOptionsBar.install()
        }
        for v in drags {
            let spec = v.split(separator: ":").map(String.init)
            let n = spec[0].split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { continue }
            if !session.tool.isShapeTool { session.tool = .customShape }
            let mods: NSEvent.ModifierFlags = switch spec.count > 1 ? spec[1] : "" { case "shift": .shift; case "opt": .option; default: [] }
            let h = ShapeToolHandler.shared, m = doc.mapping
            func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: m.toView(CGPoint(x: x, y: y)), modifiers: mods) }
            h.down(ev(n[0], n[1]), doc: doc, session: session)
            for t in stride(from: 0.1, through: 1.0, by: 0.1) { h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session) }
            h.up(ev(n[2], n[3]), doc: doc, session: session)
            if let l = doc.activeLayer, case .shape(let s) = l.content {
                let b = ShapeGeometry.canvasPath(s).bounds
                print("t3-shape-drag:", session.tool.rawValue, l.name, "live:", s.live.map(ShapeGeometry.label) ?? "none",
                      "bounds:", Int(b.minX), Int(b.minY), Int(b.width), Int(b.height))
            }
        }
    }
}

// MARK: - Split Warp and Puppet Warp

extension PSHarness {
    /// In the order given (canvas px):
    ///   --t3-split crosswise|vertical|horizontal:x,y   split the warp there (enters Warp)
    ///   --t3-warp-grid NxM | default · --t3-remove-split x,y · --t3-warp-alt-click x,y
    ///   --t3-warp-drag x1,y1,x2,y2   a drag in Warp mode (a point, or the surface)
    ///   (the warp commits at the end unless --ps-tx-keep)
    ///   --t3-puppet   Edit ▸ Puppet Warp on the active layer
    ///   --t3-puppet-mode rigid|normal|distort · --t3-puppet-density fewer|normal|more · --t3-puppet-expansion px
    ///   --t3-pin x,y   click: add a pin · --t3-pin-drag x1,y1,x2,y2   drag (a pin, or a new one)
    ///   --t3-pin-alt-click x,y (deletes a pin) · --t3-pin-rotate x,y,deg (⌥-drag near the pin at x,y)
    ///   --t3-pin-depth up|down · --t3-pin-fixed deg|auto · --t3-pin-remove-all
    ///   --t3-puppet-key return|esc|delete|h   (commits at the end unless --t3-puppet-keep)
    ///   --t3-puppet-mesh-png out.png   the canvas with the (deformed) mesh, its outline and the pins drawn
    ///                                  over it, written before the commit (Show Mesh as a file)
    static func track3Warps(_ a: [String], session: DocumentSession) async {
        guard let doc = session.active, a.contains(where: { $0.hasPrefix("--t3-split") || $0.hasPrefix("--t3-warp") || $0.hasPrefix("--t3-remove-split") || $0.hasPrefix("--t3-puppet") || $0.hasPrefix("--t3-pin") }) else { return }
        for _ in 0..<40 where doc.viewSize.width == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        if doc.viewScale <= 0 { doc.viewScale = 0.5 }
        func nums(_ v: String) -> [Double] { v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        func ev(_ x: Double, _ y: Double, _ m: NSEvent.ModifierFlags = []) -> CanvasEvent {
            CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: doc.mapping.toView(CGPoint(x: x, y: y)), modifiers: m)
        }
        func key(_ code: UInt16, _ h: CanvasToolHandler) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) {
                _ = h.key(e, doc: doc, session: session)
            }
        }
        func dragWith(_ h: CanvasToolHandler, _ n: [Double], _ m: NSEvent.ModifierFlags = []) {
            h.down(ev(n[0], n[1], m), doc: doc, session: session)
            for i in 1...8 {
                let t = Double(i) / 8
                h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t, m), doc: doc, session: session)
            }
            h.up(ev(n[2], n[3], m), doc: doc, session: session)
        }
        var warped = false
        for (i, arg) in a.enumerated() where i + 1 < a.count {
            let v = a[i + 1]
            switch arg {
            case "--t3-split":
                let p = v.split(separator: ":").map(String.init)
                guard p.count == 2, let k = WarpSplitKind(rawValue: p[0]) else { continue }
                let n = nums(p[1]); guard n.count == 2 else { continue }
                doc.splitWarp(k, at: CGPoint(x: n[0], y: n[1])); warped = true
            case "--t3-warp-grid":
                if v == "default" { doc.setWarpGrid(columns: 1, rows: 1) } else {
                    let n = v.lowercased().split(separator: "x").compactMap { Int($0) }
                    if n.count == 2 { doc.setWarpGrid(columns: n[0], rows: n[1]) }
                }
                warped = true
            case "--t3-remove-split":
                let n = nums(v); if n.count == 2 { doc.removeWarpSplit(at: CGPoint(x: n[0], y: n[1])) }
            case "--t3-warp-alt-click":
                let n = nums(v); guard n.count == 2 else { continue }
                if doc.transformState.session?.mode != .warp { doc.beginWarp() }
                TransformToolHandler.shared.down(ev(n[0], n[1], .option), doc: doc, session: session)
                TransformToolHandler.shared.up(ev(n[0], n[1], .option), doc: doc, session: session)
                doc.applyTransformBox(); warped = true
            case "--t3-warp-drag":
                let n = nums(v); guard n.count == 4 else { continue }
                if doc.transformState.session?.mode != .warp { doc.beginWarp() }
                dragWith(TransformToolHandler.shared, n); warped = true
            case "--t3-puppet":
                break
            default:
                break
            }
        }
        if warped, let w = doc.transformState.session?.warp {
            print("t3-warp:", w.summary, "grid:", doc.warpGridLabel)
        }
        if warped, doc.transformState.session?.mode == .warp, !a.contains("--ps-tx-keep") {
            doc.commitTransform()
            print("t3-warp: committed", doc.activeLayer?.content.effectiveWarp?.summary ?? "none", "history:", doc.historyLabels.suffix(2))
        }
        // Puppet Warp
        guard a.contains("--t3-puppet") else { return }
        PuppetWarpWorkspace.begin(doc)
        guard let s = PuppetWarpWorkspace.session(doc) else { print("t3-puppet: can't start on", doc.activeLayer?.name ?? "-"); return }
        let h = PuppetToolHandler.shared
        for (i, arg) in a.enumerated() where i + 1 < a.count {
            let v = a[i + 1]
            switch arg {
            case "--t3-puppet-mode": if let m = PuppetMode(rawValue: v) { PuppetWarpWorkspace.change(doc) { $0.warp.mode = m } }
            case "--t3-puppet-density": if let d = PuppetDensity(rawValue: v) { PuppetWarpWorkspace.change(doc) { $0.warp.density = d } }
            case "--t3-puppet-expansion": if let x = Double(v) { PuppetWarpWorkspace.change(doc) { $0.warp.expansion = x } }
            case "--t3-pin":
                let n = nums(v); guard n.count == 2 else { continue }
                h.down(ev(n[0], n[1]), doc: doc, session: session); h.up(ev(n[0], n[1]), doc: doc, session: session)
            case "--t3-pin-drag":
                let n = nums(v); if n.count == 4 { dragWith(h, n) }
            case "--t3-pin-alt-click":
                let n = nums(v); guard n.count == 2 else { continue }
                h.down(ev(n[0], n[1], .option), doc: doc, session: session); h.up(ev(n[0], n[1], .option), doc: doc, session: session)
            case "--t3-pin-rotate":
                let n = nums(v); guard n.count == 3 else { continue }
                // ⌥-drag on a circle around the pin, 2.5 handle radii out, through `deg`
                let r = handleRadius(doc) * 2.5
                let a0 = 0.0, a1 = n[2] * .pi / 180
                let pts = (0...8).map { k -> CGPoint in
                    let t = a0 + (a1 - a0) * Double(k) / 8
                    return CGPoint(x: n[0] + r * cos(t), y: n[1] + r * sin(t))
                }
                h.down(ev(pts[0].x, pts[0].y, .option), doc: doc, session: session)
                for p in pts.dropFirst() { h.drag(ev(p.x, p.y, .option), doc: doc, session: session) }
                h.up(ev(pts.last!.x, pts.last!.y, .option), doc: doc, session: session)
            case "--t3-pin-depth": PuppetWarpWorkspace.pinDepth(doc, forward: v == "up")
            case "--t3-pin-fixed": PuppetWarpWorkspace.setRotate(doc, fixed: v == "auto" ? nil : Double(v))
            case "--t3-puppet-key":
                let codes: [String: UInt16] = ["return": 36, "esc": 53, "delete": 51, "h": 4]
                if let c = codes[v] { key(c, h) }
            default: break
            }
        }
        if a.contains("--t3-pin-remove-all") { PuppetWarpWorkspace.removeAllPins(doc) }
        print("t3-puppet:", s.warp.summary, "pins:", s.warp.pins.map { p in
            "\(Int(p.rest.x)),\(Int(p.rest.y))→\(Int(p.at.x)),\(Int(p.at.y))" + (p.depth != 0 ? " d\(p.depth)" : "") + (p.angle.map { " \(Int($0))°" } ?? "")
        }, "selected:", s.selected.count, "mesh:", s.warp.mesh.triangles.count, "triangles")
        let clock = ContinuousClock()
        let took = clock.measure { _ = PuppetMesh(s.warp) }
        let m = s.warp.mesh
        print("t3-puppet-mesh:", m.vertices.count, "vertices,", m.outlines.count, "outlines (\(m.holes) holes),", m.pieces, "pieces,",
              "spacing", Int(m.spacing.rounded()), "px, shape", "\(s.warp.shape.cols)x\(s.warp.shape.rows),", "built in", took)
        if let out = value(a, "--t3-puppet-mesh-png") { puppetMeshPNG(doc, s, to: URL(fileURLWithPath: out)) }
        if PuppetWarpWorkspace.isActive(doc), !a.contains("--t3-puppet-keep") { PuppetWarpWorkspace.commit(doc) }
        if let l = doc.activeLayer {
            print("t3-puppet: layer", l.name, l.kindLabel, "filters:", l.filters.map { $0.kind.label + " " + $0.summary }, "history:", doc.historyLabels.suffix(2))
        }
    }
}

extension PSHarness {
    /// The canvas as it shows now, with the mesh (white over black, as the overlay), the outline
    /// it was built from (cyan, where it lands) and the pins (yellow) drawn over it.
    static func puppetMeshPNG(_ doc: DocumentModel, _ s: PuppetWarpSession, to url: URL) {
        let img = doc.renderer.render(doc.document, scale: 1)
        let W = Int(doc.document.canvas.width), H = Int(doc.document.canvas.height)
        guard let base = doc.renderer.cgImage(img.composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: img.extent)),
                                              colorSpace: doc.document.canvas.colorSpace),
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { print("t3-puppet-mesh-png: can't draw"); return }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: W, height: H))
        // canvas px (y down) → the context (y up)
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        let m = s.warp.mesh, x = s.warp.isIdentity ? m.vertices : s.warp.solved()
        let line = max(1, CGFloat(max(W, H)) / 1500)
        let p = CGMutablePath()
        for t in m.triangles {
            p.move(to: s.toCanvas(x[t.0])); p.addLine(to: s.toCanvas(x[t.1])); p.addLine(to: s.toCanvas(x[t.2])); p.closeSubpath()
        }
        ctx.addPath(p); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.5)); ctx.setLineWidth(line * 2.2); ctx.strokePath()
        ctx.addPath(p); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.85)); ctx.setLineWidth(line); ctx.strokePath()
        if s.warp.isIdentity {
            for o in m.outlines {
                let q = CGMutablePath()
                q.addLines(between: o.map { s.toCanvas($0) }); q.closeSubpath()
                ctx.addPath(q); ctx.setStrokeColor(CGColor(red: 0, green: 0.9, blue: 1, alpha: 1)); ctx.setLineWidth(line * 2); ctx.strokePath()
            }
        }
        for pin in s.warp.pins {
            let c = s.toCanvas(pin.at), r = line * 7
            ctx.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(line)
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }
        guard let out = ctx.makeImage() else { return }
        do { try DocumentPackage.writePNG(out, to: url); print("t3-puppet-mesh-png:", url.path) } catch { print("t3-puppet-mesh-png:", error) }
    }
}
