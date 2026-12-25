import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`: Image ▸ Mode's print modes through the menu bar, the questions, the panels and
/// the canvas with real mouse and key events. Prints PASS or FAIL per check.
/// `--ps-modes-png <folder>`: with it, saves pictures of the document, the dialogs and the window.
/// Run it with `--new-doc 900x600:white`.
@MainActor final class ModesSuite {
    let session = DocumentSession.shared
    let folder: URL?
    private(set) var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard a.contains("--ps-modes-suite") else { return }
        let s = ModesSuite(folder: PSHarness.value(a, "--ps-modes-png").map { URL(fileURLWithPath: $0) })
        await s.menusStayQuiet()
        await s.cmyk()
        await s.lab()
        await s.spots()
        await s.special()
        await s.float()
        await s.keeps(lab: false)
        await s.keeps(lab: true)
        print("modes suite: \(s.passed) passed, \(s.failed) failed")
    }

    init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }

    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Menus, questions, pixels

    /// Until the canvas shows the document as it is.
    func settle(_ d: DocumentModel) async {
        await pause(300)
        for _ in 0..<600 where CanvasContextMenuProbe.canvas(d)?.isRendering == true { await pause(50) }
        await pause(150)
    }

    /// What the canvas shows (0…255), every `step` px of the document.
    func seen(_ d: DocumentModel, step: Int = 20) -> [(x: Int, y: Int, c: [Int])] {
        guard let v = CanvasContextMenuProbe.canvas(d), let img = v.snapshotImage(), let data = img.dataProvider?.data as Data? else { return [] }
        let b = CGFloat(img.width) / v.bounds.width, c = d.document.canvas
        var out: [(x: Int, y: Int, c: [Int])] = []
        for y in stride(from: step / 2, to: c.height, by: step) { for x in stride(from: step / 2, to: c.width, by: step) {
            let p = v.mapping.toView(CGPoint(x: x, y: y)), i = Int(p.y * b) * img.bytesPerRow + Int(p.x * b) * 4
            if p.x >= 0, p.y >= 0, i >= 0, i + 3 < data.count, Int(p.x * b) < img.width { out.append((x, y, (0..<3).map { Int(data[data.startIndex + i + $0]) })) }
        } }
        return out
    }
    func at(_ d: DocumentModel, _ x: Int, _ y: Int) -> [Int] { seen(d, step: 10).min { hypot(Double($0.x - x), Double($0.y - y)) < hypot(Double($1.x - x), Double($1.y - y)) }?.c ?? [] }

    func item(_ path: String...) -> NSMenuItem? {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for title in path {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            hit = m.items.first { $0.title == title }
            menu = hit?.submenu
        }
        return hit
    }

    func choose(_ i: NSMenuItem?) async {
        if let i, let m = i.menu { m.performActionForItem(at: m.index(of: i)) }
        await pause(500)
    }

    var sheet: NSWindow? { NSApp.windows.compactMap(\.attachedSheet).first }
    var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) } }

    /// Return or Escape in the open question.
    func key(_ code: UInt16, _ chars: String) async {
        guard let w = sheet else { return }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            await pause(80)
        }
        await pause(700)
    }

    /// The composite as shown: 8-bit sRGB.
    func pixels(_ d: DocumentModel) -> [UInt8] {
        let c = d.document.canvas
        guard let cg = d.renderer.cgImage(d.renderer.render(d.document, scale: 1).cropped(to: CGRect(x: 0, y: 0, width: c.width, height: c.height)), colorSpace: .sRGB),
              let data = cg.dataProvider?.data as Data? else { return [] }
        var out: [UInt8] = []
        for y in 0..<cg.height {
            let row = data.startIndex + y * cg.bytesPerRow
            out += data[row..<(row + cg.width * 4)]
        }
        return out
    }

    func save(_ d: DocumentModel, _ name: String) {
        guard let folder, let cg = d.renderer.cgImage(d.renderer.render(d.document, scale: 1), colorSpace: .sRGB) else { return }
        try? DocumentPackage.writePNG(cg, to: folder.appendingPathComponent(name))
    }

    func save(_ v: NSView?, _ name: String) {
        guard let folder, let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    /// Opens a sheet, takes its picture and closes it.
    func picture(_ s: PSSheet, _ name: String) async {
        session.sheet = s
        await pause(800)
        save(sheet?.contentView, name)
        session.sheet = nil
        await pause(400)
    }

    /// The Color Picker opened and closed with Return leaves the foreground as it was, inks and all.
    func pickerKeeps(_ c: RGB, _ name: String) async {
        session.foreground = c
        let was = session.foreground
        session.sheet = .colorPicker(foreground: true)
        await pause(800)
        save(sheet?.contentView, name)
        await key(36, "\r")
        check("OK in the Color Picker keeps the colour's own numbers", session.sheet == nil && session.foreground.ink != nil && session.foreground.ink == was.ink, "\(String(describing: session.foreground.ink))")
        session.sheet = nil
        await pause(300)
    }

    /// A drag on the canvas with real mouse events (canvas px).
    func stroke(_ d: DocumentModel, _ pts: [CGPoint]) async {
        guard let v = CanvasContextMenuProbe.canvas(d), let w = v.window else { return check("the canvas is in a window", false) }
        for (i, p) in pts.enumerated() {
            var types: [NSEvent.EventType] = [i == 0 ? .leftMouseDown : .leftMouseDragged]
            if i == pts.count - 1 { types.append(.leftMouseUp) }
            for t in types {
                if let e = NSEvent.mouseEvent(with: t, location: v.convert(v.mapping.toView(p), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
                await pause(40)
            }
        }
        await pause(500)
    }

    /// Every hue as pixels, type, a styled shape, a Vibrance and a Levels layer.
    func scene(_ d: DocumentModel, _ word: String) {
        var px = [UInt8](repeating: 255, count: 900 * 600 * 4)
        for y in 0..<600 { for x in 0..<900 {
            let i = (y * 900 + x) * 4
            let c = PSColorMath.rgb(h: Double(x) / 900, s: 1 - Double(y) / 1200, b: 1 - Double(y) / 900)
            px[i] = UInt8(c.r * 255); px[i + 1] = UInt8(c.g * 255); px[i + 2] = UInt8(c.b * 255)
        } }
        let all = SelectionMatte(width: 900, height: 600, fill: 1), pkg = d.package, bitmap = RGBABitmap(width: 900, height: 600, pixels: px)
        d.change(label: "Scene") { doc in
            _ = try? RefineEdgeDocument.newPixelLayer(bitmap, matte: all, asMask: false, name: "Hues", above: nil, in: &doc, package: pkg)
            var r = TextRun(word); r.size = 150; r.color = RGB(1, 0.2, 0.1)
            doc.layers.append(DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: 450, y: 200))), name: "Type"))
            var shape = DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 220, height: 160)), fill: FillContent(.solid(RGB(0.1, 0.3, 0.9))),
                                                     transform: LayerTransform(x: 250, y: 430))), name: "Shape")
            var line = StyleStroke(); line.width = 12; line.color = RGB(1, 0.85, 0)
            shape.styles = [.stroke(line), LayerStyleKind.dropShadow.defaultStyle]
            doc.layers.append(shape)
            var v = VibranceAdjust(); v.vibrance = 30
            doc.layers.append(DocLayer(.adjustment(.vibrance(v)), name: "Vibrance 1"))
            var l = Levels(); l.rgb.gamma = 1.1
            doc.layers.append(DocLayer(.adjustment(.levels(l)), name: "Levels 1"))
        }
        if let l = d.document.layers.first(where: { $0.name == "Hues" }) { d.select([l.id]) }
    }

    func modeItem(_ t: String) -> NSMenuItem? { item("Image", "Mode", t) }

    // MARK: CMYK Color

    private func inks(_ d: DocumentModel, _ x: Double, _ y: Double) -> [Double] {
        DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: y), size: 3)?.ink?.values.map { ($0 * 1000).rounded() / 10 } ?? []
    }

    func cmyk() async {
        guard let d = session.active else { return check("a document is open", false) }
        scene(d, "CMYK")
        await pause(300)
        let start = d.document
        check("Image ▸ Mode ticks RGB Color alone", modeItem("RGB Color")?.state == .on && modeItem("CMYK Color")?.state == .off && modeItem("Grayscale")?.state == .off)

        // Gamut Warning before the conversion
        let view = PSViewOptions.shared
        view.proofSetup = .cmyk; view.gamutWarning = true
        await settle(d)
        func marked(_ rows: Range<Int>) -> Double {
            let s = seen(d).filter { rows.contains($0.y) }
            return Double(s.filter { $0.c[0] > 245 && $0.c[1] < 12 && abs($0.c[2] - 217) < 12 }.count) / Double(max(s.count, 1))
        }
        let top = marked(0..<150), foot = marked(450..<600)
        check("Gamut Warning marks the bright hues, and few of the dark ones", top > 0.95 && foot < 0.6, "\(top) \(foot)")
        save(window?.contentView, "cmyk-gamut-warning.png")
        view.gamutWarning = false; view.proofSetup = .photo

        // the questions
        await choose(modeItem("CMYK Color"))
        check("CMYK Color asks about the Vibrance layer", sheet != nil && d.document == start)
        save(sheet?.contentView, "cmyk-flatten-question.png")
        await key(53, "\u{1b}")
        check("Escape leaves the document in RGB", sheet == nil && d.document == start)
        await choose(modeItem("CMYK Color"))
        if let a = ColorModeCommand.answer { a(false) }                        // Don't Flatten
        await pause(700)
        check("then says which profile", sheet != nil && d.document == start)
        save(sheet?.contentView, "cmyk-profile-notice.png")
        await key(36, "\r")
        check("OK converts", sheet == nil && d.document.canvas.isCMYK, d.document.canvas.modeLabel)
        check("the tab says CMYK/8", d.document.canvas.modeLabel == "CMYK/8", d.document.canvas.profileStatusLabel)
        check("the tick moved", modeItem("RGB Color")?.state == .off && modeItem("CMYK Color")?.state == .on)
        check("only the Vibrance layer went", d.document.layers.map(\.name) == start.layers.map(\.name).filter { $0 != "Vibrance 1" }, "\(d.document.layers.map(\.name))")
        check("one step in History", d.undoLabel == "CMYK Color", d.undoLabel ?? "-")
        await pause(700)
        save(d, "cmyk.png")
        let done = d.document
        await PSHarness.press("cmd+z")
        check("⌘Z brings RGB back", d.document == start)
        await PSHarness.press("cmd+shift+z")
        check("⇧⌘Z takes it away again", d.document == done)

        // what is dimmed
        for t in ["Vibrance…", "Exposure…", "Black & White…", "Color Lookup…", "Match Color…"] { check("dimmed: \(t)", item("Image", "Adjustments", t).map { !$0.isEnabled } ?? false) }
        for t in ["Brightness/Contrast…", "Levels…", "Curves…", "Hue/Saturation…", "Color Balance…", "Channel Mixer…", "Invert", "Selective Color…", "Equalize"] { check("not dimmed: \(t)", item("Image", "Adjustments", t)?.isEnabled == true) }
        check("Layer ▸ New Adjustment Layer", ["Vibrance…", "Exposure…", "Black & White…", "Color Lookup…"].allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == false }
              && ["Levels…", "Curves…", "Channel Mixer…", "Selective Color…"].allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == true })

        // black, painted with the mouse, is one ink
        // (a client's swatch, from their .ase)
        let ase = FileManager.default.temporaryDirectory.appendingPathComponent("photon-press-\(UUID().uuidString).ase"), swatches = SwatchesPanelModel.shared
        try? SwatchFile.write(SwatchSheet(groups: [SwatchGroup("Press", [Swatch("Press Black", InkProfile.working.color(Ink(0, 0, 0, 1)))])]), to: ase, as: .ase)
        swatches.importFiles([ase])
        try? FileManager.default.removeItem(at: ase)
        if let s = swatches.sheet.all.first(where: { $0.name == "Press Black" }) { swatches.use(s.color, background: false) }
        check("the foreground keeps 0/0/0/100", session.foreground.ink?.values == [0, 0, 0, 1], "\(String(describing: session.foreground.ink))")
        d.newPixelLayer()
        session.tool = .brush; session.brushSize = 60
        await pause(300)
        await stroke(d, [CGPoint(x: 560, y: 480), CGPoint(x: 700, y: 480), CGPoint(x: 820, y: 520)])
        check("a brush stroke is 0/0/0/100", inks(d, 700, 482) == [0, 0, 0, 100], "\(inks(d, 700, 482))")

        // the channels
        check("Channels lists CMYK and its four", d.channelRows.prefix(5).map { d.channelName($0) } == ["CMYK", "Cyan", "Magenta", "Yellow", "Black"], "\(d.channelRows.map { d.channelName($0) })")
        TypeMenuActions.showPanel(PanelID.channels)
        check("all of them selected and showing", d.channelRows.prefix(5).allSatisfy { d.channels.isSelected($0.state!) && d.channels.isShown($0.state!) })
        await settle(d)
        let dark = at(d, 700, 485)
        d.channels.toggleEye(.color(ColorChannels.eachInk[3]))
        await settle(d)
        let without = at(d, 700, 485)
        check("Black's eye takes the black away", dark.allSatisfy { $0 < 45 } && without.allSatisfy { $0 > 250 } && !d.channels.isShown(.composite), "\(dark) \(without)")
        save(window?.contentView, "cmyk-channels-window.png")
        d.channels.toggleEye(.color(ColorChannels.eachInk[3]))
        await settle(d)
        d.loadChannel(.color(ColorChannels.eachInk[3]))
        let picked = d.selection.map { DocumentSelection.value($0, at: CGPoint(x: 700, y: 482), canvas: d.document.size, rasters: d.selectionRasters) }
        d.loadChannel(.color(ColorChannels.eachInk[2]))
        let yellow = d.selection.map { DocumentSelection.value($0, at: CGPoint(x: 700, y: 482), canvas: d.document.size, rasters: d.selectionRasters) }
        check("Black loads as a selection of its own (ink is not selected)", (picked ?? 1) < 0.02 && (yellow ?? 0) > 0.98, "\(String(describing: picked)) \(String(describing: yellow))")
        d.setSelection(nil, label: "Deselect")
        TypeMenuActions.showPanel(PanelID.info)
        await pause(700)
        InfoPointer.shared.read(d, at: CGPoint(x: 700, y: 482))
        check("Info reads the inks", InfoPointer.shared.sample?.ink.map { $0.k > 0.99 && $0.c < 0.005 } ?? false)
        ColorPanelModel.shared.chosen = .cmyk
        TypeMenuActions.showPanel(PanelID.colorPicker)
        d.newAdjustmentLayer(.levels)
        await pause(900)
        InfoPointer.shared.read(d, at: CGPoint(x: 700, y: 482))
        await pause(300)
        save(window?.contentView, "cmyk-window.png")
        d.undo()
        await pickerKeeps(InkProfile.working.color(Ink(0, 0, 0, 1)), "cmyk-color-picker.png")
        await picture(.exportAs, "cmyk-export.png")
        await picture(.newDocument, "new-document.png")

        // 16 bits, a PSD and back
        d.setBitDepth(16)
        check("CMYK/16", d.document.canvas.modeLabel == "CMYK/16" && inks(d, 700, 482) == [0, 0, 0, 100], "\(inks(d, 700, 482))")
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer), let pkg = try? DocumentPackage.newUntitled(),
           let back = try? PSDImport.read(data: data, into: pkg).document {
            let r = DocumentRenderer(package: pkg)
            let i = DocInfo.sample(back, renderer: r, at: CGPoint(x: 700, y: 482), size: 1)?.ink?.values ?? []
            check("a PSD in colour mode CMYK, opened with its layers and inks", Array(data[24..<26]) == [0, 4] && back.canvas.modeLabel == "CMYK/16"
                  && back.layers.map(\.name) == d.document.layers.map(\.name) && i.count == 4 && i[0] < 0.001 && i[3] > 0.999, "\(back.canvas.modeLabel) \(i)")
        } else { check("a PSD in colour mode CMYK, opened with its layers and inks", false) }

        // back to RGB
        let last = pixels(d)
        await choose(modeItem("RGB Color"))
        check("RGB Color asks about flattening", sheet != nil)
        await key(36, "\r")
        let rgb = pixels(d)
        check("Return flattens and converts", sheet == nil && d.document.canvas.modeLabel == "RGB/16" && d.document.layers.count == 1, d.document.canvas.modeLabel)
        check("and looks the same", last.count == rgb.count && zip(last, rgb).allSatisfy { abs(Int($0) - Int($1)) <= 2 })

        session.newDocument(width: 300, height: 200, ppi: 300, background: .white, color: .white, colorSpace: .workingCMYK, bitDepth: 8, name: "Print")
        await pause(300)
        check("New Document in CMYK", session.active.map { $0.id != d.id && $0.document.canvas.modeLabel == "CMYK/8" && inks($0, 10, 10) == [0, 0, 0, 0] } ?? false)
    }
}
