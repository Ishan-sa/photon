import AppKit
import Foundation
import PhotonCore

/// More harness flags for Liquify (owner: Liquify agent), applied after the strokes, with Liquify open:
///
///   --ps-liquify-face "face=1,eye-size=30,smile=40,eye-size-left=10,link-eye-tilt=off"   Face-Aware sliders
///   --ps-liquify-face-reset one|all
///   --ps-liquify-face-drag "slider[:left|right]:dx,dy"   the Face tool drags that slider's handle (document px)
///   --ps-liquify-face-hover "eye|nose|mouth|face[:left|right]"   the Face tool hovering a feature (handles shown)
///   --ps-liquify-mask-from "op:source"   op replace|add|subtract|intersect|invert, source selection|transparency|layer-mask
///   --ps-liquify-save-mesh path   --ps-liquify-load-mesh path   --ps-liquify-load-last
///   --ps-liquify-revert <pct>     Reconstruct… with that Amount, OK
///   --ps-liquify-reset            ⌥ Cancel (Reset)
///   --ps-liquify-alt              hold ⌥ (the footer's Cancel reads Reset)
///   --ps-liquify-options "guides,noface,meshcolor=red,maskcolor=green,backdrop=blend|infront|behind,use=<layer>,stylus,size=<px>"
///   --ps-liquify-sections "mesh,mask,view,reconstruct"   which Properties sections are open (brush, face, face.eyes…)
///   --ps-liquify-suite            self-checks (PASS/FAIL lines): keys, Face tool, sliders, mesh files, mask, revert, reset, speed
extension PSHarness {
    static func liquifyOptions(_ a: [String], _ w: LiquifyWorkspace) async {
        let m = w.model
        if a.contains(where: { $0.hasPrefix("--ps-liquify-face") }) || a.contains("--ps-liquify-suite") {
            for _ in 0..<150 where !m.facesSearched { try? await Task.sleep(for: .milliseconds(100)) }
            print("ps-liquify faces:", m.faceCount, m.mesh.faces.map { "box \(Int($0.landmarks.box.minX)),\(Int($0.landmarks.box.minY)) \(Int($0.landmarks.box.width))×\(Int($0.landmarks.box.height))" })
        }
        if let spec = value(a, "--ps-liquify-sections") {
            m.openSections = Set(spec.split(separator: ",").map(String.init))
        }
        if let spec = value(a, "--ps-liquify-options") {
            for o in spec.split(separator: ",").map(String.init) {
                let kv = o.split(separator: "=", maxSplits: 1).map(String.init)
                switch kv[0] {
                case "guides": m.showGuides = true
                case "noface": m.showFaceOverlay = false
                case "meshcolor": if kv.count == 2, let c = LiquifyOverlayColor(rawValue: kv[1]) { m.meshColor = c }
                case "maskcolor": if kv.count == 2, let c = LiquifyOverlayColor(rawValue: kv[1]) { m.maskColor = c }
                case "backdrop":
                    m.showBackdrop = true
                    if kv.count == 2 { m.backdropMode = LiquifyBackdropMode.allCases.first { $0.rawValue.lowercased() == kv[1].lowercased() } ?? .behind }
                case "use":
                    if kv.count == 2 { m.backdropLayer = m.backdropChoices.first { $0.name == kv[1] }?.id }
                    try? await Task.sleep(for: .milliseconds(600))
                case "stylus": m.brush.stylusPressure = true
                case "size": if kv.count == 2, let v = Double(kv[1]) { m.brush.size = v }
                default: print("ps-liquify-options: unknown", o)
                }
            }
        }
        if let spec = value(a, "--ps-liquify-face") {
            var face = 0
            for kv in spec.split(separator: ",").map(String.init) {
                let p = kv.split(separator: "=").map(String.init)
                guard p.count == 2 else { continue }
                if p[0] == "face" { face = max(0, (Int(p[1]) ?? 1) - 1); m.selectedFace = face; continue }
                if p[0].hasPrefix("link-"), let s = LiquifyFaceSlider.named(String(p[0].dropFirst(5))) {
                    m.setFaceLinked(s, p[1] == "on"); continue
                }
                var name = p[0], eye: LiquifyEye?
                if name.hasSuffix("-left") { name = String(name.dropLast(5)); eye = .left }
                if name.hasSuffix("-right") { name = String(name.dropLast(6)); eye = .right }
                guard let s = LiquifyFaceSlider.named(name), let v = Double(p[1]) else { print("ps-liquify-face: unknown", kv); continue }
                m.setFaceValue(s, v, eye: eye, face: face, undo: true)
            }
            print("ps-liquify face settings:", m.mesh.faces.indices.map { "#\($0 + 1): \(m.mesh.faces[$0].settings.summary)" })
        }
        switch value(a, "--ps-liquify-face-reset") {
        case "one"?: m.resetFace()
        case "all"?: m.resetAllFaces()
        default: break
        }
        if let spec = value(a, "--ps-liquify-mask-from") {
            let p = spec.split(separator: ":").map(String.init)
            if p.count == 2, let op = LiquifyMaskOp.named(p[0]), let src = LiquifyMaskSource.named(p[1]) {
                m.applyMask(op, from: src)
                print("ps-liquify mask-from:", op.label, src.label, "frozen:", m.mesh.hasFreeze)
            } else { print("ps-liquify-mask-from: op:source") }
        }
        if let p = value(a, "--ps-liquify-save-mesh") {
            do { try m.saveMesh(to: URL(fileURLWithPath: p)); print("ps-liquify saved mesh:", p) } catch { print("ps-liquify save-mesh failed:", error) }
        }
        if let p = value(a, "--ps-liquify-load-mesh") {
            do { try m.loadMesh(from: URL(fileURLWithPath: p)); print("ps-liquify loaded mesh:", m.mesh.summary) } catch { print("ps-liquify load-mesh failed:", error) }
        }
        if a.contains("--ps-liquify-load-last") { m.loadLastMesh(); print("ps-liquify load last mesh:", m.mesh.summary) }
        if let r = value(a, "--ps-liquify-revert").flatMap(Double.init) {
            m.beginRevertReconstruction()
            m.reconstructAmount = r
            m.previewRevert()
            m.commitRevert()
        }
        if a.contains("--ps-liquify-reset") { m.altDown = true; w.cancel(); m.altDown = false }
        if a.contains("--ps-liquify-alt") { m.altDown = true }
        if a.contains("--ps-liquify-suite") { await liquifySuite(w) }
    }

