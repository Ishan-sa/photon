import AppKit
import PhotonCore
import SwiftUI

/// `--ps-adjustments-suite [folder]`: Hue/Saturation's sliders on the colour bar and
/// Brightness/Contrast's Use Legacy in Properties, with mouse events of the window's own. Prints PASS or
/// FAIL per check, and saves pictures of the window to the folder.
@MainActor final class AdjustmentsSuite {
    private let session = DocumentSession.shared
    private let folder: URL?
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-adjustments-suite") else { return }
        let dir = a.indices.contains(i + 1) && !a[i + 1].hasPrefix("--") ? URL(fileURLWithPath: a[i + 1]) : nil
        await AdjustmentsSuite(folder: dir).run()
    }

    private init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }
    /// Image ▸ Adjustments has Photoshop's commands in its order, and each one works in one step.
    private func menu(_ d: DocumentModel) async {
        var open = NSApp.mainMenu
        for title in ["Image", "Adjustments"] {                          // SwiftUI fills a menu as it opens
            open.map { $0.delegate?.menuNeedsUpdate?($0); $0.update() }
            open = open?.items.first { $0.title == title }?.submenu
        }
        guard let m = open else { return check("Image ▸ Adjustments", false) }
        m.delegate?.menuNeedsUpdate?(m); m.update()
        let titles = m.items.filter { !$0.isSeparatorItem }.map(\.title)
        check("Image ▸ Adjustments lists Photoshop's commands in its order", titles == [
            "Brightness/Contrast…", "Levels…", "Curves…", "Exposure…", "Vibrance…", "Hue/Saturation…", "Color Balance…", "Black & White…", "Photo Filter…", "Channel Mixer…", "Color Lookup…",
            "Invert", "Posterize…", "Threshold…", "Gradient Map…", "Selective Color…", "Shadows/Highlights…", "HDR Toning…", "Desaturate", "Match Color…", "Replace Color…", "Equalize"], "\(titles)")
        d.newPixelLayer(); await pause(200)                                // over the Background, so that clipping matters
        let kinds: [Adjustment.Kind] = [.brightnessContrast, .exposure, .vibrance, .photoFilter, .channelMixer, .posterize, .threshold, .gradientMap, .selectiveColor]
        for k in kinds {
            let layers = d.document.layers.count, steps = d.undoStack.count
            m.delegate?.menuNeedsUpdate?(m); m.update()
            guard let i = m.items.first(where: { $0.title == k.label + "…" }) else { check("\(k.label) is in the menu", false); continue }
            m.performActionForItem(at: m.index(of: i)); await pause(400)
            check("\(k.label): one clipped adjustment, one step", d.document.layers.count == layers + 1 && d.undoStack.count == steps + 1
                  && d.activeLayer.map { l in if case .adjustment(let a) = l.content { return a.kind == k && l.clipped }; return false } == true,
                  "\(i.isEnabled) \(layers) → \(d.document.layers.map { "\($0.name) \($0.clipped)" }), \(steps) → \(d.undoStack.count)")
            d.undo(); await pause(150)
        }
        d.undo(); await pause(150)
    }

    /// The strip once more, by itself: SwiftUI's drags take no posted mouse events inside a scrolling panel.
    private var panel: NSPanel?

    private func openStrip(_ d: DocumentModel) {
        let p = QuietPanel(contentRect: CGRect(x: 0, y: 0, width: 300, height: 80), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = NSHostingView(rootView: Alone(doc: d).padding(10))
        if let w = window { p.setFrameOrigin(CGPoint(x: w.frame.minX + 200, y: w.frame.minY + 200)) }
        p.orderFront(nil)
        panel = p
    }

    private struct Alone: View {
        let doc: DocumentModel
        var body: some View {
            if let l = doc.activeLayer, case .adjustment(.hueSaturation(let h)) = l.content {
                HueRangeStrip(gesture: doc.editGesture("Modify"),
                              value: Binding(get: { h }, set: { v in doc.updateLayer(l.id, label: "Modify") { $0.content = .adjustment(.hueSaturation(v)) } }), range: 4)
            }
        }
    }

    private func save(_ name: String) async {
        guard let folder, let v = window?.contentView else { return }
        await pause(250)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    /// Presses, drags and lets go on the strip; places are fractions of its width, on the sliders' row.
    private func mouse(_ at: [Double], clicks: Int = 1) async {
        guard let w = panel, let v = StripSpot.all.allObjects.first(where: { $0.window === w && $0.bounds.width > 0 }) else { return check("the strip is there", false) }
        func send(_ type: NSEvent.EventType, _ x: Double, _ n: Int) {
            let p = v.convert(CGPoint(x: x * v.bounds.width, y: v.bounds.midY), to: nil)
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: n, pressure: 1) { w.sendEvent(e) }
        }
        for n in 1...clicks {
            send(.leftMouseDown, at[0], n)
            for x in at.dropFirst() { await pause(20); send(.leftMouseDragged, x, n) }
            await pause(20)
            send(.leftMouseUp, at[at.count - 1], n)
            await pause(30)
        }
        await pause(250)
    }

    private func run() async {
        defer { print("adjustments suite: \(passed) passed, \(failed) failed") }
        guard let d = session.active else { return check("a document is open", false) }
        WorkspaceController.shared.update(animated: false) { l in if !l.isShowing(PanelID.properties) { l.show(PanelID.properties) } }
        await menu(d)
        AdjustmentEditor.firstRange = ColorRange.blues.rawValue
        d.newAdjustmentLayer(.hueSaturation)
        await pause(500)
        var hue: HueSaturation { if case .adjustment(.hueSaturation(let h))? = d.activeLayer?.content { h } else { HueSaturation() } }
        let own = ColorRange.blues.stops                       // 195 225 255 285, with 240 in the middle of the bar
        func x(_ hue: Double) -> Double { HueRangeStrip.place(hue, middle: 240) }
        check("Blues' sliders are Photoshop's", hue.stops(4) == own && hue.stopsText(4) == "195°/225° \\ 255°/285°")
        await save("blues.png")
        openStrip(d)
        await pause(400)

        let steps = d.historyLabels.count
        await mouse([x(240), x(250), x(280)])
        check("the middle moves the range", hue.stops(4).map { $0 - 40 }.elementsEqual(own) { abs($0 - $1) <= 2 }, "\(hue.stops(4))")
        check("in one undo step", d.historyLabels.count == steps + 1, "\(d.historyLabels)")
        await save("moved.png")
        d.undo(); await pause(200)
        check("undo puts it back", hue.stops(4) == own)
        await mouse([x(225), x(215), x(210)])
        check("an upright bar widens it", abs(hue.stops(4)[1] - 210) <= 2 && hue.stops(4)[0] == 195, "\(hue.stops(4))")
        await mouse([x(285), x(300), x(315)])
        check("a triangle softens its edge", abs(hue.stops(4)[3] - 315) <= 2 && hue.stops(4)[2] == 255, "\(hue.stops(4))")
        await mouse([x(203), x(193), x(183)])
        check("between them, that side moves", abs(hue.stops(4)[0] - 175) <= 2 && abs(hue.stops(4)[1] - 190) <= 2, "\(hue.stops(4))")
        await save("changed.png")
        await mouse([x(240)], clicks: 2)
        check("a double-click puts them back", hue.rangeStops == nil, "\(hue.stops(4))")
        let n = d.historyLabels.count
        await mouse([x(60), x(80)])
        check("outside the range nothing happens", hue.rangeStops == nil && d.historyLabels.count == n)

        await eyedroppers(d)

        panel?.close()
        if let id = d.activeLayerID {
            d.updateLayer(id, label: "Modify") { $0.content = .adjustment(.hueSaturation({ var h = HueSaturation(); h.ranges[4].hue = -90; h.ranges[4].saturation = -40; return h }())) }
        }
        await save("after-bar.png")
        AdjustmentEditor.firstRange = -1
        d.newAdjustmentLayer(.brightnessContrast)
        await pause(400)
        await save("brightness.png")
        if let id = d.activeLayerID {
            d.updateLayer(id, label: "Modify") { $0.content = .adjustment(.brightnessContrast({ var b = BrightnessContrast(); b.brightness = 30; b.contrast = -80; b.legacy = true; return b }())) }
        }
        await save("legacy.png")
    }

    /// The three eyedroppers under the bars, clicked on the canvas over an orange and a blue half.
    private func eyedroppers(_ d: DocumentModel) async {
        guard let id = d.activeLayerID, let at = d.document.layers.firstIndex(where: { $0.id == id }) else { return check("the Hue/Saturation layer is chosen", false) }
        let was = d.document
        func hue() -> HueSaturation { if case .adjustment(.hueSaturation(let h))? = d.document.layer(id)?.content { return h }; return HueSaturation() }
        var orange = DocLayer(.fill(FillContent(.solid(RGB(1, 0.5, 0))))), yellow = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 0)))))
        orange.name = "Orange"; yellow.name = "Yellow"
        yellow.mask = LayerMask(DocumentSelection.rect(CGRect(x: 0, y: 0, width: d.document.size.width / 2, height: d.document.size.height), canvas: d.document.size), linked: true)
        d.change(label: "Colours") { $0.layers.insert(contentsOf: [orange, yellow], at: at) }
        let picker = HueRangePicker.shared, left = CGPoint(x: d.document.size.width * 0.25, y: 50), right = CGPoint(x: d.document.size.width * 0.75, y: 50)
        let tool = session.tool
        check("with none pressed, the canvas is the tool's", !(CanvasTools.handler(for: session.tool, doc: d) is HueRangeToolHandler))
        func click(_ p: CGPoint, _ m: NSEvent.ModifierFlags = []) async {
            guard let h = CanvasTools.handler(for: session.tool, doc: d) as? HueRangeToolHandler else { return check("canvas clicks are the eyedropper's", false) }
            let e = CanvasEvent(point: p, viewPoint: d.mapping.toView(p), modifiers: m)
            h.down(e, doc: d, session: session); h.up(e, doc: d, session: session)
            await pause(60)
        }
        picker.toggle(.pick, range: 4, layer: id, in: d)
        await pause(250)
        await save("eyedropper.png")
        let n = d.historyLabels.count
        await click(right)
        check("the eyedropper moves the range to the colour", hue().stops(4).map { ($0 + 360).truncatingRemainder(dividingBy: 360) } == [345, 15, 45, 75], "\(hue().stops(4))")
        check("in one undo step", d.historyLabels.count == n + 1 && d.historyLabels.last == "Modify Hue/Saturation Layer", "\(d.historyLabels)")
        await click(left, .shift)
        check("with Shift it adds a colour", hue().weight(of: 60, in: 4) == 1 && hue().weight(of: 30, in: 4) == 1, "\(hue().stops(4))")
        await click(left, .option)
        check("with Option it takes one out", hue().weight(of: 60, in: 4) == 0 && hue().weight(of: 30, in: 4) == 1, "\(hue().stops(4))")
        picker.toggle(.pick, range: 4, layer: id, in: d)
        check("pressed again, it's off", picker.mode == nil && session.tool == tool && !(CanvasTools.handler(for: session.tool, doc: d) is HueRangeToolHandler))
        d.change(label: "Back") { $0 = was }
    }
}

/// Where the suite finds the strip. Only a run of the suite has them.
final class StripSpot: NSView {
    static let on = CommandLine.arguments.contains("--ps-adjustments-suite")
    static let all = NSHashTable<StripSpot>.weakObjects()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    struct Marker: NSViewRepresentable {
        func makeNSView(context: Context) -> StripSpot { let v = StripSpot(); StripSpot.all.add(v); return v }
        func updateNSView(_ v: StripSpot, context: Context) {}
    }
}
