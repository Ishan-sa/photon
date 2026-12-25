import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`, 32 Bits/Channel's part (ModesHarness.swift): the menus, the questions, HDR Toning,
/// the preview options, the exposure slider, painting, and the files.
extension ModesSuite {
    /// Return or Escape in the open adjustment window.
    private func press(_ code: UInt16, _ chars: String) async {
        guard let w = NSApp.windows.first(where: { AdjustPanel.owns($0) }) else { return check("an adjustment window is open", false) }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code), !(t == .keyDown && w.performKeyEquivalent(with: e)) { w.sendEvent(e) }   // the window never becomes key here
            await pause(60)
        }
        await pause(300)
    }
    private func light(_ d: DocumentModel, _ x: Int, _ y: Int) -> [Double] {
        DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: y))?.light.map { [$0.r, $0.g, $0.b] } ?? []
    }
    private func enabled(_ path: String...) -> Bool {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for t in path {
            menu?.delegate?.menuNeedsUpdate?(menu!); menu?.update()
            hit = menu?.items.first { $0.title == t }; menu = hit?.submenu
        }
        return hit?.isEnabled == true
    }

    func float() async {
        // a grey ramp and a colour, with a layer that goes away
        session.newDocument(width: 900, height: 600, ppi: 72, background: .color, color: RGB(0.5, 0.5, 0.5), colorSpace: .sRGB, bitDepth: 8, name: "Light")
        guard let d = session.active else { return check("a document is open", false) }
        await pause(400)
        d.change(label: "Picture") { doc in
            var disc = DocLayer(.fill(FillContent(.solid(RGB(0.9, 0.5, 0.2)))), name: "Disc")
            disc.mask = LayerMask(DocumentSelection.ellipse(CGRect(x: 330, y: 180, width: 240, height: 240), canvas: doc.size))
            doc.layers += [disc, DocLayer(.adjustment(.curves(Curves())), name: "Curves 1")]
        }
        await settle(d)
        let grey = at(d, 100, 100), steps = d.undoStack.count
        check("32-bit Preview Options is dimmed in an 8-bit document", !enabled("View", "32-bit Preview Options…"))

        // Image ▸ Mode ▸ 32 Bits/Channel asks, and Cancel changes nothing
        await choose(item("Image", "Mode", "32 Bits/Channel"))
        check("32 Bits/Channel asks about merging", sheet != nil && ColorModeCommand.answer != nil)
        save(sheet?.contentView, "float-question.png")
        await key(53, "\u{1b}"); await settle(d)
        check("Cancel leaves the document", d.document.canvas.bitDepth == 8 && d.undoStack.count == steps)
        await choose(item("Image", "Mode", "32 Bits/Channel"))
        ColorModeCommand.answer?(false); await settle(d)
        check("Don't Merge: 32 bits, the adjustment layer it doesn't have gone, one step",
              d.document.canvas.modeLabel == "RGB/32" && d.document.layers.map(\.name) == ["Background", "Disc"] && d.undoStack.count == steps + 1, "\(d.document.canvas.modeLabel) \(d.document.layers.map(\.name))")
        check("the picture looks the same", zip(at(d, 100, 100), grey).allSatisfy { abs($0 - $1) <= 1 }, "\(grey) → \(at(d, 100, 100))")

        // what's there and what isn't
        for (menu, there, not) in [("Adjustments", ["Levels…", "Exposure…", "Hue/Saturation…", "Channel Mixer…", "Photo Filter…", "HDR Toning…"], ["Brightness/Contrast…", "Vibrance…", "Threshold…", "Curves…", "Color Balance…", "Invert", "Shadows/Highlights…"])] {
            for t in there { check("\(menu) ▸ \(t) is there", enabled("Image", menu, t)) }
            for t in not { check("\(menu) ▸ \(t) is dimmed", !enabled("Image", menu, t)) }
        }
        check("Filter: Gaussian Blur, but no Camera Raw or Liquify", enabled("Filter", "Blur", "Gaussian Blur…") && !enabled("Filter", "Camera Raw Filter…") && !enabled("Filter", "Liquify…"))
        check("New Adjustment Layer: Exposure, but no Vibrance", enabled("Layer", "New Adjustment Layer", "Exposure…") && !enabled("Layer", "New Adjustment Layer", "Vibrance…"))
        check("Mode: no CMYK, Lab or Indexed", !enabled("Image", "Mode", "CMYK Color") && !enabled("Image", "Mode", "Lab Color") && !enabled("Image", "Mode", "Indexed Color…") && enabled("Image", "Mode", "Grayscale"))

        // light past white
        d.change(label: "Exposure") { $0.layers.append(DocLayer(.adjustment(.exposure({ var e = ExposureAdjust(); e.exposure = 3; return e }())), name: "Exposure 1")) }
        await settle(d)
        let bright = light(d, 100, 100)
        check("three stops up is past white, and kept", bright.count == 3 && abs(bright[0] - 1.71) < 0.04, "\(bright)")
        check("the canvas ends at white", at(d, 100, 100) == [255, 255, 255], "\(at(d, 100, 100))")

        // the status bar's exposure is the screen's only
        FloatLooks.shared[d].exposure = -3; await settle(d)
        check("the exposure slider darkens the screen, not the picture", zip(at(d, 100, 100), grey).allSatisfy { abs($0 - $1) <= 2 } && light(d, 100, 100) == bright && d.undoStack.count == steps + 2, "\(at(d, 100, 100))")
        save(window?.contentView, "float-window.png")
        FloatLooks.shared[d].exposure = 0; await settle(d)

        // View ▸ 32-bit Preview Options
        await choose(item("View", "32-bit Preview Options…"))
        FloatPreviewDialog.current?.settings.method = .highlightCompression; await settle(d)
        let soft = at(d, 100, 100)
        check("the preview shows what the dialog says", FloatPreviewDialog.current != nil && (soft.first ?? 255) < 255, "\(soft)")
        save(NSApp.windows.first { AdjustPanel.owns($0) }?.contentView, "float-preview.png")
        await press(53, "\u{1b}"); await settle(d)
        check("Cancel puts it back", FloatPreviewDialog.current == nil && at(d, 100, 100) == [255, 255, 255] && d.canvas.floatPreview == nil)
        await choose(item("View", "32-bit Preview Options…"))
        FloatPreviewDialog.current?.settings.method = .highlightCompression
        await press(36, "\r"); await settle(d)
        check("OK keeps it in the document", d.canvas.floatPreview?.method == .highlightCompression && at(d, 100, 100) == soft && d.undoStack.count == steps + 3, "\(at(d, 100, 100))")

        // painting past white, and Undo
        d.change(label: "New Layer") { $0.layers.append(DocLayer(.paint(PaintContent(width: $0.canvas.width, height: $0.canvas.height, transform: LayerTransform(x: $0.size.width / 2, y: $0.size.height / 2))), name: "Paint")) }
        d.selectedLayerIDs = d.document.layers.last.map { [$0.id] } ?? []
        session.foreground = RGB(1, 0, 0); session.tool = .brush
        await stroke(d, [CGPoint(x: 600, y: 500), CGPoint(x: 700, y: 500), CGPoint(x: 800, y: 500)]); await settle(d)
        let red = light(d, 700, 500)
        check("the Brush paints", red.count == 3 && red[0] > 0.9 && red[1] < 0.1, "\(red)")
        d.undo(); d.undo(); await settle(d)

        await files(d, bright)
        await down(d, steps)
    }

    /// Saved and opened again: OpenEXR and PSD.
    private func files(_ d: DocumentModel, _ bright: [Double]) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-light-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for f in ExportOptions.Format.floatCases {
            var o = ExportOptions(); o.format = f
            let url = dir.appendingPathComponent("light.\(f.fileExtension)")
            guard (try? DocExporter.write(d.document, renderer: d.renderer, options: o, to: url)) != nil else { check("\(f.label) saves", false); continue }
            session.open(url)
            for _ in 0..<100 where session.active === d { await pause(50) }
            guard let e = session.active, e !== d else { check("\(f.label) opens", false, session.alert ?? ""); continue }
            await settle(e)
            let l = light(e, 100, 100)
            check("\(f.label) opens as a 32-bit document with the same light", e.canvas.isFloat && l.count == 3 && abs(l[0] - bright[0]) < 0.02, "\(l)")
            session.activate(d); await pause(200)
        }
        session.sheet = .exportAs; await pause(700)
        save(sheet?.contentView, "float-export.png")
        session.sheet = nil; await pause(300)
        await picture(.newDocument, "float-new.png")
    }

    /// Down to 8 bits by way of HDR Toning.
    private func down(_ d: DocumentModel, _ steps: Int) async {
        session.activate(d); await settle(d)
        let n = d.undoStack.count
        await choose(item("Image", "Mode", "8 Bits/Channel"))
        ColorModeCommand.answer?(true)
        for _ in 0..<100 where HDRToningDialog.current?.ready != true { await pause(50) }
        guard let m = HDRToningDialog.current else { return check("Merge opens HDR Toning", false) }
        m.settings = HDRToning(.localAdaptation); await settle(d)
        let local = at(d, 100, 100)
        save(NSApp.windows.first { AdjustPanel.owns($0) }?.contentView, "float-toning.png")
        m.settings = HDRToning(.exposureAndGamma); await settle(d)
        let plain = at(d, 100, 100)
        check("HDR Toning previews each method", plain == [255, 255, 255] && local != plain, "\(local) \(plain)")
        await press(53, "\u{1b}"); await settle(d)
        check("Cancel leaves the 32-bit document", d.canvas.isFloat && d.undoStack.count == n && HDRToningDialog.current == nil)
        await choose(item("Image", "Mode", "8 Bits/Channel"))
        ColorModeCommand.answer?(true)
        for _ in 0..<100 where HDRToningDialog.current?.ready != true { await pause(50) }
        HDRToningDialog.current?.settings = HDRToning(.localAdaptation); await settle(d)
        await press(36, "\r"); await settle(d)
        let after = at(d, 100, 100)
        check("OK: one 8-bit layer as the preview showed it, one step", d.canvas.modeLabel == "RGB/8" && d.document.layers.count == 1 && d.undoStack.count == n + 1
              && zip(after, local).allSatisfy { abs($0 - $1) <= 3 }, "\(local) → \(after)")
        d.undo(); await settle(d)
        check("undo brings the light back", d.canvas.isFloat && d.document.layers.count == 3 && (light(d, 100, 100).first ?? 0) > 1.6)
        HDRToningModel.last = HDRToning()
    }
}
