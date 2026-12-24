import AppKit
import PhotonCore
import SwiftUI

/// `--ps-focus-suite`: Select ▸ Focus Area through its dialog's model on a drawn scene (sharp checks
/// in a circle, soft shapes round it). Prints PASS or FAIL per check.
/// `--ps-focus-png <file> [--ps-focus-view <view>]`: the dialog on the open document, drawn off screen.
enum FocusAreaHarness {
    /// 900 × 600: the circle is at 450, 300 with a radius of 170.
    static func scene() -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: 900 * 600 * 4)
        for y in 0..<600 { for x in 0..<900 {
            let i = (y * 900 + x) * 4, X = Double(x), Y = Double(y)
            var c = (90.0 + 40 * sin(X / 37) * cos(Y / 43), 110 + 35 * sin(Y / 41), 140 + 30 * cos(X / 47))
            if hypot(X - 450, Y - 300) < 170 { c = (x / 14 + y / 14) % 2 == 0 ? (225, 190, 120) : (120, 50, 40) }
            px[i] = UInt8(c.0); px[i + 1] = UInt8(c.1); px[i + 2] = UInt8(c.2)
        } }
        return RGBABitmap(width: 900, height: 600, pixels: px)
    }

    @MainActor static func run(_ a: [String]) async {
        guard let doc = DocumentSession.shared.active else { return }
        if let i = a.firstIndex(of: "--ps-focus-png"), i + 1 < a.count {
            if let v = a.firstIndex(of: "--ps-focus-view"), v + 1 < a.count, let view = FocusAreaView(rawValue: a[v + 1]) { FocusAreaModel.lastView = view }
            await picture(doc, to: URL(fileURLWithPath: a[i + 1]))
        }
        guard a.contains("--ps-focus-suite") else { return }
        let session = DocumentSession.shared
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }

        let all = SelectionMatte(width: 900, height: 600, fill: 1), pkg = doc.package
        doc.change(label: "Scene") { d in _ = try? RefineEdgeDocument.newPixelLayer(scene(), matte: all, asMask: false, name: "Scene", above: nil, in: &d, package: pkg) }
        if let l = doc.document.layers.last { doc.select([l.id]) }

        session.sheet = .focusArea
        try? await Task.sleep(for: .milliseconds(700))
        check("Focus Area… opens its dialog", NSApp.windows.contains { $0.attachedSheet != nil })
        session.sheet = nil
        try? await Task.sleep(for: .milliseconds(400))
        check("closing it changes nothing", doc.selection == nil)

        let m = FocusAreaModel(doc: doc)
        await m.load(); await m.settle()
        func at(_ x: Double, _ y: Double) -> Float {
            guard let t = m.matte else { return -1 }
            return t[Int(x / 900 * Double(t.width)), Int(y / 600 * Double(t.height))]
        }
        check("it opens on Auto", m.settings.autoRange && m.settings.autoNoise && m.resolved.range > 0)
        check("the sharp circle is in", at(450, 300) > 0.9 && at(330, 300) > 0.9 && at(450, 430) > 0.9)
        check("the soft surroundings are out", at(60, 60) < 0.1 && at(840, 540) < 0.1 && at(80, 500) < 0.1)
        for v in FocusAreaView.allCases {
            m.view = v
            check("view \(v.label)", m.image != nil && (m.ants != nil) == (v == .marchingAnts))
        }
        m.brushSize = 60
        m.stroke(to: CGPoint(x: 80, y: 80)); m.stroke(to: CGPoint(x: 160, y: 80)); m.endStroke()
        await m.settle()
        check("an Add stroke puts a part in", at(120, 80) > 0.9)
        m.stroke(to: CGPoint(x: 450, y: 300), option: true); m.endStroke()
        await m.settle()
        check("⌥ takes a part out", at(450, 300) < 0.1 && m.strokes.last?.subtract == true && !m.subtract)
        m.undoStroke()
        await m.settle()
        check("and it can be taken back", at(450, 300) > 0.9 && m.strokes.count == 1)
        m.stepBrush(true); m.stepBrush(false)
        check("[ and ] step the brush", m.brushSize == 60)
        m.settings = FocusAreaSettings(range: 0)
        await m.settle()
        let low = m.matte?.selectedCount ?? 0
        m.settings = FocusAreaSettings(range: 7.5)
        await m.settle()
        check("a higher range selects more", (m.matte?.selectedCount ?? 0) > low)
        m.reset()
        await m.settle()
        check("⌥ Reset goes back to Auto", m.settings == FocusAreaSettings() && m.strokes.isEmpty && at(120, 80) < 0.1)

        m.settings.softenEdge = false                    // its faint fringe would count in the box below
        await m.settle()
        check("OK makes the selection", await m.commit(to: .selection) && doc.selection != nil)
        if let s = doc.selection, let b = DocumentSelection.bounds(s, canvas: doc.document.size, rasters: DocumentSelection.rasters(doc.package)) {
            check("of the circle", abs(b.minX - 280) < 14 && abs(b.maxX - 620) < 14 && abs(b.minY - 130) < 14 && abs(b.maxY - 470) < 14)
        } else { check("of the circle", false) }
        doc.undo()
        check("undone in one step", doc.selection == nil)
        let count = doc.document.layers.count
        check("Layer Mask", await m.commit(to: .layerMask) && doc.document.layers.count == count && doc.activeLayer?.mask != nil)
        doc.undo()
        check("New Layer", await m.commit(to: .newLayer) && doc.document.layers.count == count + 1)
        doc.undo()
        check("New Layer with Layer Mask", await m.commit(to: .newLayerWithMask) && doc.document.layers.count == count + 1 && doc.activeLayer?.mask != nil)
        doc.undo()
        let docs = session.documents.count
        check("New Document", await m.commit(to: .newDocument) && session.documents.count == docs + 1)
        print("focus suite: \(passed) passed, \(failed) failed")
    }

    @MainActor private static func picture(_ doc: DocumentModel, to url: URL) async {
        let m = FocusAreaModel(doc: doc)
        await m.load(); await m.settle()
        let v = NSHostingView(rootView: FocusAreaSheet(doc: doc, model: m, advanced: true).background(Color(white: 0.17)))
        v.appearance = NSAppearance(named: .darkAqua)
        let w = QuietPanel(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: v.fittingSize), styleMask: NSWindow.StyleMask([.borderless]).union(.nonactivatingPanel), backing: .buffered, defer: false)
        w.appearance = v.appearance
        w.contentView = v
        try? await Task.sleep(for: .milliseconds(900))
        v.layoutSubtreeIfNeeded()
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        print("focus: range \(m.resolved.range) noise \(m.resolved.noise) selected \(m.matte?.selectedCount ?? 0)")
    }
}