    /// After the zoom: the Face tool on a feature (hovered, or dragging one of its handles).
    static func liquifyFaceHover(_ a: [String], _ w: LiquifyWorkspace) async {
        let m = w.model
        for spec in values(a, "--ps-liquify-face-drag") {
            let p = spec.split(separator: ":").map(String.init)
            guard p.count >= 2, let s = LiquifyFaceSlider.named(p[0]) else { print("ps-liquify-face-drag: slider[:eye]:dx,dy"); continue }
            let eye = p.count == 3 ? LiquifyEye(rawValue: p[1]) : nil
            let d = p.last!.split(separator: ",").compactMap { Double($0) }
            guard d.count == 2 else { continue }
            m.tool = .face
            guard let h = handle(m, s, eye: eye) else { print("ps-liquify-face-drag: no", s.label, "handle"); continue }
            let before = m.faceValue(s, eye: eye ?? .left)
            _ = m.faceDragBegan(at: h.point)
            let steps = 8
            for i in 1...steps {
                m.faceDragged(to: CGPoint(x: h.point.x + d[0] * Double(i) / Double(steps), y: h.point.y + d[1] * Double(i) / Double(steps)))
            }
            m.faceDragEnded()
            m.hover = CGPoint(x: h.point.x + d[0], y: h.point.y + d[1])
            m.faceHovered(at: m.hover)
            print("ps-liquify face drag:", s.label, eye?.rawValue ?? "", "\(Int(before)) → \(Int(m.faceValue(s, eye: eye ?? .left)))")
        }
        if let spec = value(a, "--ps-liquify-face-hover") {
            m.tool = .face
            let p = spec.split(separator: ":").map(String.init)
            let eye = p.count > 1 ? LiquifyEye(rawValue: p[1]) ?? .left : .left
            if let g = m.shownGeometry(m.selectedFace) {
                let at: CGPoint
                switch p[0] {
                case "eye": at = g.eye(eye).centre
                case "nose": at = g.noseCentre
                case "mouth": at = g.mouthCentre
                default: at = CGPoint(x: (g.cheek.0.x + g.foreheadCentre.x) / 2, y: (g.cheek.0.y + g.foreheadCentre.y) / 2)
                }
                m.hover = at
                m.faceHovered(at: at)
                // then onto its first handle, so the label and the cursor show
                if let h = m.faceHover?.handles.first { m.hover = h.point; m.faceHovered(at: h.point) }
            }
            print("ps-liquify face hover:", spec, "handles:", m.faceHover?.handles.map(\.label) ?? [], "active:",
                  m.faceHover?.active.map { m.faceHover!.handles[$0].label } ?? "-", "cursor:", PSCursors.describe(LiquifyCursors.cursor(m)))
        }
    }

