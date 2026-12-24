import AppKit
import PhotonCore
import SwiftUI

/// `--ps-grayscale-suite`: Image ▸ Mode ▸ Grayscale and back, through the menu bar, the questions'
/// buttons and the canvas with real mouse and key events. Prints PASS or FAIL per check.
/// `--ps-grayscale-png <folder>`: with it, saves pictures of the document, the questions, the Color
/// Picker, New Document and the window.
@MainActor final class GrayscaleSuite {
    let session = DocumentSession.shared
    let folder: URL?
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard a.contains("--ps-grayscale-suite") else { return }
        await GrayscaleSuite(folder: PSHarness.value(a, "--ps-grayscale-png").map { URL(fileURLWithPath: $0) }).run()
    }

    init(folder: URL?) {
        self.folder = folder
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }

    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Menus, buttons, pixels

    /// The menu bar's item at `path`, its menu brought up to date as opening it does.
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
        await pause(500)
    }

    private var sheet: NSWindow? { NSApp.windows.compactMap(\.attachedSheet).first }

    /// Clicks the open question's button with the mouse.
    private func click(_ title: String) async -> Bool {
        // where they are from the question's right edge
        guard let w = sheet, let x = ["Discard": 55, "Flatten": 54, "Don't Flatten": 146, "Cancel": 238][title], let width = w.contentView?.bounds.width else { return false }
        let p = NSPoint(x: width - CGFloat(x), y: 32)
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) else { return false }
            NSApp.postEvent(e, atStart: false)
            await pause(80)
        }
        await pause(700)
        return true
    }

    /// Return or Escape in the open question.
    private func key(_ code: UInt16, _ chars: String) async {
        guard let w = sheet else { return }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            await pause(80)
        }
        await pause(700)
    }

    /// The composite as shown: 8-bit sRGB.
    private func pixels(_ d: DocumentModel) -> [UInt8] {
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

    /// The widest gap between a pixel's channels.
    private func colour(_ px: [UInt8]) -> Int {
        var most = px.isEmpty ? 255 : 0
        for i in stride(from: 0, to: px.count - 3, by: 4) {
            let a = Int(px[i]), b = Int(px[i + 1]), c = Int(px[i + 2])
            most = max(most, abs(a - b), abs(b - c), abs(a - c))
        }
        return most
    }

    /// One picture, but for the last step of 255: the layers below may be composed again or come
    /// from the renderer's stored composite, which rounds differently.
    private func same(_ a: [UInt8], _ b: [UInt8]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 } }

    /// How far off two pictures are.
    private func apart(_ a: [UInt8], _ b: [UInt8]) -> String {
        guard a.count == b.count else { return "\(a.count) and \(b.count) bytes" }
        let d = zip(a, b).map { abs(Int($0) - Int($1)) }
        return "\(d.filter { $0 > 0 }.count) of \(d.count) values differ, by \(d.max() ?? 0) at most"
    }

    private func save(_ d: DocumentModel, _ name: String) {
        guard let folder, let cg = d.renderer.cgImage(d.renderer.render(d.document, scale: 1), colorSpace: .sRGB) else { return }
        try? DocumentPackage.writePNG(cg, to: folder.appendingPathComponent(name))
    }

    private func save(_ v: NSView?, _ name: String) {
        guard let folder, let v, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    // MARK: The checks

    /// A pixel layer of every hue, type, a styled shape, and two adjustment layers, one needing colour.
    private func scene(_ d: DocumentModel) {
        var px = [UInt8](repeating: 255, count: 900 * 600 * 4)
        for y in 0..<600 { for x in 0..<900 {
            let i = (y * 900 + x) * 4
            let c = PSColorMath.rgb(h: Double(x) / 900, s: 1 - Double(y) / 1200, b: 1 - Double(y) / 900)
            px[i] = UInt8(c.r * 255); px[i + 1] = UInt8(c.g * 255); px[i + 2] = UInt8(c.b * 255)
        } }
        let all = SelectionMatte(width: 900, height: 600, fill: 1), pkg = d.package, bitmap = RGBABitmap(width: 900, height: 600, pixels: px)
        d.change(label: "Scene") { doc in
            _ = try? RefineEdgeDocument.newPixelLayer(bitmap, matte: all, asMask: false, name: "Hues", above: nil, in: &doc, package: pkg)
            var r = TextRun("Grayscale"); r.size = 120; r.color = RGB(1, 0.2, 0.1)
            doc.layers.append(DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: 450, y: 200))), name: "Type"))
            var shape = DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 220, height: 160)), fill: FillContent(.solid(RGB(0.1, 0.3, 0.9))),
                                                     transform: LayerTransform(x: 250, y: 430))), name: "Shape")
            var stroke = StyleStroke(); stroke.width = 12; stroke.color = RGB(1, 0.85, 0)
            shape.styles = [.stroke(stroke), LayerStyleKind.dropShadow.defaultStyle]
            doc.layers.append(shape)
            var v = VibranceAdjust(); v.vibrance = 30
            doc.layers.append(DocLayer(.adjustment(.vibrance(v)), name: "Vibrance 1"))
            var l = Levels(); l.rgb.gamma = 1.1
            doc.layers.append(DocLayer(.adjustment(.levels(l)), name: "Levels 1"))
        }
        if let l = d.document.layers.first(where: { $0.name == "Hues" }) { d.select([l.id]) }
    }

    private func modeItem(_ t: String) -> NSMenuItem? { item("Image", "Mode", t) }

    func run() async {
        defer { print("grayscale suite: \(passed) passed, \(failed) failed") }
        guard let d = session.active else { return check("a document is open", false) }
        scene(d)
        await pause(300)
        let start = pixels(d), rev = d.document
        check("the scene has colour", colour(start) > 200)
        check("Image ▸ Mode ticks RGB Color", modeItem("RGB Color")?.state == .on && modeItem("Grayscale")?.state == .off,
              "\(String(describing: modeItem("RGB Color")?.state)) \(String(describing: modeItem("Grayscale")?.state))")

        // the questions
        await choose(modeItem("Grayscale"))
        check("Grayscale asks about the adjustment layers", ColorModeCommand.answer != nil && sheet != nil)
        save(sheet?.contentView, "flatten-question.png")
        check("Cancel", await click("Cancel") && sheet == nil && d.document == rev)
        await choose(modeItem("Grayscale"))
        check("Don't Flatten goes on to the next question", await click("Don't Flatten") && sheet != nil && d.document == rev)
        save(sheet?.contentView, "discard-question.png")
        await key(53, "\u{1b}")
        check("Escape there leaves the document in RGB", sheet == nil && d.document == rev)
        await choose(modeItem("Grayscale"))
        _ = await click("Don't Flatten")
        check("Discard converts", await click("Discard") && sheet == nil && d.document.canvas.isGray)

        // the result
        let grey = pixels(d)
        check("nothing has colour", colour(grey) == 0, "\(colour(grey))")
        check("the picture is still there", Set(stride(from: 0, to: grey.count, by: 4 * 97).map { grey[$0] }).count > 40)
        check("the tab says Gray/8", d.document.canvas.modeLabel == "Gray/8" && d.document.canvas.profileStatusLabel == "Gray Gamma 2.2 (8bpc)", d.document.canvas.profileStatusLabel)
        check("the tick moved", modeItem("RGB Color")?.state == .off && modeItem("Grayscale")?.state == .on)
        check("only the Vibrance layer went", d.document.layers.map(\.name) == rev.layers.map(\.name).filter { $0 != "Vibrance 1" }, "\(d.document.layers.map(\.name))")
        save(d, "grey.png")
        check("one step in History", d.undoLabel == "Grayscale", d.undoLabel ?? "-")
        await PSHarness.press("cmd+z")
        let back = pixels(d)
        check("⌘Z brings the colour back", d.document == rev && same(back, start), "document \(d.document == rev), \(apart(back, start))")
        await PSHarness.press("cmd+shift+z")
        let again = pixels(d)
        check("⇧⌘Z takes it away again", d.document.canvas.isGray && colour(again) == 0 && same(again, grey), apart(again, grey))

        // what is dimmed
        for t in ["Hue/Saturation…", "Color Balance…", "Black & White…", "Color Lookup…", "Desaturate", "Match Color…", "Replace Color…"] {
            let i = item("Image", "Adjustments", t)
            check("dimmed: \(t)", i != nil && i?.isEnabled == false)
        }
        for t in ["Levels…", "Curves…", "Invert", "Equalize"] { check("not dimmed: \(t)", item("Image", "Adjustments", t)?.isEnabled == true) }
        check("dimmed: Auto Color", item("Image", "Auto Color")?.isEnabled == false && item("Image", "Auto Tone")?.isEnabled == true)
        let new = ["Vibrance…", "Hue/Saturation…", "Color Balance…", "Black & White…", "Photo Filter…", "Channel Mixer…", "Color Lookup…", "Selective Color…"]
        check("Layer ▸ New Adjustment Layer dims eight", new.allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == false }
              && ["Levels…", "Curves…", "Exposure…", "Gradient Map…"].allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == true })
        let count = d.document.allLayers.count
        await PSHarness.press("cmd+u")
        check("⌘U does nothing", d.document.allLayers.count == count)
        await PSHarness.press("cmd+l")
        check("⌘L adds Levels", d.document.allLayers.count == count + 1)
        d.undo()

        // painting: a red foreground is grey here
        session.foreground = RGB(1, 0, 0)
        check("the foreground colour shows its grey", session.foreground.r == session.foreground.g && session.foreground.r > 0.4 && session.foreground.r < 0.6, "\(session.foreground)")
        if let l = d.document.layers.first(where: { $0.name == "Hues" }) { d.select([l.id]) }
        session.tool = .brush; session.brushSize = 80
        await pause(300)
        let before = pixels(d)
        await stroke(d, [CGPoint(x: 560, y: 480), CGPoint(x: 700, y: 480), CGPoint(x: 820, y: 520)])
        let painted = pixels(d)
        check("a brush stroke with the mouse paints", painted != before && d.undoLabel != "Grayscale", d.undoLabel ?? "-")
        check("in grey", colour(painted) == 0, "\(colour(painted))")

        // a colour picture placed in it
        if let cg = Self.picture(), let l = try? DocumentFactory.imageLayer(for: cg, name: "Placed", canvas: d.document.canvas, into: d.package, center: CGPoint(x: 760, y: 120)) {
            d.change(label: "Place Embedded") { $0.layers.append(l) }
            check("a placed colour picture is grey", colour(pixels(d)) == 0 && pixels(d) != painted)
        } else { check("a placed colour picture is grey", false) }

        // the panels
        InfoPointer.shared.read(d, at: CGPoint(x: 640, y: 480))
        let s = InfoPointer.shared.sample
        check("Info reads one grey", s.map { abs($0.r - $0.g) < 0.002 && abs($0.g - $0.b) < 0.002 } ?? false, "\(String(describing: s))")
        TypeMenuActions.showPanel(PanelID.info)
        await pause(700)
        InfoPointer.shared.read(d, at: CGPoint(x: 640, y: 480))
        await pause(300)
        save(NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }?.contentView, "window.png")
        session.sheet = .colorPicker(foreground: true)
        await pause(700)
        save(sheet?.contentView, "color-picker.png")
        session.sheet = nil
        await pause(400)

        // 16 bits, a PSD and back
        d.setBitDepth(16)
        check("Gray/16", d.document.canvas.modeLabel == "Gray/16" && colour(pixels(d)) == 0)
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer), let pkg = try? DocumentPackage.newUntitled(),
           let back = try? PSDImport.read(data: data, into: pkg).document {
            check("a PSD in colour mode Grayscale, opened with its layers", Array(data[24..<26]) == [0, 1] && back.canvas.modeLabel == "Gray/16"
                  && back.layers.map(\.name) == d.document.layers.map(\.name), "\(back.canvas.modeLabel) \(back.layers.map(\.name))")
        } else { check("a PSD in colour mode Grayscale, opened with its layers", false) }

        // back to RGB
        let last = pixels(d)
        await choose(modeItem("RGB Color"))
        check("RGB Color asks about flattening, not colour", sheet != nil)
        await key(36, "\r")
        let rgb = pixels(d)
        check("Return flattens and converts", sheet == nil && d.document.canvas.modeLabel == "RGB/16" && d.document.layers.count == 1, d.document.canvas.modeLabel)
        check("the picture stays grey", colour(rgb) <= 1, "\(colour(rgb))")
        check("and looks the same", zip(last, rgb).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        check("one step in History", d.undoLabel == "RGB Color", d.undoLabel ?? "-")
        check("the red is back in the foreground", session.foreground == RGB(1, 0, 0), "\(session.foreground)")
        save(d, "back-in-rgb.png")

        // New Document
        session.sheet = .newDocument
        await pause(700)
        save(sheet?.contentView, "new-document.png")
        session.sheet = nil
        await pause(400)
        session.newDocument(width: 300, height: 200, ppi: 72, background: .color, color: RGB(1, 0, 0), colorSpace: .workingGray, bitDepth: 16, name: "Grey")
        await pause(300)
        if let n = session.active, n.id != d.id {
            check("New Document in Grayscale, 16 bit", n.document.canvas.modeLabel == "Gray/16" && colour(pixels(n)) == 0 && pixels(n)[0] > 100 && pixels(n)[0] < 160, "\(pixels(n).prefix(4))")
            await choose(modeItem("RGB Color"))
            check("with no adjustment layers nothing is asked", sheet == nil && n.document.canvas.modeLabel == "RGB/16")
            await choose(modeItem("Grayscale"))
            check("but colour is", sheet != nil && !n.document.canvas.isGray)
            await key(36, "\r")
            check("Return discards", n.document.canvas.modeLabel == "Gray/16")
        } else { check("New Document in Grayscale, 16 bit", false) }
    }

    /// A drag on the canvas with real mouse events (canvas px).
    private func stroke(_ d: DocumentModel, _ pts: [CGPoint]) async {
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

    private static func picture() -> CGImage? {
        guard let c = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (i, k) in [CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1), CGColor(srgbRed: 0.1, green: 0.8, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1)].enumerated() {
            c.setFillColor(k); c.fill(CGRect(x: i * 54, y: 0, width: 54, height: 120))
        }
        return c.makeImage()
    }
}
