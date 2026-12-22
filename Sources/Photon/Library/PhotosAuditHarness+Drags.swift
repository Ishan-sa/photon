import AppKit
import PhotonCore

/// Dragging a slider or painting on the photo: the photo follows every step while Develop's panels wait
/// (`LibraryModel.followLive`). These check nothing gets lost in between.
extension PhotosAuditSuite {
    func smoothDrags() async {
        m.open(folder("drags", ["a.jpg", "b.jpg", "c.jpg"]))
        m.goToDevelop()
        pick("a.jpg")
        await wait("the photo") { self.m.source != nil }
        await settle()
        let id = m.currentID!
        func steps() -> Int { m.history[id]?.undo.count ?? 0 }

        // the panels hear of a drag when it pauses, and at its end
        final class Told: @unchecked Sendable { var panels = 0, live = 0 }
        let told = Told()
        func watch() {
            withObservationTracking { _ = m.edit } onChange: { told.panels += 1 }
            withObservationTracking { m.followLive() } onChange: { told.live += 1 }
        }
        let titleBar = LRMouseHarness.window.map { $0.frame.height - ($0.contentView?.bounds.height ?? 0) } ?? 0
        let before = steps()
        m.beginChange(); PanelsWait.isOn = true
        for i in 1...20 { watch(); m.edit.light.exposure = Double(i) / 20 }
        check(told.panels == 0 && told.live == 20, "a drag's steps reach the photo, not the panels: \(told.live) and \(told.panels)")
        check(m.edit.light.exposure == 1 && m.settings(for: id).light.exposure == 1, "whoever reads the settings meanwhile gets the latest")
        watch()
        await settle(300)
        check(told.panels > 0, "the panels catch up when the pointer rests")
        told.panels = 0; watch()
        m.edit.light.exposure = 0.7
        PanelsWait.isOn = false; m.endChange()
        check(told.panels > 0 && steps() == before + 1, "and at the end, with one undo step (\(steps() - before))")
        m.undoLast()
        check(m.edit.light.exposure == 0, "⌘Z takes the whole drag back")

        // the same with the mouse, on a slider's value and with the brush on the photo
        // (a field's place counts from the window's top, the mouse's from below its title bar)
        if let r = ValueFieldChain.shared.frame("Contrast").map({ $0.offsetBy(dx: 0, dy: -titleBar) }) {
            let n = steps()
            await LRMouseHarness.drag(from: CGPoint(x: r.midX, y: r.midY), to: CGPoint(x: r.midX + 40, y: r.midY))
            check(m.edit.light.contrast == 40 && steps() == n + 1, "dragging Contrast's value: \(m.edit.light.contrast), \(steps() - n) step")
            check(!PanelsWait.isOn && !m.isChanging, "and the panels no longer wait")
        } else { check(false, "drags: Contrast isn't on screen") }
        if let v = MetalPreview.current?.view, let w = v.window, let h = w.contentView?.bounds.height {
            m.tool = .brush
            await settle(300)
            let f = v.convert(v.bounds, to: nil), n = steps(), layers = m.edit.layers.count
            let y = h - f.midY
            await LRMouseHarness.drag(from: CGPoint(x: f.midX - 80, y: y), to: CGPoint(x: f.midX + 80, y: y))
            var points = 0
            if let layer = m.edit.layers.last, case .stroke(let s)? = layer.mask?.items.last?.shape { points = s.points.count }
            check(m.edit.layers.count == layers + 1 && points > 5 && steps() == n + 1, "a brush stroke on the photo: \(points) points, \(steps() - n) step")
            check(!PanelsWait.isOn && !m.isChanging, "and the panels no longer wait after it")
            m.tool = .hand
        } else { check(false, "drags: no photo on screen") }

        // the last step is what's saved, and what Auto Sync gives the others
        m.select(id); m.selection = Set(m.items.map(\.id))
        m.autoSync = true
        await settle(300)
        m.beginChange(); PanelsWait.isOn = true
        for i in 1...10 { m.edit.light.shadows = Double(i) * 3 }
        PanelsWait.isOn = false; m.endChange()
        m.autoSync = false
        let all = m.items.map { Int(m.settings(for: $0.id).light.shadows) }
        check(all == [30, 30, 30], "Auto Sync gives the others where the drag ended: \(all)")
        m.flushSaves()
        let kept = try? Sidecar.load(for: id)
        check(kept?.light.shadows == 30 && kept?.light.contrast == m.edit.light.contrast, "and it's saved")

        // another photo picked in the middle of a drag: the drag stays with the first
        m.selection = [id]
        m.beginChange(); PanelsWait.isOn = true
        m.edit.light.blacks = -20
        pick("b.jpg")
        check(m.edit.light.blacks == 0 && m.settings(for: id).light.blacks == -20, "a photo picked mid-drag shows its own settings")
        PanelsWait.isOn = false; m.endChange()
        check(m.settings(for: item("b.jpg")!.id).light.blacks == 0, "and keeps them")
    }
}
