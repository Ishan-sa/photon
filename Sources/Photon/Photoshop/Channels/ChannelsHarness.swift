import AppKit
import PhotonCore
import SwiftUI

/// `--ps-channels-suite`: Window ▸ Channels with real mouse and key events: the rows and eyes, alpha
/// channels, painting and filters on them, edits to some colour channels only, undo, PSD and Grayscale.
/// Prints PASS or FAIL per check. `--ps-channels-png <folder>`: pictures of the panel and the dialogs.
/// `--ps-channels-scene`: only the document with its channels, for `--snapshot`.
@MainActor final class ChannelsSuite {
    let session = DocumentSession.shared
    let folder: URL?
    private var passed = 0, failed = 0
    private var panel: NSPanel?

    static func run(_ a: [String]) async {
        let suite = ChannelsSuite(folder: PSHarness.value(a, "--ps-channels-png").map { URL(fileURLWithPath: $0) })
        if a.contains("--ps-channels-scene"), let d = suite.session.active { await suite.showScene(d) }
        guard a.contains("--ps-channels-suite") else { return }
        await suite.run()
    }

    init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }

    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Input

    private func item(_ path: String...) -> NSMenuItem? {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for title in path {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            hit = m.items.first { $0.title == title }
            menu = hit?.submenu
        }
        return hit
    }

    private func choose(_ i: NSMenuItem?) async {
        if let i, let m = i.menu { m.performActionForItem(at: m.index(of: i)) }
        await pause(400)
    }

    /// The panel in a window of its own, so its rows are where the suite expects them.
    private func openPanel() async {
        let w = QuietPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 480), styleMask: NSWindow.StyleMask([.titled]).union(.nonactivatingPanel), backing: .buffered, defer: false)
        w.title = "Channels"
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: DocChannelsPanel(session: session).environment(\.panelWidth, nil).padding(10)
            .frame(width: 300, height: 480, alignment: .top).background(Color(white: 0.11)))
        if let s = AppDelegate.targetScreen { w.setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - 330, y: s.visibleFrame.maxY - 560)) }
        w.orderFrontRegardless()
        panel = w
        await pause(700)
    }

    private var list: NSScrollView? {
        func find(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(find).first }
        return panel?.contentView.flatMap(find)
    }

    private static let rowStep = 37.0

    /// A click on row `n` (0 = the composite) at `x` from the list's left edge.
    private func click(_ n: Int, x: Double = 130, _ mods: NSEvent.ModifierFlags = [], double: Bool = false) async {
        guard let w = panel, let v = list, let h = w.contentView?.bounds.height else { return check("the rows are there", false) }
        let r = v.convert(v.bounds, to: nil)
        await LayersHarnessWindow.click(w, r.minX + x, h - r.maxY + (Double(n) + 0.5) * Self.rowStep, mods: mods, double: double)
        await pause(350)
    }

    private func eye(_ n: Int) async { await click(n, x: 12) }

    /// One of the buttons under the rows: 0 load, 1 save, 2 new, 3 delete.
    private func button(_ n: Int, _ mods: NSEvent.ModifierFlags = []) async {
        guard let w = panel, let v = list, let h = w.contentView?.bounds.height else { return }
        let r = v.convert(v.bounds, to: nil)
        let x = [r.minX + 12, r.minX + 38, r.maxX - 38, r.maxX - 12][n]
        await LayersHarnessWindow.click(w, x, h - r.minY + 16, mods: mods, double: false)
        await pause(400)
    }

    /// A drag on the canvas (canvas px). `onMask`: a tool that works its picture out first, so the
    /// look while the button is down waits (2 s at most) for the mask's preview to have been drawn.
    /// `onPicture`: the drag changes the document itself, so it waits for the canvas to have caught up.
    private func stroke(_ d: DocumentModel, _ pts: [CGPoint], _ mods: NSEvent.ModifierFlags = [], onMask: Bool = false, onPicture: Bool = false) async {
        let drawn = MaskPreview.shared.draws
        guard let v = CanvasContextMenuProbe.canvas(d), let w = v.window else { return check("the canvas is in a window", false) }
        for (i, p) in pts.enumerated() {
            var types: [NSEvent.EventType] = [i == 0 ? .leftMouseDown : .leftMouseDragged]
            if i == pts.count - 1 { types.append(.leftMouseUp) }
            for t in types {
                if t == .leftMouseUp, whileDown != nil {
                    let from = ContinuousClock.now
                    await pause(20)
                    if onMask { for _ in 0..<200 where MaskPreview.shared.draws == drawn { await pause(10) } }
                    if onPicture { await pause(200); for _ in 0..<100 where CanvasContextMenuProbe.canvas(d)?.isRendering == true { await pause(20) } }
                    for _ in 0..<100 where ChannelsPicture.isDrawing || MaskPreview.shared.isDrawing { await pause(10) }
                    if MaskPreview.shared.draws > 0 { for _ in 0..<60 where CanvasContextMenuProbe.canvas(d)?.isRendering == true { await pause(10) } }
                    print("the live picture was up after", ContinuousClock.now - from)
                    whileDown?(); whileDown = nil
                }
                if let e = NSEvent.mouseEvent(with: t, location: v.convert(v.mapping.toView(p), to: nil), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                await pause(t == .leftMouseUp ? 40 : 60)
            }
        }
        await settle(d)
    }
    /// Looked at just before the button comes up.
    private var whileDown: (() -> Void)?

    // MARK: Pixels

    /// Until the canvas shows the document as it is.
    private func settle(_ d: DocumentModel) async {
        await ChannelPreview.shared.lastTask?.value
        for _ in 0..<300 where GreysWork.shared.isPending { await pause(20) }
        await pause(300)
        for _ in 0..<80 where CanvasContextMenuProbe.canvas(d)?.isRendering == true || ChannelsPicture.isDrawing || MaskPreview.shared.isDrawing { await pause(50) }
        await pause(150)
    }

    /// Until Remove's fill is in.
    private func removed(_ d: DocumentModel) async {
        let from = ContinuousClock.now
        while d.retouchState.removing, ContinuousClock.now - from < .seconds(90) { await pause(20) }
        print("Remove took", ContinuousClock.now - from)
        await ChannelPreview.shared.lastTask?.value; await settle(d)
    }

    private func at(_ cg: CGImage?, _ p: CGPoint, _ size: CGSize) -> [Int] {
        guard let cg, let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cg.colorSpace?.model == .rgb ? cg.colorSpace! : CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        let kx = CGFloat(cg.width) / size.width, ky = CGFloat(cg.height) / size.height
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: -floor(p.x * kx), y: -(CGFloat(cg.height) - 1 - floor(p.y * ky)), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        guard let q = c.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        return (0..<4).map { Int(q[$0]) }
    }

    /// What the canvas itself shows at a canvas point (under any alpha channels).
    private func canvas(_ d: DocumentModel, _ x: Double, _ y: Double) -> [Int] {
        guard let f = CanvasContextMenuProbe.canvas(d)?.lastFrame else { return [] }
        return at(f.image, CGPoint(x: x - f.rect.minX, y: y - f.rect.minY), f.rect.size)
    }

    /// The alpha channels' picture over it.
    private func over(_ d: DocumentModel, _ x: Double, _ y: Double) -> [Int] { at(ChannelsPicture.shown?.image, CGPoint(x: x, y: y), d.document.size) }

    /// The document's own pixel, in sRGB.
    private func pixel(_ d: DocumentModel, _ x: Double, _ y: Double) -> [Int] {
        let c = d.document.canvas
        return at(d.renderer.cgImage(d.renderer.render(d.document, scale: 1).cropped(to: CGRect(x: 0, y: 0, width: c.width, height: c.height)), colorSpace: .sRGB),
                  CGPoint(x: x, y: y), d.document.size)
    }

    /// An alpha channel's value (white = selected).
    private func value(_ d: DocumentModel, _ n: Int, _ x: Double, _ y: Double) -> Int {
        guard d.document.savedSelections.indices.contains(n) else { return -1 }
        let v = DocumentChannels.values(d.document.savedSelections[n], in: d.document, package: d.package)
        return Int(v.pixels[min(Int(y), v.height - 1) * v.width + min(Int(x), v.width - 1)])
    }

    private func selected(_ d: DocumentModel, _ x: Double, _ y: Double) -> Int {
        d.selection == nil ? -1 : Int((DocumentSelection.value(d.selection!, at: CGPoint(x: x, y: y), canvas: d.document.size, rasters: d.selectionRasters) * 255).rounded())
    }

    private func near(_ a: Int, _ b: Int, _ by: Int = 3) -> Bool { abs(a - b) <= by }
    private func near(_ a: [Int], _ b: [Int], _ by: Int = 3) -> Bool { a.count >= 3 && b.count >= 3 && zip(a.prefix(3), b.prefix(3)).allSatisfy { near($0, $1, by) } }

    private func save(_ v: NSView?, _ name: String) {
        guard let folder, let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    private var sheet: NSWindow? { NSApp.windows.compactMap(\.attachedSheet).first }

    private func key(_ code: UInt16, _ chars: String) async {
        guard let w = sheet else { return }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            await pause(80)
        }
        await pause(600)
    }

    // MARK: The checks

    private static let left = [200, 60, 30], right = [40, 120, 220]

    /// Two flat halves, as pixels.
    private func scene(_ d: DocumentModel) {
        var px = [UInt8](repeating: 255, count: 900 * 600 * 4)
        for y in 0..<600 { for x in 0..<900 { for c in 0..<3 { px[(y * 900 + x) * 4 + c] = UInt8((x < 450 ? Self.left : Self.right)[c]) } } }
        let all = SelectionMatte(width: 900, height: 600, fill: 1), pkg = d.package, bitmap = RGBABitmap(width: 900, height: 600, pixels: px)
        d.change(label: "Scene") { doc in _ = try? RefineEdgeDocument.newPixelLayer(bitmap, matte: all, asMask: false, name: "Halves", above: nil, in: &doc, package: pkg) }
        if let l = d.document.layers.first(where: { $0.name == "Halves" }) { d.select([l.id]) }
    }

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Mask {
        DocumentSelection.rect(CGRect(x: x, y: y, width: w, height: h), canvas: CGSize(width: 900, height: 600))
    }

    private func showScene(_ d: DocumentModel) async {
        scene(d)
        let ws = WorkspaceController.shared
        if !ws.layout.isShowing(PanelID.channels) { ws.update(animated: false) { $0.show(PanelID.channels) } }
        d.setSelection(box(250, 150, 400, 300), op: .replace, label: "Select")
        d.saveSelectionAsChannel(name: "Car")
        d.setSelection(nil, op: .replace, label: "Deselect")
        if let id = d.document.savedSelections.first?.id { d.toggleChannelEye(.alpha(id)) }
        await pause(900)
        print("ps-channels:", d.channelRows.map(d.channelName), "right:", ws.layout.right.panels)
    }

    func run() async {
        defer { panel?.orderOut(nil); print("channels suite: \(passed) passed, \(failed) failed") }
        guard let d = session.active else { return check("a document is open", false) }
        await background(d)
        scene(d)
        let ws = WorkspaceController.shared, showing = ws.layout.isShowing(PanelID.channels)
        await choose(item("Window", "Channels"))
        check("Window ▸ Channels shows and hides the panel", ws.layout.isShowing(PanelID.channels) != showing)
        if showing { await choose(item("Window", "Channels")) }
        await pause(900)
        save(NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }?.contentView, "docked.png")
        await openPanel()
        await settle(d)
        await colours(d)
        await alphas(d)
        await painting(d)
        await filters(d)
        await partial(d)
        await clipboard(d)
        await masks(d)
        await files(d)
        await retouching(d)
        await moving(d)
        await maskTools(d)
        await splitAndMerge(d)
        await grey(d)
        await sixteenBits(d)
    }

    /// A new document's Background, a plain colour until something paints it: what fills and paints it goes
    /// on the Background itself.
    private func background(_ d: DocumentModel) async {
        await settle(d)
        let was = d.document, tool = session.tool, fore = session.foreground, back = session.background, size = session.brushSize, hard = session.brushHardness
        guard d.document.layers.count == 1, d.document.layers[0].isPlainBackground, let id = d.document.layers.first?.id else { return check("a new document has a plain Background", false) }
        func same() -> Bool { d.document.layers.count == 1 && d.activeLayerID == id && d.document.layers[0].isBackground && d.document.layers[0].mask == nil && d.document.layers[0].name == was.layers[0].name }
        func undone(_ n: Int, _ what: String) async { for _ in 0..<n { d.undo() }; await settle(d); check("⌘Z after \(what)", d.document == was) }
        session.foreground = RGB(1, 0, 0); session.background = RGB(0, 0, 1); session.alert = nil
        session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.brushFlow = 100
        let line = [CGPoint(x: 200, y: 300), CGPoint(x: 450, y: 300), CGPoint(x: 700, y: 300)]
        d.setSelection(box(100, 100, 200, 200), op: .replace, label: "Select")
        d.fillSelection(RGB(1, 0, 0)); await settle(d)
        check("Fill paints the Background", same() && near(canvas(d, 200, 200), [255, 0, 0]) && near(canvas(d, 600, 200), [255, 255, 255]), "\(canvas(d, 200, 200)) \(d.document.layers.map(\.name))")
        d.setSelection(box(100, 100, 100, 200), op: .replace, label: "Select")
        d.clearSelectedArea(); await settle(d)
        check("Cut leaves the background colour there", same() && near(canvas(d, 150, 200), [0, 0, 255]) && near(canvas(d, 250, 200), [255, 0, 0]), "\(canvas(d, 150, 200)) \(d.document.layers.map(\.name))")
        await undone(4, "both")
        d.selection = nil
        session.tool = .brush
        await stroke(d, line)
        check("the Brush paints the Background", same() && near(canvas(d, 450, 300), [255, 0, 0]) && near(canvas(d, 450, 500), [255, 255, 255]) && d.undoLabel == "Brush Tool",
              "\(canvas(d, 450, 300)) \(d.document.layers.map(\.name)) \(d.undoLabel ?? "-")")
        session.tool = .eraser
        await stroke(d, line)
        check("the Eraser paints the background colour", same() && near(canvas(d, 450, 300), [0, 0, 255]), "\(canvas(d, 450, 300))")
        await undone(2, "both strokes")
        session.tool = .gradient
        await stroke(d, line)
        check("the Gradient tool fills the Background", same() && near(canvas(d, 100, 100), [255, 0, 0]) && near(canvas(d, 800, 500), [0, 0, 255]), "\(canvas(d, 100, 100)) \(canvas(d, 800, 500))")
        await undone(1, "the gradient")
        session.tool = .mixerBrush
        await stroke(d, line)
        check("the Mixer Brush paints the Background", same() && canvas(d, 450, 300) != [255, 255, 255, 255], "\(canvas(d, 450, 300)) \(d.document.layers.map(\.name)) \(session.alert ?? "")")
        await undone(1, "the Mixer Brush")
        // the Delete key asks what goes in the hole, as in Photoshop: here on a photo, blue with a red square
        guard let g = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return check("a photo for the Background", false) }
        g.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        g.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); g.fill(CGRect(x: 420, y: 270, width: 60, height: 60))
        guard let cg = g.makeImage(), let asset = try? d.package.addAsset(image: cg, format: .asGiven) else { return check("a photo for the Background", false) }
        d.change(label: "Photo") { $0.update(id) { $0.content = .image(ImageContent(assetID: asset, pixelWidth: 900, pixelHeight: 600, transform: .centred(in: was.canvas))) } }
        d.setSelection(box(400, 250, 100, 100), op: .replace, label: "Select"); await settle(d)
        let photo = d.document
        check("the photo is the Background", near(canvas(d, 450, 300), [255, 0, 0]) && photo.layers[0].isBackground, "\(canvas(d, 450, 300))")
        await PSHarness.press("delete"); await pause(700)
        check("Delete on it opens Fill", sheet != nil && SelectionUI.shared.sheet == .clearBackground && d.document == photo, "\(String(describing: SelectionUI.shared.sheet))")
        if let folder { PSHarness.viewPNG(FillSheet(doc: d, opening: .contentAware), to: folder.appendingPathComponent("delete-fill.png"), label: "ps-channels-png:") }
        await key(53, "\u{1b}"); await pause(500)
        check("Escape leaves the photo alone", sheet == nil && d.document == photo)
        // Cut, Layer via Cut and Canvas Size leave it the photo and the Background, with the background colour there
        func isPhoto() -> Bool { if case .image = d.document.layers[0].content { return d.document.layers[0].isBackground && d.document.layers[0].mask == nil }; return false }
        d.clearSelectedArea(); await settle(d)
        check("Cut on a photo leaves the background colour", isPhoto() && d.document.layers.count == 1 && near(canvas(d, 450, 300), [0, 0, 255]) && near(canvas(d, 300, 300), [51, 102, 204]), "\(canvas(d, 450, 300)) \(canvas(d, 300, 300))")
        d.undo(); await settle(d)
        d.layerViaCut(); await settle(d)
        let over = d.document.layers.last?.id
        check("Layer via Cut: the piece on its own layer", isPhoto() && d.document.layers.count == 2 && near(canvas(d, 450, 300), [255, 0, 0]), "\(d.document.layers.map(\.name))")
        if let over { d.change(label: "Hide") { $0.update(over) { $0.visible = false } } }; await settle(d)
        check("and the background colour under it", near(canvas(d, 450, 300), [0, 0, 255]), "\(canvas(d, 450, 300))")
        d.undo(); d.undo(); await settle(d)
        d.resizeCanvas(width: 1000, height: 600, anchor: .left, color: RGB(0, 1, 0)); await settle(d)
        check("Canvas Size: its colour round the photo", isPhoto() && near(canvas(d, 950, 300), [0, 255, 0]) && near(canvas(d, 890, 300), [51, 102, 204]), "\(canvas(d, 950, 300)) \(canvas(d, 890, 300))")
        d.undo(); await settle(d)
        check("undone", d.document == photo)
        if let folder { PSHarness.viewPNG(CanvasSizeSheet(doc: d), to: folder.appendingPathComponent("canvas-size.png"), label: "ps-channels-png:") }
        await PSHarness.press("delete"); await pause(700)
        await key(36, "\r")
        for _ in 0..<200 where d.document.layers.count == 1 { await pause(50) }
        await settle(d)
        check("its OK is Content-Aware: the red is gone and the photo as it was", near(canvas(d, 450, 300), [51, 102, 204], 6) && d.document.layers.contains(photo.layers[0]) && d.undoLabel == "Fill",
              "\(canvas(d, 450, 300)) \(d.document.layers.map(\.name)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        d.undo(); await settle(d)
        await PSHarness.press("shift+delete"); await pause(700)
        check("⇧Delete opens Edit ▸ Fill", sheet != nil && SelectionUI.shared.sheet == .fill, "\(String(describing: SelectionUI.shared.sheet))")
        await key(53, "\u{1b}"); await pause(500)
        await PSHarness.press("cmd+delete"); await settle(d)
        check("⌘Delete doesn't ask", sheet == nil && near(canvas(d, 450, 300), [0, 0, 255]), "\(canvas(d, 450, 300))")
        for _ in 0..<3 { d.undo() }
        await settle(d); check("⌘Z back to the plain Background", d.document == was, "\(d.document.layers.map(\.name)) \(d.undoLabel ?? "-")")
        d.selection = nil
        session.tool = .paintBucket
        await d.paintBucket(at: CGPoint(x: 450, y: 300), session: session); await settle(d)
        check("the Paint Bucket fills the Background", same() && near(canvas(d, 800, 500), [255, 0, 0]), "\(canvas(d, 800, 500)) \(session.alert ?? "")")
        await undone(1, "the bucket")
        session.tool = tool; session.foreground = fore; session.background = back; session.brushSize = size; session.brushHardness = hard
    }

    private func colours(_ d: DocumentModel) async {
        check("the rows: RGB, Red, Green, Blue", d.channelRows.map(d.channelName) == ["RGB", "Red", "Green", "Blue"], "\(d.channelRows.map(d.channelName))")
        check("their keys", d.channelRows.map { d.channelKey($0) ?? "" } == ["⌘2", "⌘3", "⌘4", "⌘5"], "\(d.channelRows.map { d.channelKey($0) ?? "" })")
        check("the canvas shows the picture", near(canvas(d, 100, 100), Self.left) && near(canvas(d, 800, 100), Self.right), "\(canvas(d, 100, 100)) \(canvas(d, 800, 100))")
        save(panel?.contentView, "panel-rgb.png")
        await click(1)
        await settle(d)
        check("a click on Red selects it alone", d.channels.partialColors == .red && !d.channelSelected(.composite) && !d.channelShown(.color(.green)))
        check("Red shows in grey", near(canvas(d, 100, 100), [200, 200, 200]) && near(canvas(d, 800, 100), [40, 40, 40]), "\(canvas(d, 100, 100)) \(canvas(d, 800, 100))")
        await click(3, .shift)
        await settle(d)
        check("⇧-click adds Blue, and two show in colour", d.channels.partialColors == [.red, .blue] && near(canvas(d, 100, 100), [200, 0, 30]), "\(d.channels) \(canvas(d, 100, 100))")
        await click(0)
        await settle(d)
        check("RGB brings them all back", d.channels.isDefault && near(canvas(d, 100, 100), Self.left))
        await eye(2)
        await settle(d)
        check("Green's eye hides it and leaves the selection", d.channels.isComposite && near(canvas(d, 100, 100), [200, 0, 30]), "\(canvas(d, 100, 100))")
        await eye(0)
        await settle(d)
        check("RGB's eye shows them all", d.channels.isDefault)
        for (k, c) in [("cmd+3", ColorChannels.red), ("cmd+4", .green), ("cmd+5", .blue)] {
            await PSHarness.press(k)
            await pause(200)
            check("\(k) selects \(c.label)", d.channels.partialColors == c, "\(d.channels)")
        }
        await PSHarness.press("cmd+2")
        await pause(200)
        check("⌘2 goes back to RGB", d.channels.isDefault)
        let undo = d.undoLabel
        await click(1, .command)
        check("⌘-click on Red loads it as a selection", near(selected(d, 100, 100), 200) && near(selected(d, 800, 100), 40) && d.channels.isDefault, "\(selected(d, 100, 100)) \(selected(d, 800, 100))")
        await click(3, [.command, .shift])
        check("⇧⌘-click adds Blue", near(selected(d, 100, 100), 230, 27) && near(selected(d, 800, 100), 255 - 0, 40), "\(selected(d, 100, 100)) \(selected(d, 800, 100))")
        await PSHarness.press("opt+cmd+4")
        await pause(300)
        check("⌥⌘4 loads Green, with the warning that nothing is half selected", near(selected(d, 100, 100), 60) && near(selected(d, 800, 100), 120) && session.alert != nil, "\(selected(d, 100, 100)) \(selected(d, 800, 100))")
        session.alert = nil
        await pause(700)
        await PSHarness.press("cmd+d")
        await pause(200)
        check("⌘D", d.selection == nil, undo ?? "")
        d.duplicateChannel(.color(.blue))
        await settle(d)
        check("Duplicate Channel on Blue makes “Blue copy”", d.document.savedSelections.map(\.name) == ["Blue copy"] && near(value(d, 0, 800, 100), 220) && near(value(d, 0, 100, 100), 30),
              "\(d.document.savedSelections.map(\.name)) \(value(d, 0, 800, 100))")
        check("and selects it", d.targetsAlpha && d.undoLabel == "Duplicate Channel" && near(over(d, 800, 100), [220, 220, 220]), "\(over(d, 800, 100))")
        await PSHarness.press("cmd+z")
        await settle(d)
        check("⌘Z takes it away and shows the picture", d.document.savedSelections.isEmpty && d.channels.isDefault && near(canvas(d, 100, 100), Self.left), "\(d.channels)")
    }

    private func alphas(_ d: DocumentModel) async {
        d.setSelection(box(100, 100, 300, 200), op: .replace, label: "Rectangular Marquee")
        await pause(200)
        await button(1)
        check("Save selection as channel: Alpha 1", d.document.savedSelections.map(\.name) == ["Alpha 1"] && value(d, 0, 200, 200) == 255 && value(d, 0, 700, 200) == 0 && d.channels.isDefault,
              "\(d.document.savedSelections.map(\.name))")
        check("as one step", d.undoLabel == "Save Selection", d.undoLabel ?? "-")
        await PSHarness.press("cmd+d")
        await eye(4)
        await settle(d)
        let red = over(d, 700, 200), clear = over(d, 200, 200)
        check("its eye lays it over the picture in red, half strong, where it's masked", d.channels.isComposite && near(red[safe: 3] ?? -1, 128) && (clear[safe: 3] ?? -1) == 0 && (red[safe: 0] ?? 0) > 120 && (red[safe: 1] ?? 9) < 4, "\(red) \(clear)")
        save(panel?.contentView, "panel-alpha.png")
        await click(4)
        await settle(d)
        check("a click selects it, the picture still under it", d.channels.targetsAlpha && d.channelShown(.composite) && d.channelShown(d.channelRows[4]))
        await eye(0)
        await settle(d)
        check("without RGB's eye it shows in grey", near(over(d, 200, 200), [255, 255, 255]) && near(over(d, 700, 200), [0, 0, 0]), "\(over(d, 200, 200)) \(over(d, 700, 200))")
        await click(4, x: 215, double: true)
        check("a double-click on the row opens Channel Options", PSDialog.isOpen)
        save(sheet?.contentView, "channel-options.png")
        await key(53, "\u{1b}")
        check("Escape closes it", !PSDialog.isOpen)
        await click(4, x: 80, double: true)
        check("a double-click on the name renames, without the dialog", !PSDialog.isOpen && panel?.firstResponder is NSTextView, "\(String(describing: panel?.firstResponder))")
        if let t = panel?.firstResponder as? NSTextView { t.selectAll(nil); t.insertText("Sky", replacementRange: t.selectedRange()); t.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        await pause(300)
        check("Rename Channel", d.document.savedSelections.first?.name == "Sky" && d.undoLabel == "Rename Channel", "\(d.document.savedSelections.map(\.name)) \(d.undoLabel ?? "-")")
        if let id = d.document.savedSelections.first?.id {
            var o = AlphaOptions(); o.color = RGB(0, 0, 1); o.opacity = 1; o.indicates = .selected
            d.setChannelOptions(id, name: "Sky", options: o)
        }
        await settle(d)
        check("Selected Areas turns the greys round", near(over(d, 200, 200), [0, 0, 0]) && near(over(d, 700, 200), [255, 255, 255]), "\(over(d, 200, 200)) \(over(d, 700, 200))")
        check("and leaves what it selects alone", DocumentSelection.value(d.document.savedSelections[0].mask, at: CGPoint(x: 200, y: 200), canvas: d.document.size, rasters: d.selectionRasters) == 1)
        await PSHarness.press("cmd+z"); await pause(200)
        await button(2)
        check("New channel: a black one, selected", d.document.savedSelections.map(\.name) == ["Sky", "Alpha 2"] || d.document.savedSelections.map(\.name) == ["Sky", "Alpha 1"], "\(d.document.savedSelections.map(\.name))")
        check("New Channel is the step", d.undoLabel == "New Channel" && value(d, 1, 200, 200) == 0 && d.channels.alpha == d.document.savedSelections.last?.id)
        check("⌘6 and ⌘7 are theirs", d.channelRows.suffix(2).map { d.channelKey($0) ?? "" } == ["⌘6", "⌘7"])
        await PSHarness.press("cmd+6"); await pause(300)
        check("⌘6 selects the first", d.channels.alpha == d.document.savedSelections.first?.id)
        await PSHarness.press("opt+cmd+6"); await pause(300)
        check("⌥⌘6 loads it", selected(d, 200, 200) == 255 && selected(d, 700, 200) == 0)
        if let last = d.document.savedSelections.last?.id { d.moveChannel(last, to: 0) }
        check("Move Channel", d.document.savedSelections.last?.name == "Sky" && d.undoLabel == "Move Channel")
        await click(4)
        await button(3)
        check("Delete Channel", d.document.savedSelections.map(\.name) == ["Sky"] && d.undoLabel == "Delete Channel" && d.channels.isDefault, "\(d.document.savedSelections.map(\.name)) \(d.channels)")
        d.setSelection(box(100, 100, 100, 100), op: .replace, label: "Select")
        await click(4, [.command, .option])
        check("⌥⌘-click subtracts", d.selection == nil || selected(d, 150, 150) == 0, "\(selected(d, 150, 150))")
        d.setSelection(box(300, 100, 300, 200), op: .replace, label: "Select")
        await click(4, [.command, .option, .shift])
        check("⇧⌥⌘-click intersects", selected(d, 350, 200) == 255 && selected(d, 500, 200) == 0 && selected(d, 200, 200) == 0)
        await click(4)
        await button(0)
        check("Load channel as selection", selected(d, 200, 200) == 255 && selected(d, 500, 200) == 0)
        await PSHarness.press("cmd+d"); await pause(200)
        PSShortcutActions.perform("channel.new"); await pause(400)
        check("New Channel… opens", PSDialog.isOpen)
        save(sheet?.contentView, "new-channel.png")
        await key(36, "\r")
        check("Return makes it", !PSDialog.isOpen && d.document.savedSelections.count == 2)
        PSShortcutActions.perform("channel.duplicate"); await pause(400)
        check("Duplicate Channel… opens", PSDialog.isOpen)
        save(sheet?.contentView, "duplicate-channel.png")
        await key(53, "\u{1b}")
        PSShortcutActions.perform("channel.delete"); await pause(300)
        check("Delete Channel from the panel menu", d.document.savedSelections.map(\.name) == ["Sky"])
    }

    /// Split Channels on a flattened copy of the document, then Merge Channels on what it made.
    private func splitAndMerge(_ d: DocumentModel) async {
        func enabled(_ id: String) -> Bool { PSMenuActions.action(id)?.enabled() == true }
        let before = session.documents.map(\.id)
        check("Split Channels is off for a layered document", d.document.layers.count > 1 && !enabled("channel.split"))
        check("Merge Channels… is off without grey documents", !enabled("channel.merge"))
        guard let pkg = try? DocumentPackage.newUntitled(), var flat = Optional(d.document) else { return check("a package", false) }
        DocumentFileState.shared.noteCreatedUntitled(pkg)
        do {
            try DocumentLayerOps.flatten(in: &flat, renderer: d.renderer)
            guard case .paint(let p) = flat.layers[0].content, let asset = p.bitmapAssetID else { return check("a flattened copy", false) }
            try FileManager.default.createDirectory(at: pkg.assetsDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: d.package.assetURL(asset), to: pkg.assetURL(asset))
            flat.savedSelections = [NamedSelection(name: "Left", mask: box(0, 0, 300, 600))]
        } catch { return check("a flattened copy", false, "\(error)") }
        let f = DocumentModel(document: flat, package: pkg, fileURL: nil)
        f.untitledName = "Flat"
        session.add(f)
        await settle(f)
        let was = pixel(f, 200, 200), other = pixel(f, 700, 400)
        check("Split Channels is on for a flattened one", enabled("channel.split"))
        SplitMergeChannels.split(f) { _ in false }
        await SplitMergeChannels.lastTask?.value
        check("cancelled, the document stays and nothing opens", session.documents.map(\.id) == before + [f.id])
        PSShortcutActions.perform("channel.split")
        await SplitMergeChannels.lastTask?.value
        await pause(500)
        let made = session.documents.filter { !before.contains($0.id) }
        check("Split Channels opens one document per channel and closes the original", made.map(\.title) == ["Flat_Red", "Flat_Green", "Flat_Blue", "Flat_Left"] && session.active?.title == "Flat_Red",
              "\(session.documents.map(\.title))")
        guard made.count == 4, let red = made.first else { return }
        await settle(red)
        check("they are Grayscale, with a Background", made.allSatisfy { $0.document.canvas.isGray && $0.document.layers.count == 1 && $0.document.layers[0].isBackground && $0.isDirty })
        check("Merge Channels… is on", enabled("channel.merge"))
        check("it finds red, green and blue by name", SplitMergeChannels.guess(Array(made.reversed())) == made.prefix(3).map(\.id))
        PSShortcutActions.perform("channel.merge"); await pause(500)
        check("Merge Channels… opens", PSDialog.isOpen)
        save(sheet?.contentView, "merge-channels.png")
        await key(36, "\r")
        await SplitMergeChannels.lastTask?.value
        await pause(500)
        let left = session.documents.filter { !before.contains($0.id) }
        check("Return merges them and closes the three", !PSDialog.isOpen && left.count == 2 && left.first?.title == "Flat_Left" && session.active?.id == left.last?.id, "\(left.map(\.title))")
        guard let m = left.last, !m.document.canvas.isGray else { return check("the merged document is RGB", false) }
        await settle(m)
        check("the picture is back", near(pixel(m, 200, 200), was, 2) && near(pixel(m, 700, 400), other, 2), "\(pixel(m, 200, 200)) \(was), \(pixel(m, 700, 400)) \(other)")
        for x in left { session.closeWithoutAsking(x) }
        session.activate(d)
        await settle(d)
    }

    /// Red, Green, Blue at a point of the picture, and that the alpha channel is what changed.
    private func painting(_ d: DocumentModel) async {
        await click(4)
        session.tool = .brush; session.foreground = .white; session.background = .black
        session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.brushFlow = 100
        PaintSettings.shared.smoothing = 0
        let picture = pixel(d, 600, 400), steps = d.document
        var seen: [Int] = []
        whileDown = { seen = [ChannelPreview.shared.live == nil ? 0 : 1] }
        await stroke(d, [CGPoint(x: 550, y: 400), CGPoint(x: 600, y: 400), CGPoint(x: 650, y: 400)])
        check("the Brush paints the alpha channel", value(d, 0, 600, 400) == 255 && value(d, 0, 600, 500) == 0 && value(d, 0, 200, 200) == 255, "\(value(d, 0, 600, 400))")
        check("it shows while the button is down", seen == [1])
        check("and on the canvas after", near(over(d, 600, 400), [255, 255, 255]), "\(over(d, 600, 400))")
        check("one Brush Tool step, the picture untouched", d.undoLabel == "Brush Tool" && near(pixel(d, 600, 400), picture) && d.document.layers == steps.layers, d.undoLabel ?? "-")
        session.foreground = RGB(1, 0, 0)
        await stroke(d, [CGPoint(x: 550, y: 500), CGPoint(x: 650, y: 500)])
        let g = Int((DocumentMasks.grey(RGB(1, 0, 0)) * 255).rounded())
        check("a colour paints as its grey", near(value(d, 0, 600, 500), g, 2), "\(value(d, 0, 600, 500)) \(g)")
        session.tool = .eraser
        await stroke(d, [CGPoint(x: 550, y: 400), CGPoint(x: 650, y: 400)])
        check("the Eraser paints the background colour", value(d, 0, 600, 400) == 0 && d.undoLabel == "Eraser Tool", "\(value(d, 0, 600, 400)) \(d.undoLabel ?? "-")")
        d.setSelection(box(500, 300, 100, 100), op: .replace, label: "Select")
        session.foreground = .white
        await PSHarness.press("opt+delete"); await settle(d)
        check("⌥Delete fills the selection in the channel", value(d, 0, 550, 350) == 255 && value(d, 0, 650, 350) == 0 && d.undoLabel == "Fill", "\(value(d, 0, 550, 350)) \(d.undoLabel ?? "-")")
        await PSHarness.press("delete"); await settle(d)
        check("Delete fills it with the background colour", value(d, 0, 550, 350) == 0 && d.undoLabel == "Clear", d.undoLabel ?? "-")
        await PSHarness.press("cmd+d"); await pause(200)
        session.tool = .paintBucket
        await stroke(d, [CGPoint(x: 200, y: 200)])
        await pause(400)
        session.foreground = RGB(0.5, 0.5, 0.5)
        await stroke(d, [CGPoint(x: 200, y: 200)])
        await pause(600)
        check("the Paint Bucket fills like greys", near(value(d, 0, 200, 200), 128, 1) && value(d, 0, 600, 200) == 0 && d.undoLabel == "Paint Bucket", "\(value(d, 0, 200, 200)) \(value(d, 0, 600, 200))")
        session.tool = .gradient; session.foreground = .white; session.background = .black
        await stroke(d, [CGPoint(x: 0, y: 300), CGPoint(x: 450, y: 300), CGPoint(x: 900, y: 300)])
        check("the Gradient", value(d, 0, 20, 300) > 235 && value(d, 0, 880, 300) < 20 && near(value(d, 0, 450, 300), 128, 12) && d.undoLabel == "Gradient Tool",
              "\(value(d, 0, 20, 300)) \(value(d, 0, 450, 300)) \(value(d, 0, 880, 300)) \(d.undoLabel ?? "-")")
        session.tool = .redEye; session.alert = nil
        let before = d.document
        await stroke(d, [CGPoint(x: 300, y: 300), CGPoint(x: 350, y: 300)])
        check("the Red Eye tool says it can't", session.alert != nil && d.document == before, session.alert ?? "-")
        session.alert = nil
        await pause(700)
        session.tool = .cloneStamp; session.brushSize = 40; session.brushOpacity = 100
        let light = value(d, 0, 60, 300)
        await stroke(d, [CGPoint(x: 60, y: 300)], .option)
        var shown: [Int] = []
        whileDown = { shown = self.over(d, 800, 300) }
        await stroke(d, [CGPoint(x: 800, y: 300), CGPoint(x: 805, y: 300), CGPoint(x: 810, y: 300)])
        await ChannelPreview.shared.lastTask?.value; await settle(d)
        check("the Clone Stamp copies within the channel", near(value(d, 0, 800, 300), light, 3) && value(d, 0, 800, 400) < 60 && d.undoLabel == "Clone Stamp Tool" && d.document.layers == before.layers,
              "\(value(d, 0, 800, 300)) \(light) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        check("it shows while the button is down", near(shown.first ?? 0, light, 4), "\(shown)")
        session.tool = .spotHealing; session.brushSize = 70
        await stroke(d, [CGPoint(x: 795, y: 300), CGPoint(x: 805, y: 300), CGPoint(x: 815, y: 300)])
        await ChannelPreview.shared.lastTask?.value; await settle(d)
        check("Spot Healing takes the spot away", value(d, 0, 805, 300) < 110 && d.undoLabel == "Spot Healing Brush Tool", "\(value(d, 0, 805, 300)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        session.tool = .remove; session.alert = nil
        await stroke(d, [CGPoint(x: 795, y: 300), CGPoint(x: 805, y: 300), CGPoint(x: 815, y: 300)])
        await removed(d)
        check("so does Remove, in the channel itself", value(d, 0, 805, 300) < 110 && d.undoLabel == "Remove Tool" && d.document.layers == before.layers && d.targetsAlpha,
              "\(value(d, 0, 805, 300)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        await PSHarness.press("cmd+z"); await settle(d)
        await PSHarness.press("cmd+z"); await settle(d)
        check("both undone", d.document == before)
        session.tool = .cloneStamp; session.brushSize = 40
        do {
            let h = RetouchToolHandler.shared
            for y in [100.0, 200, 400] {          // three strokes with no wait between them
                h.down(CanvasEvent(point: CGPoint(x: 800, y: y), viewPoint: .zero, modifiers: []), doc: d, session: session)
                h.up(CanvasEvent(point: CGPoint(x: 800, y: y), viewPoint: .zero, modifiers: []), doc: d, session: session)
            }
            await ChannelPreview.shared.lastTask?.value; await settle(d)
            check("quick strokes all land", [100.0, 200, 400].allSatisfy { value(d, 0, 800, $0) > 150 }, "\([100.0, 200, 400].map { value(d, 0, 800, $0) })")
            for _ in 0..<3 { await PSHarness.press("cmd+z"); await settle(d) }
            check("each its own step", d.document == before)
        }
        session.alert = nil
        await pause(700)
        session.tool = .move
        await stroke(d, [CGPoint(x: 300, y: 300), CGPoint(x: 350, y: 300)])
        check("the Move tool moves all of it without a selection", session.alert == nil && value(d, 0, 20, 300) == 0 && value(d, 0, 60, 300) > 235 && d.undoLabel == "Move",
              "\(session.alert ?? "-") \(value(d, 0, 20, 300)) \(value(d, 0, 60, 300))")
        await PSHarness.press("cmd+z"); await settle(d)
        check("undone", d.document == before)
        await pause(700)
        session.tool = .eyedropper
        await stroke(d, [CGPoint(x: 450, y: 300)])
        let f = session.foreground
        check("the Eyedropper reads the channel's grey", f.r == f.g && f.g == f.b && abs(f.r * 255 - Double(value(d, 0, 450, 300))) < 3, "\(f)")
    }

    /// Dodge, Burn, Blur, Sharpen and Smudge on an alpha channel, by the mouse.
    private func retouching(_ d: DocumentModel) async {
        d.setSelection(nil, op: .replace, label: "Deselect")
        let picture = d.document.layers
        d.newChannel(name: "Tone"); await pause(200)
        d.setSelection(box(0, 0, 450, 600), op: .replace, label: "Select")
        d.fillSelection(RGB(0.8, 0.8, 0.8))
        d.setSelection(box(450, 0, 450, 600), op: .replace, label: "Select")
        d.fillSelection(RGB(0.2, 0.2, 0.2))
        d.setSelection(nil, op: .replace, label: "Deselect")
        await settle(d)
        let n = d.document.savedSelections.count - 1
        func v(_ x: Double, _ y: Double) -> Int { value(d, n, x, y) }
        func line(_ y: Double) -> [CGPoint] { [CGPoint(x: 100, y: y), CGPoint(x: 450, y: y), CGPoint(x: 800, y: y)] }
        check("a channel of two greys", v(200, 100) == 204 && v(700, 100) == 51, "\(v(200, 100)) \(v(700, 100))")
        session.alert = nil
        session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 50; session.brushFlow = 100
        PaintSettings.shared.toneRange = .highlights
        session.tool = .dodge
        var live = false, shown: [Int] = []
        whileDown = { live = ChannelPreview.shared.live != nil; shown = self.over(d, 200, 100) }
        await stroke(d, line(100))
        check("Dodge, Highlights, lightens the light grey most", v(200, 100) == 255 && near(v(700, 100), 64, 2) && d.undoLabel == "Dodge Tool" && session.alert == nil,
              "\(v(200, 100)) \(v(700, 100)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        check("it shows while the button is down", live && (shown.first ?? 0) > 204, "\(shown)")
        PaintSettings.shared.toneRange = .shadows
        session.tool = .burn
        await stroke(d, line(200))
        check("Burn, Shadows, darkens the dark grey most", near(v(700, 200), 0, 1) && near(v(200, 200), 187, 2) && d.undoLabel == "Burn Tool", "\(v(200, 200)) \(v(700, 200)) \(d.undoLabel ?? "-")")
        PaintSettings.shared.toneRange = .highlights
        await stroke(d, line(300), .option)
        check("⌥ makes Burn dodge", v(200, 300) == 255, "\(v(200, 300))")
        PaintSettings.shared.toneRange = .midtones
        let s = PixelBrushSettings.shared, was = s.smudgeStrength
        s.smudgeStrength = 90
        session.tool = .smudge
        live = false; shown = []
        whileDown = { live = ChannelPreview.shared.live != nil; shown = self.over(d, 480, 400) }
        await stroke(d, [CGPoint(x: 380, y: 400), CGPoint(x: 450, y: 400), CGPoint(x: 520, y: 400)])
        check("Smudge drags the light grey over", v(480, 400) > 90 && v(480, 460) == 51 && d.undoLabel == "Smudge Tool", "\(v(480, 400)) \(d.undoLabel ?? "-")")
        check("as it showed while the button was down", live && near(shown.first ?? 0, v(480, 400), 25), "\(shown) \(v(480, 400))")
        s.smudgeStrength = was
        session.tool = .blur
        shown = []
        whileDown = { shown = self.over(d, 448, 500) }
        await stroke(d, [CGPoint(x: 450, y: 480), CGPoint(x: 450, y: 520)])
        check("Blur softens the edge", v(448, 500) < 200 && v(451, 500) > 55 && v(448, 560) == 204 && d.undoLabel == "Blur Tool", "\(v(448, 500)) \(v(451, 500)) \(d.undoLabel ?? "-")")
        check("and showed it before the button came up", (shown.first ?? 255) < 204, "\(shown)")
        let soft = v(448, 500)
        session.tool = .sharpen
        await stroke(d, [CGPoint(x: 450, y: 480), CGPoint(x: 450, y: 520)])
        check("Sharpen hardens it", v(448, 500) > soft && d.undoLabel == "Sharpen Tool", "\(soft) \(v(448, 500))")
        await PSHarness.press("cmd+z"); await settle(d)
        check("⌘Z", v(448, 500) == soft && ChannelPreview.shared.live == nil, "\(v(448, 500))")
        check("the picture is untouched", d.document.layers == picture)
        let now = d.document
        session.tool = .sponge; session.alert = nil
        await stroke(d, line(100))
        check("the Sponge is refused", session.alert != nil && d.document == now)
        session.alert = nil
        session.brushOpacity = 100; session.tool = .brush
    }

    /// The same tools on the active layer's mask: red over white, so green shows how much is hidden.
    private func maskTools(_ d: DocumentModel) async {
        d.setSelection(nil, op: .replace, label: "Deselect")
        d.clickChannel(.composite); await pause(200)
        let start = d.document, active = d.selectedLayerIDs, onMask = d.targetsMask
        var red = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")
        red.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        let id = red.id
        d.change(label: "Red") { doc in
            doc.insert(DocLayer(.fill(FillContent(.solid(.white))), name: "White"), above: doc.layers.last?.id)
            doc.insert(red, above: doc.layers.last?.id)
        }
        d.select([id]); d.targetsMask = true
        await settle(d)
        func m(_ x: Double, _ y: Double) -> Int {
            guard let b = DocumentChannels.maskPicture(of: id, in: d.document, width: 900, height: 600, renderer: d.renderer) else { return -1 }
            return Int(b.pixels[Int(y) * 900 + Int(x)])
        }
        func rest(_ doc: PhotonDocument) -> PhotonDocument { var x = doc; x.update(id) { $0.mask = nil }; return x }
        let plain = rest(d.document)
        check("the mask is what the tools change", d.greyTargets == [id] && m(200, 100) == 255 && m(700, 100) == 0 && near(canvas(d, 200, 100), [255, 0, 0]) && near(canvas(d, 700, 100), [255, 255, 255]),
              "\(m(200, 100)) \(m(700, 100)) \(canvas(d, 200, 100)) \(canvas(d, 700, 100))")
        session.alert = nil
        session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.brushFlow = 100
        PaintSettings.shared.toneRange = .highlights
        session.tool = .burn
        var shown: [Int] = [], same = false
        let before = d.document
        whileDown = { shown = self.canvas(d, 200, 100); same = d.document == before }
        await stroke(d, [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 300, y: 100)])
        check("Burn darkens the mask", near(m(200, 100), 128, 2) && m(200, 200) == 255 && d.undoLabel == "Burn Tool" && session.alert == nil, "\(m(200, 100)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        let after = canvas(d, 200, 100)
        check("the canvas showed it while the button was down", same && after.count > 1 && after[1] > 60 && near(shown, after, 4), "\(same) \(shown) \(after)")
        session.tool = .blur
        shown = []
        whileDown = { shown = self.canvas(d, 452, 400) }
        await stroke(d, [CGPoint(x: 450, y: 380), CGPoint(x: 450, y: 420)])
        check("Blur softens its edge, live too", m(447, 400) < 250 && m(452, 400) > 5 && m(447, 500) == 255 && (shown.dropFirst().first ?? 255) < 253, "\(m(447, 400)) \(m(452, 400)) \(shown)")
        session.tool = .smudge
        await stroke(d, [CGPoint(x: 380, y: 300), CGPoint(x: 450, y: 300), CGPoint(x: 510, y: 300)])
        // two strokes, the second and ⌘Z while the first may still be going in
        do {
            let held = d.document
            guard let v = CanvasContextMenuProbe.canvas(d), let w = v.window else { return }
            func quick(_ y: Double) {
                for (t, x) in [(NSEvent.EventType.leftMouseDown, 200.0), (.leftMouseDragged, 230), (.leftMouseUp, 260)] {
                    if let e = NSEvent.mouseEvent(with: t, location: v.convert(v.mapping.toView(CGPoint(x: x, y: y)), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                }
            }
            session.tool = .burn
            quick(440)
            let waiting = GreysWork.shared.isPending
            quick(540)
            d.undo()
            await settle(d)
            check("quick strokes go in in order", waiting && m(230, 440) < 200 && m(230, 540) == 255, "\(waiting) \(m(230, 440)) \(m(230, 540))")
            d.undo(); await settle(d)
            check("and come out one by one", d.document == held)
            session.tool = .smudge
        }
        check("Smudge drags it", m(470, 300) > 60 && d.undoLabel == "Smudge Tool", "\(m(470, 300))")
        session.tool = .cloneStamp; d.retouchState = RetouchToolState()
        await stroke(d, [CGPoint(x: 200, y: 520)], .option)
        shown = []
        whileDown = { shown = self.canvas(d, 700, 520) }
        await stroke(d, [CGPoint(x: 700, y: 520), CGPoint(x: 706, y: 520), CGPoint(x: 712, y: 520)], onMask: true)
        check("the Clone Stamp copies within the mask", m(700, 520) == 255 && m(700, 450) == 0 && d.undoLabel == "Clone Stamp Tool", "\(m(700, 520)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        check("and shows it", near(shown, [255, 0, 0], 4), "\(shown)")
        session.tool = .spotHealing; session.brushSize = 90
        await stroke(d, [CGPoint(x: 692, y: 520), CGPoint(x: 706, y: 520), CGPoint(x: 722, y: 520)])
        check("Spot Healing takes it away", m(706, 520) < 40, "\(m(706, 520))")
        d.undo(); await settle(d)
        session.tool = .remove; session.alert = nil
        do {
            let held = d.document, there = m(706, 520)
            await stroke(d, [CGPoint(x: 692, y: 520), CGPoint(x: 706, y: 520), CGPoint(x: 722, y: 520)])
            await removed(d)
            check("so does Remove, in the mask itself", there > 200 && m(706, 520) < 40 && d.undoLabel == "Remove Tool" && d.targetsMask && rest(d.document) == rest(held),
                  "\(there) \(m(706, 520)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            d.change(label: "Lock") { $0.update(id) { $0.locks.all = true } }; session.alert = nil
            await stroke(d, [CGPoint(x: 300, y: 300)])
            check("a locked layer's mask refuses it", session.alert?.contains("locked") == true && d.retouchState.removeStrokes.isEmpty, session.alert ?? "-")
            d.undo(); session.alert = nil; await pause(700); await settle(d)       // the message is a sheet: it takes a moment to go
        }
        // Patch and Content-Aware Move, dragged from inside the selection
        do {
            let held = d.document, layers = d.document.allLayers.map(\.id), last = d.undoLabel
            d.setSelection(DocumentSelection.rect(CGRect(x: 180, y: 180, width: 40, height: 40), canvas: d.document.size), label: "Select")
            session.tool = .patch
            session.alert = nil
            let from = m(200, 200), to = m(700, 200)
            await stroke(d, [CGPoint(x: 200, y: 200), CGPoint(x: 450, y: 200), CGPoint(x: 700, y: 200)])
            await ContentAwareActions.waitUntilIdle(); await settle(d)
            check("Patch changes the mask", d.document != held && d.undoLabel == "Patch Tool" && d.document.allLayers.map(\.id) == layers && rest(d.document) == rest(held),
                  "\(from) \(to) \(m(200, 200)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            d.undo(); await settle(d)
            check("and ⌘Z takes it back", d.document == held)
            session.tool = .contentAwareMove
            await stroke(d, [CGPoint(x: 200, y: 200), CGPoint(x: 450, y: 200), CGPoint(x: 700, y: 200)])
            await ContentAwareActions.waitUntilIdle(); await settle(d)
            check("Content-Aware Move changes the mask and takes the selection along", d.document != held && d.document.allLayers.map(\.id) == layers && d.selectionContains(CGPoint(x: 700, y: 200)),
                  "\(m(200, 200)) \(m(700, 200)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            for _ in 0..<3 { d.undo() }                 // the move, its selection, and the selection made here (History is full: no counting)
            await settle(d)
            check("⌘Z three times: before both", d.document == held && d.undoLabel == last, "\(d.undoLabel ?? "-") \(last ?? "-")")
            // Edit ▸ Fill ▸ Content-Aware takes a black spot out of the mask
            let sel = d.selection, was = m(450, 500)
            d.setSelection(DocumentSelection.rect(CGRect(x: 440, y: 490, width: 20, height: 20), canvas: d.document.size), label: "Select")
            d.fillSelection(RGB(0, 0, 0))
            await settle(d)
            let spot = m(450, 500)
            d.setSelection(DocumentSelection.rect(CGRect(x: 430, y: 480, width: 40, height: 40), canvas: d.document.size), label: "Select")
            ContentAwareFillWorkspace.quickFill(d)
            await ContentAwareActions.waitUntilIdle(); await settle(d)
            check("Fill ▸ Content-Aware takes a spot out of the mask", spot == 0 && abs(m(450, 500) - was) < 12 && d.undoLabel == "Fill" && d.document.allLayers.map(\.id) == layers && rest(d.document) == rest(held),
                  "\(was) \(spot) \(m(450, 500)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            for _ in 0..<4 { d.undo() }
            d.selection = sel; await settle(d)
            check("and ⌘Z puts it back", d.document == held)
        }
        // Filter ▸ Blur Gallery ▸ Field Blur, its pins on the canvas (with a tool a mask refuses still chosen)
        do {
            let held = d.document
            func drawn() async { for _ in 0..<60 where MaskPreview.shared.isDrawing || CanvasContextMenuProbe.canvas(d)?.isRendering == true { await pause(50) }; await pause(500) }
            let was = canvas(d, 460, 560)
            session.tool = .redEye; session.alert = nil
            BlurGalleryWorkspace.begin(.field, d); await drawn()
            BlurGalleryWorkspace.change(d) { $0.blur = 60 }; await drawn()
            let live = canvas(d, 460, 560)
            check("Field Blur opens on the mask and shows there", BlurGalleryWorkspace.session(d)?.channel != nil && !near(was, live, 6) && d.document == held, "\(was) \(live)")
            let pins = BlurGalleryWorkspace.session(d)?.pins.count ?? 0
            await stroke(d, [CGPoint(x: 100, y: 100)])
            check("a click adds a pin", BlurGalleryWorkspace.session(d)?.pins.count == pins + 1 && session.alert == nil, session.alert ?? "-")
            BlurGalleryWorkspace.cancel(d); await settle(d)
            check("Esc leaves the mask", d.document == held && !BlurGalleryWorkspace.isActive(d) && MaskPreview.shared.applied(to: d) == held)
            BlurGalleryWorkspace.begin(.field, d)
            BlurGalleryWorkspace.change(d) { $0.blur = 60 }
            BlurGalleryWorkspace.commit(d); await settle(d)
            check("Return blurs the mask, not the layer", m(460, 560) > 10 && d.document.layer(id)?.filters.isEmpty == true && d.undoLabel == "Blur Gallery" && rest(d.document) == rest(held),
                  "\(m(440, 560)) \(m(460, 560)) \(d.undoLabel ?? "-")")
            d.undo(); await settle(d)
            check("⌘Z takes the blur back", d.document == held)
        }
        // the History Brush: part of the mask as it was before a burn
        do {
            let held = d.document, source = d.historyBrushSource, size = session.brushSize
            session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.brushFlow = 100
            session.tool = .burn
            let path = [CGPoint(x: 150, y: 440), CGPoint(x: 250, y: 440), CGPoint(x: 350, y: 440)]
            await stroke(d, path); await settle(d)
            let burnt = m(200, 440), was = d.document
            session.tool = .historyBrush; session.alert = nil
            d.historyBrushSource = DocumentModel.BrushSource(label: "Before", document: held, snapshotID: nil)
            var shown: [Int] = []
            whileDown = { shown = self.canvas(d, 200, 440) }
            await stroke(d, [CGPoint(x: 150, y: 440), CGPoint(x: 200, y: 440), CGPoint(x: 230, y: 440)]); await settle(d)
            check("the History Brush paints the mask back", burnt < 200 && m(200, 440) == 255 && m(330, 440) == burnt && d.undoLabel == "History Brush" && rest(d.document) == rest(held),
                  "\(burnt) \(m(200, 440)) \(m(330, 440)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            check("and shows it while it does", shown == canvas(d, 200, 440), "\(shown) \(canvas(d, 200, 440))")
            d.undo(); await settle(d)
            check("⌘Z takes it back", d.document == was)
            session.tool = .eraser
            await stroke(d, [CGPoint(x: 150, y: 440), CGPoint(x: 200, y: 440), CGPoint(x: 230, y: 440)], .option); await settle(d)
            check("⌥ with the Eraser too", m(200, 440) == 255 && m(330, 440) == burnt, "\(m(200, 440)) \(session.alert ?? "")")
            // a state in which the layer had no mask
            var bare = held
            bare.update(id) { $0.mask = nil }
            d.historyBrushSource = DocumentModel.BrushSource(label: "No mask", document: bare, snapshotID: nil)
            session.tool = .historyBrush; session.alert = nil
            let now = d.document
            await stroke(d, path); await settle(d)
            check("a state without the mask is refused", session.alert != nil && d.document == now, session.alert ?? "-")
            session.alert = nil
            d.undo(); d.undo(); await settle(d)
            d.historyBrushSource = source; session.brushSize = size
            check("back as it was", d.document == held)
        }
        // Edit ▸ Fill and Stroke on the mask: their Mode, a pattern, History
        do {
            let held = d.document, source = d.historyBrushSource, sel = d.selection, grey = RGB(128 / 255, 128 / 255, 128 / 255)
            d.selection = Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.2, y: 0.7, width: 0.2, height: 0.2))))])      // 180…360 × 420…540
            session.alert = nil
            d.fillSelection(grey, how: .blend(.multiply)); await settle(d)
            let once = m(270, 480)
            d.fillSelection(grey, how: .blend(.multiply)); await settle(d)
            check("Fill in Multiply on the mask", abs(once - 128) < 3 && abs(m(270, 480) - 64) < 3 && m(400, 480) == 255 && rest(d.document) == rest(held), "\(once) \(m(270, 480)) \(session.alert ?? "")")
            d.historyBrushSource = DocumentModel.BrushSource(label: "Before", document: held, snapshotID: nil)
            d.fillFromHistory(); await settle(d)
            check("Fill with History brings the mask back", m(270, 480) == 255 && d.undoLabel == "Fill" && rest(d.document) == rest(held), "\(m(270, 480)) \(session.alert ?? "")")
            let layers = d.document.layers.count
            d.fillSelection(pattern: PatternFill(.dots)); await settle(d)
            check("a pattern goes on the mask, not on a new layer", d.document.layers.count == layers && rest(d.document) == rest(held) && d.document.layer(id)?.mask != held.layer(id)?.mask, session.alert ?? "")
            d.undo(); await settle(d)
            d.strokeSelection(width: 10, color: .black, alignment: .inside); await settle(d)
            check("Stroke on the mask", m(184, 480) < 10 && m(270, 480) == 255 && d.document.layers.count == layers, "\(m(184, 480)) \(m(270, 480)) \(session.alert ?? "")")
            for _ in 0..<4 { d.undo() }
            await settle(d)
            d.historyBrushSource = source; d.selection = sel
            check("and back again", d.document == held)
            // the tools' own Mode, on the mask: Brush, Gradient, Paint Bucket
            let ps = PaintSettings.shared, fore = session.foreground, back = session.background, size = session.brushSize
            session.foreground = grey; session.background = grey
            session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.brushFlow = 100
            d.selection = nil
            ps.brushMode = .blend(.multiply)
            session.tool = .brush
            for _ in 0..<2 { await stroke(d, [CGPoint(x: 200, y: 480), CGPoint(x: 260, y: 480), CGPoint(x: 330, y: 480)]); await settle(d) }
            check("the Brush in Multiply on the mask", abs(m(270, 480) - 64) < 3 && m(270, 560) == 255 && rest(d.document) == rest(held), "\(m(270, 480)) \(session.alert ?? "")")
            ps.brushMode = .normal
            d.undo(); d.undo(); await settle(d)
            ps.gradientMode = .blend(.multiply)
            session.tool = .gradient
            for _ in 0..<2 { await stroke(d, [CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 300), CGPoint(x: 800, y: 300)]); await settle(d) }
            check("the Gradient tool in Multiply on the mask", abs(m(270, 480) - 64) < 3 && d.undoLabel == "Gradient Tool" && rest(d.document) == rest(held), "\(m(270, 480)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
            ps.gradientMode = .normal
            d.undo(); d.undo(); await settle(d)
            ps.bucketMode = .blend(.multiply)
            session.tool = .paintBucket
            for _ in 0..<2 { await d.paintBucket(at: CGPoint(x: 270, y: 480), session: session); await settle(d) }
            check("the Paint Bucket in Multiply on the mask", abs(m(270, 480) - 64) < 3 && rest(d.document) == rest(held), "\(m(270, 480)) \(session.alert ?? "")")
            ps.bucketMode = .normal
            d.undo(); d.undo(); await settle(d)
            check("undone", d.document == held)
            session.foreground = fore; session.background = back; session.brushSize = size
        }
        if let folder, let i = CanvasContextMenuProbe.canvas(d)?.lastFrame?.image {
            try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("mask-tools.png"))
        }
        // Filter ▸ Gaussian Blur, with its dialog
        SmartFilterDialog.open(.gaussianBlur, in: d, values: ["radius": 20])
        for _ in 0..<60 where MaskPreview.shared.isDrawing || CanvasContextMenuProbe.canvas(d)?.isRendering == true { await pause(50) }
        await pause(500)
        let live = canvas(d, 460, 560)
        check("a filter's dialog opens on the mask and shows there", SmartFilterDialog.current != nil && live.count > 1 && live[1] < 235, "\(live)")
        SmartFilterDialog.current?.commit(); await settle(d)
        check("Gaussian Blur blurs the mask, not the layer", m(460, 560) > 30 && m(440, 560) < 225 && d.document.layer(id)?.filters.isEmpty == true && d.undoLabel == "Gaussian Blur",
              "\(m(440, 560)) \(m(460, 560)) \(d.undoLabel ?? "-")")
        SmartFilterDialog.open(.gaussianBlur, in: d, values: ["radius": 20]); await pause(400)
        let held = d.document
        SmartFilterDialog.current?.cancel(); await settle(d)
        check("Cancel leaves the mask, and the canvas shows it", d.document == held && MaskPreview.shared.applied(to: d) == held)
        check("nothing else changed", rest(d.document) == plain)
        // ⌘Z takes back one tool at a time
        for _ in 0..<6 { await PSHarness.press("cmd+z"); await settle(d) }
        check("⌘Z six times: the mask as it was", d.document == before && near(canvas(d, 200, 100), [255, 0, 0]), "\(m(200, 100)) \(d.undoLabel ?? "-")")
        // Filter ▸ Liquify: its window on the mask, one push across the edge
        let unpushed = d.document
        check("Filter ▸ Liquify is there", LiquifyWorkspace.canOpen(d))
        LiquifyWorkspace.open(in: d); await pause(1200)
        if let w = LiquifyWorkspace.current {
            check("Liquify opens on the mask", w.model.doc !== d && w.panel.title.contains("Red Mask") && d.document == unpushed, w.panel.title)
            let at = w.model.mesh.width / 900
            var b = LiquifyBrush(size: 160, density: 100, pressure: 100, rate: 80, pinEdges: false); b.size *= at
            w.model.mesh.stroke(.forwardWarp, from: CGPoint(x: 430 * at, y: 100 * at), to: CGPoint(x: 520 * at, y: 100 * at), brush: b, alt: false)
            w.commit(); await settle(d)
            check("OK pushes the mask's edge, not the layer", m(485, 100) > 200 && m(485, 550) == m(485, 551) && d.document.layer(id)?.filters.isEmpty == true && rest(d.document) == plain && d.undoLabel == "Liquify" && !LiquifyWorkspace.isOpen,
                  "\(m(485, 100)) \(m(485, 550)) \(d.undoLabel ?? "-")")
            await PSHarness.press("cmd+z"); await settle(d)
            check("⌘Z", d.document == unpushed)
        } else { check("Liquify opens on the mask", false, session.alert ?? "-") }
        // Move, the arrow keys and Free Transform: the fill layer has nothing but its mask to move
        session.autoSelect = false
        session.tool = .move
        let moveStart = d.document
        shown = []; same = false
        whileDown = { shown = self.canvas(d, 520, 100); same = d.document == moveStart }
        await stroke(d, [CGPoint(x: 200, y: 200), CGPoint(x: 260, y: 200), CGPoint(x: 300, y: 200)])
        check("Move moves the mask of a fill layer", m(540, 100) == 255 && m(560, 100) == 0 && m(50, 100) == 0 && d.undoLabel == "Move" && rest(d.document) == plain, "\(m(540, 100)) \(m(560, 100)) \(m(50, 100)) \(d.undoLabel ?? "-")")
        check("live, before the button comes up", same && near(shown, [255, 0, 0], 4), "\(same) \(shown)")
        await stroke(d, [CGPoint(x: 200, y: 200), CGPoint(x: 150, y: 200), CGPoint(x: 100, y: 200)])
        check("back again, with what had left the canvas", m(2, 100) == 255 && m(440, 100) == 255 && m(460, 100) == 0, "\(m(2, 100)) \(m(440, 100)) \(m(460, 100))")
        await PSHarness.press("right"); await PSHarness.press("shift+right"); await pause(700); await settle(d)
        check("the arrow keys move it by 1 and 10 px, in one step", m(5, 100) == 0 && m(12, 100) == 255 && m(460, 100) == 255 && m(462, 100) == 0 && d.undoLabel == "Nudge", "\(m(5, 100)) \(m(12, 100)) \(m(460, 100)) \(m(462, 100)) \(d.undoLabel ?? "-")")
        for _ in 0..<3 { await PSHarness.press("cmd+z"); await settle(d) }
        check("⌘Z takes them back", d.document == moveStart)
        d.beginFreeTransform(); await pause(200)
        check("Free Transform boxes what the mask holds", d.transformState.session.map { near(Int($0.box.width), 450, 2) && near(Int($0.box.height), 600, 2) } == true, "\(d.transformState.session?.box.width ?? -1)")
        if var t = d.transformState.session {
            t.box = TransformBox(rect: CGRect(x: 0, y: 0, width: 225, height: 300))
            d.transformState.session = t; d.applyTransformBox()
        }
        await settle(d)
        let half = canvas(d, 300, 100)
        d.commitTransform(); await settle(d)
        check("and scales it, live too", near(half, [255, 255, 255], 4) && m(200, 200) == 255 && m(240, 200) == 0 && m(200, 320) == 0 && d.undoLabel == "Free Transform" && MaskPreview.shared.applied(to: d) == d.document,
              "\(half) \(m(200, 200)) \(m(240, 200)) \(m(200, 320)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        d.rotateSelected90(clockwise: true); await settle(d)
        check("Rotate 90° turns the mask about its middle", m(500, 300) == 255 && m(100, 30) == 0 && m(540, 300) == 0 && rest(d.document) == plain, "\(m(500, 300)) \(m(100, 30)) \(m(540, 300)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        d.setSelection(box(300, 0, 300, 300), op: .replace, label: "Select")
        d.flipSelected(horizontal: true); await settle(d)
        check("Flip Horizontal flips the selected part", m(320, 100) == 0 && m(580, 100) == 255 && m(320, 400) == 255 && m(580, 400) == 0, "\(m(320, 100)) \(m(580, 100)) \(m(320, 400)) \(m(580, 400))")
        for _ in 0..<2 { await PSHarness.press("cmd+z"); await settle(d) }
        d.setSelection(box(400, 0, 50, 600), op: .replace, label: "Select")
        await stroke(d, [CGPoint(x: 420, y: 300), CGPoint(x: 500, y: 300), CGPoint(x: 620, y: 300)])
        check("with a selection only that part goes", m(630, 300) == 255 && m(300, 300) == 255 && m(550, 300) == 0, "\(m(630, 300)) \(m(300, 300)) \(m(550, 300))")
        for _ in 0..<2 { await PSHarness.press("cmd+z"); await settle(d) }
        d.setSelection(nil, op: .replace, label: "Deselect")
        for _ in 0..<4 where d.document != before { await PSHarness.press("cmd+z"); await settle(d) }
        d.select([id]); d.targetsMask = true
        // Image ▸ Adjustments: on a fill layer another layer, on a pixel layer its mask
        check("Levels on a fill layer's mask still adds a layer", !d.adjustsMask(.levels) && d.canAdjust(.levels))
        var px = DocLayer(.paint(PaintContent(width: 900, height: 600, transform: .centred(in: d.document.canvas))), name: "Pixels")
        px.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        let pid = px.id, n = d.document.layers.count
        d.change(label: "Pixels") { doc in doc.insert(px, above: doc.layers.last?.id) }
        d.select([pid]); d.targetsMask = true
        await settle(d)
        func p(_ x: Double) -> Int { DocumentChannels.maskPicture(of: pid, in: d.document, width: 900, height: 600, renderer: d.renderer).map { Int($0.pixels[300 * 900 + Int(x)]) } ?? -1 }
        var bc = Adjustment.Kind.levels.defaultAdjustment
        if case .levels(var l) = bc { l.rgb.outBlack = 64; bc = .levels(l) }
        d.addClippedAdjustment(Adjustment.Kind.levels.defaultAdjustment, kind: .levels); await pause(500)
        check("Levels opens on a pixel layer's mask", ChannelAdjustment.current != nil && d.document.layers.count == n + 1 && d.greyTargetName == "Pixels Mask", d.greyTargetName)
        ChannelAdjustment.current?.adjustment = bc
        for _ in 0..<60 where MaskPreview.shared.isDrawing { await pause(20) }
        check("and shows as it changes", MaskPreview.shared.applied(to: d) != d.document)
        ChannelAdjustment.current?.finish(true); await settle(d)
        check("OK changes the mask", near(p(700), 64, 3) && near(p(200), 255, 1) && d.undoLabel == "Levels" && d.document.layers.count == n + 1, "\(p(700)) \(p(200)) \(d.undoLabel ?? "-")")
        d.addAutoLevels(.tone); await settle(d)
        check("Auto Tone stretches it again", p(700) < 5 && p(200) > 250, "\(p(700)) \(p(200))")
        // linked: Move takes the layer and its mask; unlinked, only the mask
        check("a linked mask goes with its layer", d.movingMask == nil)
        d.setMaskLinked(pid, false, vector: false); await settle(d)
        let at = d.document.layer(pid)?.content.transform, was = p(500)
        session.tool = .move
        await stroke(d, [CGPoint(x: 200, y: 300), CGPoint(x: 260, y: 300), CGPoint(x: 300, y: 300)])
        check("unlinked, the mask moves by itself", d.movingMask == pid && d.document.layer(pid)?.content.transform == at && was < 5 && p(500) > 250 && p(50) < 5, "\(was) \(p(500)) \(p(50))")
        d.targetsMask = false
        await stroke(d, [CGPoint(x: 200, y: 300), CGPoint(x: 210, y: 300), CGPoint(x: 220, y: 300)])
        check("and with the layer targeted, the layer", d.document.layer(pid)?.content.transform != at && p(500) > 250)
        for _ in 0..<6 where d.document != before { await PSHarness.press("cmd+z"); await settle(d) }
        d.select([id]); d.targetsMask = true
        check("undone", d.document == before)
        // locked, and with the layer itself targeted
        d.change(label: "Lock") { $0.update(id) { $0.locks.all = true } }
        let locked = d.document
        session.tool = .burn; session.brushSize = 60
        for t in [PSTool.burn, .blur, .cloneStamp] {
            session.tool = t; session.alert = nil
            await stroke(d, [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
            check("locked: \(t.shortName) says so", d.document == locked && session.alert?.contains("locked") == true, session.alert ?? "-")
            session.alert = nil; await pause(700)              // the alert covers the canvas until it has gone
        }
        session.alert = nil
        await PSHarness.press("cmd+z"); await settle(d)
        d.targetsMask = false
        session.tool = .burn
        await stroke(d, [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
        check("the layer targeted: the mask stays, Burn goes on its own layer", m(200, 100) == 255 && d.activeLayer.map { DodgeBurn.isOwnLayer($0, sponge: false) } == true, d.activeLayer?.name ?? "-")
        for _ in 0..<6 where d.document != start { await PSHarness.press("cmd+z"); await settle(d) }
        check("back to the start", d.document == start)
        d.select(active); d.targetsMask = onMask
        session.brushOpacity = 100; session.tool = .brush; session.alert = nil
        PaintSettings.shared.toneRange = .midtones
    }

    /// The Move tool, the arrow keys and Free Transform on an alpha channel.
    private func moving(_ d: DocumentModel) async {
        d.setSelection(nil, op: .replace, label: "Deselect")
        let picture = d.document.layers, colour = session.background
        d.newChannel(name: "Mover"); await pause(200)
        d.setSelection(box(100, 100, 100, 100), op: .replace, label: "Select")
        d.fillSelection(.white)
        await settle(d)
        session.background = RGB(0.5, 0.5, 0.5)
        let n = d.document.savedSelections.count - 1
        func v(_ x: Double, _ y: Double) -> Int { value(d, n, x, y) }
        func at(_ x: Double, _ y: Double) -> Bool { d.selectionContains(CGPoint(x: x, y: y)) }
        session.tool = .move; session.alert = nil
        var shown: [Int] = [], hole: [Int] = []
        whileDown = { shown = self.over(d, 450, 150); hole = self.over(d, 150, 150) }
        await stroke(d, [CGPoint(x: 150, y: 150), CGPoint(x: 300, y: 150), CGPoint(x: 450, y: 150)])
        check("Move takes the selected part of the channel along", v(450, 150) == 255 && near(v(150, 150), 128, 1) && v(300, 150) == 0 && d.undoLabel == "Move" && session.alert == nil,
              "\(v(450, 150)) \(v(150, 150)) \(d.undoLabel ?? "-") \(session.alert ?? "")")
        check("it shows while the button is down", near(shown.first ?? 0, 255, 2) && near(hole.first ?? 0, 128, 3), "\(shown) \(hole)")
        check("the selection goes with it", at(450, 150) && !at(150, 150))
        await stroke(d, [CGPoint(x: 450, y: 150), CGPoint(x: 450, y: 250), CGPoint(x: 450, y: 350)])
        check("dragged again, it leaves no second hole", v(450, 350) == 255 && v(450, 150) == 0, "\(v(450, 350)) \(v(450, 150))")
        await stroke(d, [CGPoint(x: 450, y: 350), CGPoint(x: 600, y: 350), CGPoint(x: 750, y: 350)], .option)
        check("⌥ leaves a copy", v(750, 350) == 255 && v(450, 350) == 255, "\(v(750, 350)) \(v(450, 350))")
        await PSHarness.press("right"); await PSHarness.press("shift+right"); await pause(900); await settle(d)
        check("the arrow keys nudge it, one step", v(805, 350) == 255 && v(811, 350) == 0 && d.undoLabel == "Nudge", "\(v(805, 350)) \(v(811, 350)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        check("⌘Z", v(805, 350) == 0 && v(750, 350) == 255)
        let before = d.document
        PSShortcutActions.perform("edit.freeTransform"); await pause(300)
        check("⌘T puts the box round the selection", d.transformState.session.map { $0.box.width == 100 && $0.box.height == 100 } == true, "\(String(describing: d.transformState.session?.box))")
        if var s = d.transformState.session { s.box.width = 50; s.box.height = 200; d.transformState.session = s; d.applyTransformBox() }
        await settle(d)
        let live = over(d, 750, 440)
        check("it shows before Return", near(live.first ?? 0, 255, 2) && d.document == before, "\(live)")
        if let folder, let w = CanvasContextMenuProbe.canvas(d)?.window { save(w.contentView, "transform.png"); _ = folder }
        d.commitTransform(); await settle(d)
        check("Return scales it", v(750, 440) == 255 && near(v(710, 350), 128, 1) && d.undoLabel == "Free Transform" && at(750, 440) && !at(710, 350), "\(v(750, 440)) \(v(710, 350)) \(d.undoLabel ?? "-")")
        PSShortcutActions.perform("edit.freeTransform"); await pause(200)
        if var s = d.transformState.session { s.box.width = 10; d.transformState.session = s; d.applyTransformBox() }
        let now = d.document
        d.cancelTransform(); await settle(d)
        check("Esc puts it back", d.document == now && at(735, 440) && ChannelPreview.shared.live == nil)
        d.setSelection(nil, op: .replace, label: "Deselect")
        d.flipSelected(horizontal: true); await settle(d)
        check("Flip Horizontal turns the whole channel round", v(149, 440) == 255 && v(750, 440) == 0 && d.undoLabel == "Flip Horizontal", "\(v(149, 440)) \(v(750, 440))")
        d.beginFreeTransform(mode: .warp)
        check("Warp says it can't", session.alert != nil && !d.transformState.isActive)
        session.alert = nil
        check("the picture is untouched", d.document.layers == picture)
        session.background = colour; session.tool = .brush
    }

    private func filters(_ d: DocumentModel) async {
        for t in ["Vibrance…", "Hue/Saturation…", "Color Balance…", "Desaturate", "Match Color…"] where item("Image", "Adjustments", t) != nil {
            check("dimmed on an alpha channel: \(t)", item("Image", "Adjustments", t)?.isEnabled == false)
        }
        for t in ["Levels…", "Curves…", "Invert"] { check("not dimmed: \(t)", item("Image", "Adjustments", t)?.isEnabled == true) }
        await PSHarness.press("cmd+i"); await settle(d)
        check("⌘I inverts the channel", value(d, 0, 20, 300) < 20 && value(d, 0, 880, 300) > 235 && d.undoLabel == "Invert" && d.document.layers.count == layers(d), "\(value(d, 0, 20, 300)) \(d.undoLabel ?? "-")")
        d.newChannel(name: "Edge"); await pause(200)
        d.setSelection(box(0, 0, 450, 600), op: .replace, label: "Select")
        d.fillSelection(.white)
        d.setSelection(nil, op: .replace, label: "Deselect")
        await settle(d)
        let n = d.document.savedSelections.count - 1, hard = value(d, n, 440, 300)
        SmartFilterDialog.open(.gaussianBlur, in: d, values: ["radius": 20])
        await settle(d)
        check("Gaussian Blur opens on the channel", SmartFilterDialog.current != nil && ChannelPreview.shared.live != nil)
        if let folder { SmartFilterDialog.current?.snapshot(to: folder.appendingPathComponent("blur.png")) }
        let live = over(d, 452, 300)
        check("and shows on the canvas before OK", (live[safe: 0] ?? 0) > 60 && (live[safe: 0] ?? 0) < 190 && value(d, n, 452, 300) == 0, "\(live)")
        SmartFilterDialog.current?.commit()
        await settle(d)
        check("OK blurs the channel, one step", hard == 255 && near(value(d, n, 450, 300), 128, 12) && d.undoLabel == "Gaussian Blur" && d.activeLayer?.filters.isEmpty == true,
              "\(value(d, n, 440, 300)) \(value(d, n, 450, 300)) \(d.undoLabel ?? "-")")
        check("the overlay's live edit is over", ChannelPreview.shared.live == nil)
        await PSHarness.press("cmd+z"); await settle(d)
        check("⌘Z", value(d, n, 440, 300) == 255 && value(d, n, 452, 300) == 0)
        SmartFilterDialog.open(.gaussianBlur, in: d, values: ["radius": 20]); await pause(400)
        let undo = d.undoLabel
        SmartFilterDialog.current?.cancel(); await settle(d)
        check("Cancel changes nothing", value(d, n, 452, 300) == 0 && d.undoLabel == undo && SmartFilterDialog.current == nil)
        d.applyLastFilter(); await settle(d)
        check("Last Filter runs on it", near(value(d, n, 450, 300), 128, 12), "\(value(d, n, 450, 300))")
        await PSHarness.press("cmd+l"); await pause(500)
        check("⌘L opens Levels for the channel", ChannelAdjustment.current != nil && PSDialog.isOpen)
        save(sheet?.contentView, "levels.png")
        var l = Levels(); l.rgb.outWhite = 100
        ChannelAdjustment.current?.adjustment = .levels(l)
        await settle(d)
        check("it shows as it's set", near(over(d, 50, 300), [100, 100, 100], 4), "\(over(d, 50, 300)) \(ChannelPreview.shared.tick) \(String(describing: ChannelsPicture.shown?.key.tick))")
        ChannelAdjustment.current?.finish(true); await settle(d)
        check("OK changes the channel, with no new layer", near(value(d, n, 50, 300), 100, 2) && d.undoLabel == "Levels" && d.document.layers.count == layers(d), "\(value(d, n, 50, 300)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+shift+l"); await settle(d)
        check("Auto Tone stretches it", value(d, n, 50, 300) >= 253 && d.undoLabel == "Auto Tone", "\(value(d, n, 50, 300)) \(d.undoLabel ?? "-")")
        d.deleteSelectedChannels(); await settle(d)
    }
    private var sceneLayers = 0
    private func layers(_ d: DocumentModel) -> Int { if sceneLayers == 0 { sceneLayers = d.document.layers.count }; return sceneLayers }

    private func partial(_ d: DocumentModel) async {
        await click(0)
        let was = d.document
        await PSHarness.press("cmd+3"); await pause(200)
        session.tool = .brush; session.foreground = .white; session.background = .black; session.brushSize = 60
        await stroke(d, [CGPoint(x: 700, y: 500), CGPoint(x: 800, y: 500)])
        check("the Brush with Red selected changes only red", near(pixel(d, 750, 500), [255, 120, 220]) && near(pixel(d, 750, 300), Self.right), "\(pixel(d, 750, 500))")
        check("in the same layer, one step, Red still selected", d.document.layers.count == was.layers.count && d.undoLabel == "Brush Tool" && d.partialColors == .red, "\(d.channels)")
        check("the canvas shows Red white there", near(canvas(d, 750, 500), [255, 255, 255]), "\(canvas(d, 750, 500))")
        session.tool = .eraser
        await stroke(d, [CGPoint(x: 700, y: 500), CGPoint(x: 800, y: 500)])
        check("the Eraser paints red with the background colour and keeps the pixels", near(pixel(d, 750, 500), [0, 120, 220]) && pixel(d, 750, 500)[safe: 3] == 255, "\(pixel(d, 750, 500))")
        d.setSelection(box(500, 50, 100, 100), op: .replace, label: "Select")
        await PSHarness.press("opt+delete"); await settle(d)
        check("⌥Delete fills only red", near(pixel(d, 550, 100), [255, 120, 220]), "\(pixel(d, 550, 100))")
        await PSHarness.press("delete"); await settle(d)
        check("Delete makes only red the background's", near(pixel(d, 550, 100), [0, 120, 220]), "\(pixel(d, 550, 100))")
        await PSHarness.press("cmd+d")
        session.tool = .gradient; session.foreground = RGB(0, 0, 1); session.background = RGB(0, 0, 1)
        await stroke(d, [CGPoint(x: 100, y: 300), CGPoint(x: 450, y: 300), CGPoint(x: 800, y: 300)])
        check("a blue gradient on Red is its grey, as the Brush's would be", near(pixel(d, 750, 300), [18, 120, 220]) && d.undoLabel == "Gradient Tool", "\(pixel(d, 750, 300))")
        await PSHarness.press("cmd+z")
        await PSHarness.press("cmd+4"); await pause(200)
        SmartFilterDialog.open(.gaussianBlur, in: d, values: ["radius": 20]); await pause(300)
        SmartFilterDialog.current?.commit(); await settle(d)
        let e = pixel(d, 450, 300)
        check("a filter on Green blurs only green", near(e[safe: 1] ?? -1, 90, 6) && (near(e[safe: 0] ?? -1, 40, 4) || near(e[safe: 0] ?? -1, 200, 4)), "\(e)")
        await PSHarness.press("cmd+z")
        await partialMoves(d)
        await partialRetouch(d)
        await PSHarness.press("cmd+i"); await settle(d)
        check("⌘I inverts only green", near(pixel(d, 100, 100), [200, 195, 30]) && d.partialColors == .green, "\(pixel(d, 100, 100)) \(d.channels)")
        check("dimmed with Green selected: Hue/Saturation", item("Image", "Adjustments", "Hue/Saturation…")?.isEnabled == false)
        session.tool = .move
        let now = d.document
        await click(4, .shift)
        session.tool = .brush
        await stroke(d, [CGPoint(x: 300, y: 300), CGPoint(x: 350, y: 300)])
        check("Green and an alpha channel together are refused", d.mixesChannels && session.alert != nil && d.document == now, "\(d.channels)")
        session.alert = nil
        await click(0)
        check("RGB again", d.channels.isDefault, "\(d.channels)")
    }

    /// Move, the arrow keys, Free Transform and Flip with Green selected. The scene's left half is
    /// 200/60/30 and its right half 40/120/220 or so (x = 450 between them).
    private func partialMoves(_ d: DocumentModel) async {
        let was = d.document
        let left = pixel(d, 100, 100), right = pixel(d, 750, 100), cut = pixel(d, 550, 100)       // (red was deleted there)
        func green(_ p: [Int], _ base: [Int], _ g: Int) -> Bool { near(p, [base[0], g, base[2]]) }
        session.tool = .move; session.alert = nil; session.background = .white
        d.setSelection(box(500, 50, 100, 100), op: .replace, label: "Select")
        var shown: [Int] = []
        whileDown = { shown = self.canvas(d, 250, 100) }
        await stroke(d, [CGPoint(x: 550, y: 100), CGPoint(x: 400, y: 100), CGPoint(x: 250, y: 100)], onPicture: true); await settle(d)
        check("the Move tool moves only green", session.alert == nil && green(pixel(d, 250, 100), left, right[1]) && green(pixel(d, 550, 100), cut, 255) && near(pixel(d, 250, 300), left),
              "\(session.alert ?? "") \(pixel(d, 250, 100)) \(pixel(d, 550, 100)) of \(left) \(right)")
        check("and showed it, the channel in grey, before the button came up", near(shown, [right[1], right[1], right[1]]), "\(shown)")
        check("in the same layer, one step, the selection with it", d.undoLabel == "Move" && d.document.layers.count == was.layers.count && d.selectionContains(CGPoint(x: 250, y: 100))
              && !d.selectionContains(CGPoint(x: 550, y: 100)) && d.partialColors == .green, "\(d.undoLabel ?? "-") \(d.document.layers.count)")
        await stroke(d, [CGPoint(x: 250, y: 100), CGPoint(x: 250, y: 200), CGPoint(x: 250, y: 300)]); await settle(d)
        check("dragged again, it leaves what was there", near(pixel(d, 250, 100), left) && green(pixel(d, 250, 300), left, right[1]), "\(pixel(d, 250, 100)) \(pixel(d, 250, 300))")
        await PSHarness.press("cmd+z"); await PSHarness.press("cmd+z"); await settle(d)
        check("⌘Z twice takes it back", d.document == was)
        await PSHarness.press("shift+right"); NudgeBurst.finish(d); await settle(d)
        check("⇧→ nudges it 10 px", green(pixel(d, 505, 100), cut, 255) && near(pixel(d, 550, 100), cut) && d.undoLabel == "Nudge", "\(pixel(d, 505, 100)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        // Free Transform: the piece at half its width
        d.beginFreeTransform(); await pause(200)
        check("Free Transform boxes the selection", d.transformState.session.map { near(Int($0.box.width), 100, 1) } == true, session.alert ?? "-")
        if var t = d.transformState.session {
            t.box = TransformBox(rect: CGRect(x: 500, y: 50, width: 50, height: 100))
            d.transformState.session = t; d.applyTransformBox()
        }
        d.commitTransform(); await settle(d)
        check("and leaves the background's green beside it", near(pixel(d, 520, 100), cut) && green(pixel(d, 580, 100), cut, 255) && d.undoLabel == "Free Transform", "\(pixel(d, 520, 100)) \(pixel(d, 580, 100))")
        await PSHarness.press("cmd+z"); await settle(d)
        await PSHarness.press("cmd+d")
        // nothing selected: the whole channel
        d.flipSelected(horizontal: true); await settle(d)
        check("Flip Horizontal turns all of green round", green(pixel(d, 100, 100), left, right[1]) && green(pixel(d, 750, 100), right, left[1]) && d.undoLabel == "Flip Horizontal",
              "\(pixel(d, 100, 100)) \(pixel(d, 750, 100)) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await settle(d)
        await stroke(d, [CGPoint(x: 300, y: 300), CGPoint(x: 350, y: 300), CGPoint(x: 400, y: 300)]); await settle(d)
        check("a drag moves all of it, white behind it", green(pixel(d, 50, 100), left, 255) && green(pixel(d, 530, 200), right, left[1]) && near(pixel(d, 750, 100), right),
              "\(pixel(d, 50, 100)) \(pixel(d, 530, 200))")
        await PSHarness.press("cmd+z"); await settle(d)
        check("and ⌘Z", d.document == was && session.alert == nil, session.alert ?? "-")
        session.background = .black
    }

    /// The retouching tools with Green selected: over the edge between the halves, or copied across it.
    private func partialRetouch(_ d: DocumentModel) async {
        let was = d.document, active = d.selectedLayerIDs
        let left = pixel(d, 100, 100), right = pixel(d, 750, 100)
        func back() async {
            for _ in 0..<4 where d.document != was { await PSHarness.press("cmd+z"); await settle(d) }
            d.selectedLayerIDs = active
        }
        func only(_ p: [Int], _ base: [Int], by: Int = 4) -> Bool { near(p[0], base[0], 3) && near(p[2], base[2], 3) && abs(p[1] - base[1]) >= by }
        session.brushSize = 60; session.brushHardness = 100; session.brushOpacity = 100; session.alert = nil
        for t in [PSTool.dodge, .burn] {
            session.tool = t
            await stroke(d, [CGPoint(x: 700, y: 300), CGPoint(x: 800, y: 300)]); await settle(d)
            check("the \(t.shortName) changes only green", only(pixel(d, 750, 300), right) && session.alert == nil, "\(pixel(d, 750, 300)) of \(right) \(session.alert ?? "")")
            let n = d.document.layers.count
            await stroke(d, [CGPoint(x: 700, y: 400), CGPoint(x: 800, y: 400)]); await settle(d)
            check("on one layer of its own", n == was.layers.count + 1 && d.document.layers.count == n && d.activeLayer?.advancedBlending?.channels == .green, "\(d.document.layers.count)")
            await back()
        }
        session.tool = .blur; PixelBrushSettings.shared.setStrength(.blur, 100)
        await stroke(d, [CGPoint(x: 450, y: 280), CGPoint(x: 450, y: 320)]); await settle(d)
        let e = pixel(d, 448, 300)
        check("the Blur tool too", only(e, left) || only(e, right), "\(e) of \(left) \(right)")
        await back()
        session.tool = .cloneStamp
        await stroke(d, [CGPoint(x: 750, y: 300)], .option)
        await stroke(d, [CGPoint(x: 200, y: 300), CGPoint(x: 240, y: 300)]); await settle(d)
        check("the Clone Stamp copies only green", near(pixel(d, 220, 300), [left[0], right[1], left[2]]) && d.document.layers.count == was.layers.count + 1,
              "\(pixel(d, 220, 300)) \(session.alert ?? "")")
        await back()
        session.tool = .brush; session.foreground = .white
        await stroke(d, [CGPoint(x: 700, y: 300), CGPoint(x: 800, y: 300)]); await settle(d)
        let painted = pixel(d, 750, 300), source = d.historyBrushSource
        d.historyBrushSource = DocumentModel.BrushSource(label: "Before", document: was, snapshotID: nil)
        session.tool = .historyBrush; session.brushFlow = 100
        await stroke(d, [CGPoint(x: 740, y: 300), CGPoint(x: 760, y: 300)]); await settle(d)
        check("the History Brush brings green back", near(painted, [right[0], 255, right[2]]) && near(pixel(d, 750, 300), right) && d.undoLabel == "History Brush", "\(painted) \(pixel(d, 750, 300)) \(session.alert ?? "")")
        d.historyBrushSource = source
        await back()
        session.tool = .sponge
        await stroke(d, [CGPoint(x: 700, y: 300), CGPoint(x: 800, y: 300)])
        check("the Sponge needs them all", session.alert != nil && d.document == was, session.alert ?? "-")
        session.alert = nil
        check("the picture is as it was", d.document == was && d.partialColors == .green)
    }

    private func clipboard(_ d: DocumentModel) async {
        await click(4)
        let first = value(d, 0, 100, 300)
        await PSHarness.press("cmd+a"); await PSHarness.press("cmd+c"); await PSHarness.press("cmd+d"); await pause(300)
        d.newChannel(name: "Pasted"); await pause(200)
        await PSHarness.press("cmd+v"); await settle(d)
        let n = d.document.savedSelections.count - 1
        check("copy and paste from channel to channel", near(value(d, n, 100, 300), first, 1) && near(value(d, n, 800, 300), value(d, 0, 800, 300), 1) && d.undoLabel == "Paste" && first != 0,
              "\(value(d, n, 100, 300)) \(first) \(d.undoLabel ?? "-")")
        await PSHarness.press("cmd+z"); await PSHarness.press("cmd+z"); await settle(d)
        check("two undos", d.document.savedSelections.count == n)
        d.select(d.activeLayerID.map { [$0] } ?? [])
        check("a layer brings the picture back", d.channels.isDefault)
    }

    private func masks(_ d: DocumentModel) async {
        d.setSelection(box(0, 0, 450, 600), op: .replace, label: "Select")
        PSShortcutActions.perform("layerMask.revealSelection"); await settle(d)
        check("the layer's mask has a row", d.channelRows.map(d.channelName)[safe: 4] == "Halves Mask", "\(d.channelRows.map(d.channelName))")
        await click(4)
        check("a click targets the mask", d.targetsMask && d.channelSelected(d.channelRows[4]) && !d.channelSelected(.composite))
        save(panel?.contentView, "panel-mask.png")
        await eye(0)
        await settle(d)
        await click(4, .command)
        check("⌘-click loads it", selected(d, 100, 100) == 255 && selected(d, 800, 100) == 0)
        await click(0)
        check("RGB targets the layer", !d.targetsMask && d.channelSelected(.composite))
        await PSHarness.press("q"); await settle(d)
        check("Quick Mask has a row, selected", d.quickMask && d.channelRows.contains(.quickMask) && d.channelSelected(.quickMask))
        save(panel?.contentView, "panel-quickmask.png")
        await click(0)
        check("RGB leaves Quick Mask", !d.quickMask && d.channelSelected(.composite))
        d.setSelection(nil, op: .replace, label: "Deselect")
        d.deleteMask()
    }

    private func files(_ d: DocumentModel) async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("channels-\(UUID().uuidString).psd")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try PSDExport.write(d.document, renderer: d.renderer, to: url)
            let there = DocumentPackage(directory: url.deletingPathExtension())
            defer { try? FileManager.default.removeItem(at: there.directory) }
            let back = (document: try PSDImport.read(url, into: there).document, package: there)
            check("a PSD keeps the alpha channels", back.document.savedSelections.map(\.name) == d.document.savedSelections.map(\.name), "\(back.document.savedSelections.map(\.name))")
            let a = DocumentChannels.values(back.document.savedSelections[0], in: back.document, package: back.package)
            let b = DocumentChannels.values(d.document.savedSelections[0], in: d.document, package: d.package)
            check("value for value", a.pixels == b.pixels)
        } catch { check("a PSD keeps the alpha channels", false, "\(error)") }
    }

    /// 16 Bits/Channel: a wide feather saved as a channel, and one filled through it, have more than 256 greys.
    private func sixteenBits(_ d: DocumentModel) async {
        func greys(_ id: UUID?) -> Int {
            guard let s = id.flatMap(d.document.alpha) else { return 0 }
            return Set(DocumentChannels.values(s, in: d.document, package: d.package).deep ?? []).count
        }
        d.setBitDepth(16); await settle(d)
        check("16 Bits/Channel", d.document.canvas.bitDepth == 16 && d.package.deepMasks)
        d.setSelection(box(0, 0, 450, 600), op: .replace, label: "Select")
        await d.modifySelectionNow(.feather(100))
        let soft = d.saveSelectionAsChannel(name: "Soft")
        check("a feathered selection keeps its steps in a channel", greys(soft) > 400, "\(greys(soft))")
        let fresh = d.newChannel(name: "Filled")
        await settle(d)
        session.foreground = .white
        await PSHarness.press("opt+delete"); await settle(d)
        check("and so does a fill through it", greys(fresh) > 400, "\(greys(fresh))")
        d.setSelection(nil, op: .replace, label: "Deselect")
        session.tool = .brush
        await stroke(d, [CGPoint(x: 700, y: 300), CGPoint(x: 800, y: 300)])
        let v = fresh.flatMap(d.document.alpha).map { DocumentChannels.values($0, in: d.document, package: d.package) }
        check("the brush paints on it", v.map { $0.pixels[300 * $0.width + 750] == 255 && $0.pixels[590 * $0.width + 890] == 0 } == true)
        check("the rest keeps its steps", greys(fresh) > 400, "\(greys(fresh))")
        await PSHarness.press("cmd+z"); await settle(d)
        await PSHarness.press("cmd+2")
        d.setBitDepth(8); await settle(d)
        check("back to 8 Bits/Channel, the channels have 8", !d.package.deepMasks && greys(soft) == 0)
        await PSHarness.press("cmd+z"); await settle(d)
        check("undo brings the 16 bits back", d.package.deepMasks && greys(soft) > 400, "\(greys(soft))")
        session.foreground = .black
    }

    private func grey(_ d: DocumentModel) async {
        await PSHarness.press("cmd+3"); await pause(200)
        d.change(label: "Grayscale") { $0.canvas.colorSpace = .workingGray }
        await settle(d)
        check("a Grayscale document has Gray and the alpha channels", d.channelRows.map(d.channelName) == ["Gray"] + d.document.savedSelections.map(\.name) && d.channels.isDefault, "\(d.channelRows.map(d.channelName)) \(d.channels)")
        save(panel?.contentView, "panel-gray.png")
        await PSHarness.press("cmd+3"); await pause(300)
        check("⌘3 is its first alpha channel", d.targetsAlpha && d.channels.alpha == d.document.savedSelections.first?.id)
        session.tool = .brush; session.foreground = .white
        await stroke(d, [CGPoint(x: 850, y: 550), CGPoint(x: 880, y: 550)])
        check("painting it works there too", value(d, 0, 865, 550) == 255, "\(value(d, 0, 865, 550))")
        await PSHarness.press("cmd+z"); await PSHarness.press("cmd+z"); await settle(d)
        check("back in RGB, the channel stays selected", !d.document.canvas.isGray && d.targetsAlpha, "\(d.channels)")
        await PSHarness.press("cmd+2")
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