    /// The handle of `s` (for `eye`) on the selected face.
    @MainActor static func handle(_ m: LiquifyModel, _ s: LiquifyFaceSlider, eye: LiquifyEye?) -> LiquifyFaceHandle? {
        guard let g = m.shownGeometry(m.selectedFace) else { return nil }
        let at: CGPoint
        switch s.group {
        case .eyes: at = g.eye(eye ?? .left).centre
        case .nose: at = g.noseCentre
        case .mouth: at = g.mouthCentre
        case .faceShape: at = CGPoint(x: (g.cheek.0.x + g.foreheadCentre.x) / 2, y: (g.cheek.0.y + g.foreheadCentre.y) / 2)
        }
        let hs = m.faceFeature(at: at)?.handles ?? []
        return hs.first { $0.slider == s && (eye == nil || $0.eye == nil || $0.eye == eye) }
    }

    // MARK: Suite

    @MainActor private static func keyEvent(_ ch: String, mods: NSEvent.ModifierFlags = [], in w: NSWindow) -> NSEvent? {
        let code = LRKeyCode.names.first { $0.value.lowercased() == ch }?.key ?? 0
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                isARepeat: false, keyCode: code)
    }

    static func liquifySuite(_ w: LiquifyWorkspace) async {
        let m = w.model
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { pass += 1 } else { fail += 1 }
            print(ok ? "PASS" : "FAIL", "liquify:", name, detail.isEmpty ? "" : "— \(detail)")
        }
        func settle() async { for _ in 0..<200 where !m.settled { try? await Task.sleep(for: .milliseconds(10)) } }
        let start = m.mesh

        // tool keys: W R E C S B O F D A H Z
        for t in LiquifyTool.allCases {
            if let e = keyEvent(String(t.key), in: w.panel) { _ = w.handleKey(e) }
            check("key \(String(t.key).uppercased()) → \(t.label)", m.tool == t)
        }
        // brush keys and the ⌃⌥ drag
        m.tool = .forwardWarp
        m.brush.size = 100
        if let e = keyEvent("]", in: w.panel) { _ = w.handleKey(e) }
        check("] grows the brush", m.brush.size > 100, "\(Int(m.brush.size))")
        if let e = keyEvent("[", in: w.panel) { _ = w.handleKey(e) }
        check("[ shrinks it", abs(m.brush.size - 100) <= 1, "\(Int(m.brush.size))")
        m.brush.pressure = 50
        m.resizeBrush(from: (100, 50), dx: 40, dy: 20)
        check("⌃⌥-drag right grows Size, down raises Pressure", m.brush.size > 100 && m.brush.pressure > 50, "\(Int(m.brush.size)) px, \(Int(m.brush.pressure))")
        m.brush.size = 100; m.brush.pressure = 100
        var b = m.brush
        b.stylusPressure = true
        check("Stylus Pressure scales Pressure by the pen", b.withPen(0.5).pressure == 50 && m.brush.withPen(0.5).pressure == 100)

        // a stroke, undo / redo with ⌘Z, ⇧⌘Z and ⌥⌘Z
        m.tool = .forwardWarp
        let c = CGPoint(x: m.meshRect.midX, y: m.meshRect.maxY - m.meshRect.height * 0.1)
        let t0 = Date()
        m.stroke([c, CGPoint(x: c.x + 40, y: c.y)])
        await settle()
        let strokeMS = Date().timeIntervalSince(t0) * 1000
        check("a stroke distorts", !m.mesh.isIdentity, String(format: "stroke + preview %.0f ms", strokeMS))
        if let e = keyEvent("z", mods: .command, in: w.panel) { _ = w.handleKey(e) }
        check("⌘Z undoes it", m.mesh == start)
        if let e = keyEvent("z", mods: [.command, .shift], in: w.panel) { _ = w.handleKey(e) }
        check("⇧⌘Z redoes it", !m.mesh.isIdentity)
        if let e = keyEvent("z", mods: [.command, .option], in: w.panel) { _ = w.handleKey(e) }
        check("⌥⌘Z steps back", m.mesh == start)

        // Face-Aware Liquify
        if m.faceCount > 0, let g0 = m.shownGeometry(0) {
            m.selectedFace = 0
            m.setFaceValue(.eyeSize, 60, undo: true)
            await settle()
            check("Eye Size moves both linked eyes", m.faceValue(.eyeSize, eye: .left) == 60 && m.faceValue(.eyeSize, eye: .right) == 60)
            let g1 = m.shownGeometry(0)!
            check("…and the eyes grow on the canvas", g1.leftEye.halfWidth > g0.leftEye.halfWidth * 1.05 && g1.rightEye.halfWidth > g0.rightEye.halfWidth * 1.05,
                  String(format: "%.1f → %.1f px", g0.leftEye.halfWidth, g1.leftEye.halfWidth))
            m.setFaceLinked(.eyeSize, false)
            m.setFaceValue(.eyeSize, 10, eye: .right)
            check("unlinked, the right eye changes alone", m.faceValue(.eyeSize, eye: .left) == 60 && m.faceValue(.eyeSize, eye: .right) == 10)
            m.setFaceLinked(.eyeSize, true)
            m.setFaceValue(.smile, 50, undo: true)
            let g2 = m.shownGeometry(0)!
            check("Smile lifts the mouth corners", g2.mouthLeft.y < g0.mouthLeft.y - 0.5 && g2.mouthRight.y < g0.mouthRight.y - 0.5,
                  String(format: "left %.1f → %.1f", g0.mouthLeft.y, g2.mouthLeft.y))
            m.resetFace()
            check("Reset puts the face back", !m.mesh.hasFaceEdits)
            // the Face tool: hover the eye, drag its Eye Size handle outward
            m.tool = .face
            if let h = handle(m, .eyeSize, eye: .left) {
                m.hover = h.point
                m.faceHovered(at: h.point)
                check("hovering a handle shows the double-arrow cursor", PSCursors.describe(LiquifyCursors.cursor(m)).contains("scale"),
                      PSCursors.describe(LiquifyCursors.cursor(m)))
                _ = m.faceDragBegan(at: h.point)
                m.faceDragged(to: CGPoint(x: h.point.x + h.axis.dx * h.unit * 0.5, y: h.point.y + h.axis.dy * h.unit * 0.5))
                m.faceDragEnded()
                check("dragging Eye Size's handle out raises it by 50", abs(m.faceValue(.eyeSize, eye: .left) - 50) <= 1, "\(Int(m.faceValue(.eyeSize)))")
            } else { check("the eye has an Eye Size handle", false) }
            m.faceHovered(at: CGPoint(x: m.meshRect.minX + 2, y: m.meshRect.minY + 2))
            check("away from a face the cursor is the arrow", LiquifyCursors.cursor(m) === NSCursor.arrow)
            // speed: slider steps with the preview catching up
            var fieldMS = 0.0
            let t1 = Date()
            for v in stride(from: 0.0, through: 100, by: 10) {
                let t = Date()
                m.setFaceValue(.faceWidth, v)
                fieldMS += Date().timeIntervalSince(t) * 1000
                await settle()
            }
            let ms = Date().timeIntervalSince(t1) * 1000 / 11
            check("a Face-Aware slider step renders quickly", ms < 400,
                  String(format: "%.0f ms a step (%.0f ms the face warp, the rest the preview)", ms, fieldMS / 11))
            m.resetAllFaces()
        } else {
            print("SKIP liquify: Face-Aware checks (no face in this layer)")
        }

        // Load Mesh Options
        m.tool = .forwardWarp
        m.stroke([c, CGPoint(x: c.x + 30, y: c.y - 10)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("liquify-suite-\(UUID().uuidString).photonmesh")
        do {
            try m.saveMesh(to: url)
            let saved = m.mesh.maxOffset
            m.restoreAll()
            try m.loadMesh(from: url)
            check("Save Mesh… / Load Mesh… round trip", abs(m.mesh.maxOffset - saved) < 0.05, String(format: "%.2f px", m.mesh.maxOffset))
        } catch { check("Save / Load Mesh", false, "\(error)") }
        try? FileManager.default.removeItem(at: url)

        // Mask Options
        m.maskNone()
        m.applyMask(.replace, from: .transparency)
        check("Replace Selection ▸ Transparency freezes the layer's pixels", m.mesh.hasFreeze)
        m.applyMask(.invert, from: .transparency)
        check("Invert Selection ▸ Transparency thaws them again", m.mesh.freeze.allSatisfy { $0 < 8 }, "max \(m.mesh.freeze.max() ?? 0)")
        check("Layer Mask is offered only with a layer mask", m.maskSourceAvailable(.layerMask) == (m.doc.document.layer(m.layerID)?.mask != nil))

        // Revert Reconstruction
        let full = m.mesh.maxOffset
        m.beginRevertReconstruction()
        m.reconstructAmount = 50
        m.previewRevert()
        check("Revert Reconstruction 50% previews half", abs(m.mesh.maxOffset - full / 2) < 0.05, String(format: "%.2f of %.2f", m.mesh.maxOffset, full))
        m.cancelRevert()
        check("…Cancel keeps the distortion", abs(m.mesh.maxOffset - full) < 0.001)

        // ⌥ Cancel = Reset
        m.altDown = true
        w.cancel()
        m.altDown = false
        check("⌥ Cancel resets without closing", LiquifyWorkspace.isOpen && m.mesh == m.initialMesh)
        await settle()
        print("ps-liquify-suite:", pass, "passed,", fail, "failed")
    }
}
