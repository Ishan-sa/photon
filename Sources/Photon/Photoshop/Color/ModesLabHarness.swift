import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`, Lab Color's part (ModesHarness.swift).
extension ModesSuite {
    private func numbers(_ d: DocumentModel, _ x: Double, _ y: Double) -> LabColor {
        DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: y), size: 1)?.ink?.lab ?? LabColor(l: -1, a: 0, b: 0)
    }

    func lab() async {
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .workingRGB, bitDepth: 8, name: "Lab")
        guard let d = session.active else { return check("a document is open", false) }
        await pause(400)
        scene(d, "LAB")
        await settle(d)
        let start = d.document, was = pixels(d)
        await choose(modeItem("Lab Color"))
        check("Lab Color asks about the Vibrance layer", sheet != nil && d.document == start)
        if let a = ColorModeCommand.answer { a(false) }                        // Don't Flatten
        await pause(900)
        check("Lab Color converts, with no more questions", sheet == nil && d.document.canvas.modeLabel == "Lab/8", d.document.canvas.modeLabel)
        check("the tick is on Lab Color", modeItem("Lab Color")?.state == .on && modeItem("RGB Color")?.state == .off)
        check("only the Vibrance layer went", d.document.layers.map(\.name) == start.layers.map(\.name).filter { $0 != "Vibrance 1" })
        d.undo()
        check("undo brings RGB back", d.document == start)
        d.redo()

        // the picture without its adjustments looks as it did
        let flat = start.layers.filter { if case .adjustment = $0.content { return false }; return true }
        var plain = start; plain.layers = flat
        let c = d.document.canvas
        func look(_ p: PhotonDocument, _ r: DocumentRenderer) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: c.width * c.height * 4)
            DocumentRenderer.context.render(r.render(p, scale: 1), toBitmap: &out, rowBytes: c.width * 4, bounds: CGRect(x: 0, y: 0, width: c.width, height: c.height),
                                            format: .RGBA8, colorSpace: DocColorSpace.sRGB.cgSpace)
            return out
        }
        var now = d.document; now.layers = now.layers.filter { l in flat.contains { $0.id == l.id } }
        let a = look(plain, d.renderer), b = look(now, d.renderer)
        // (the shadow and soft edges blend in Lab, so not every pixel)
        // and 8-bit Lab steps are coarser than sRGB's in strong colours)
        let off = zip(a, b).map { abs(Int($0) - Int($1)) }, mean = Double(off.reduce(0, +)) / Double(max(off.count, 1))
        let near = Double(off.filter { $0 <= 8 }.count) / Double(max(a.count, 1))
        check("the layers look as they did", mean < 1.5 && near > 0.98 && was.count == a.count, "mean \(mean), \(near) within 8")
        print("modes: Lab looks off by \(mean) of 255 on average, \(near) within 8")
        save(d, "lab.png")

        for t in ["Black & White…", "Color Lookup…", "Match Color…"] { check("dimmed: \(t)", item("Image", "Adjustments", t).map { !$0.isEnabled } ?? false) }
        check("Layer ▸ New Adjustment Layer", ["Vibrance…", "Black & White…", "Channel Mixer…", "Selective Color…", "Color Lookup…"].allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == false }
              && ["Levels…", "Curves…", "Hue/Saturation…", "Photo Filter…"].allSatisfy { item("Layer", "New Adjustment Layer", $0)?.isEnabled == true })
        for t in ["Levels…", "Curves…", "Hue/Saturation…", "Color Balance…", "Invert", "Equalize"] { check("not dimmed: \(t)", item("Image", "Adjustments", t)?.isEnabled == true) }
        check("the modes Lab lacks", !BlendMenu.has(.darken) && !BlendMenu.has(.divide) && BlendMenu.has(.multiply) && BlendMenu.has(.overlay))

        // a colour of its own, painted with the mouse
        let vivid = LabColor(l: 60, a: -100, b: 60)
        session.foreground = InkProfile.lab(vivid)
        if let i = d.document.layers.firstIndex(where: { $0.name == "Levels 1" }) { d.change(label: "Hide") { $0.layers[i].visible = false } }   // (it lies above)
        d.newPixelLayer()
        session.tool = .brush; session.brushSize = 60
        await pause(300)
        await stroke(d, [CGPoint(x: 560, y: 480), CGPoint(x: 700, y: 480), CGPoint(x: 820, y: 520)])
        var n = numbers(d, 700, 482)
        check("a stroke in a colour no RGB profile has", abs(n.l - 60) < 0.5 && abs(n.a + 100) < 0.6 && abs(n.b - 60) < 0.6, "\(n)")
        let picked = DocCanvasNSView.sample(d, at: CGPoint(x: 700, y: 482))?.ink?.lab
        check("the Eyedropper picks it up", picked.map { abs($0.a + 100) < 0.6 && abs($0.l - 60) < 0.5 } ?? false, "\(String(describing: picked))")

        // channels
        check("Channels lists Lab and its three", d.channelRows.prefix(4).map { d.channelName($0) } == ["Lab", "Lightness", "a", "b"], "\(d.channelRows.map { d.channelName($0) })")
        TypeMenuActions.showPanel(PanelID.channels)
        await PSHarness.press("cmd+3")
        await settle(d)
        let seen = at(d, 700, 485)
        check("⌘3 shows Lightness in grey", (seen.max() ?? 0) - (seen.min() ?? 0) <= 2 && !seen.isEmpty, "\(seen)")
        save(window?.contentView, "lab-lightness-window.png")
        session.foreground = .black
        await stroke(d, [CGPoint(x: 600, y: 480), CGPoint(x: 760, y: 480)])
        n = numbers(d, 700, 482)
        check("black on Lightness leaves a and b", n.l < 1 && abs(n.a + 100) < 0.6 && abs(n.b - 60) < 0.6, "\(n)")
        d.undo()
        await PSHarness.press("cmd+2")
        await settle(d)

        TypeMenuActions.showPanel(PanelID.info)
        ColorPanelModel.shared.chosen = .lab
        TypeMenuActions.showPanel(PanelID.colorPicker)
        session.foreground = InkProfile.lab(vivid)
        d.newAdjustmentLayer(.curves)
        await pause(900)
        InfoPointer.shared.read(d, at: CGPoint(x: 700, y: 482))
        await pause(300)
        save(window?.contentView, "lab-window.png")
        d.undo()
        await pickerKeeps(InkProfile.lab(vivid), "lab-color-picker.png")

        // 16 bits, a PSD and back
        d.setBitDepth(16)
        check("Lab/16", d.document.canvas.modeLabel == "Lab/16")
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer), let pkg = try? DocumentPackage.newUntitled(),
           let back = try? PSDImport.read(data: data, into: pkg).document {
            let i = DocInfo.sample(back, renderer: DocumentRenderer(package: pkg), at: CGPoint(x: 700, y: 482), size: 1)?.ink?.lab
            check("a PSD in colour mode Lab, opened with its layers and numbers", Array(data[24..<26]) == [0, 9] && back.canvas.modeLabel == "Lab/16"
                  && back.layers.map(\.name) == d.document.layers.map(\.name) && (i.map { abs($0.a + 100) < 0.6 } ?? false), "\(back.canvas.modeLabel) \(String(describing: i))")
        } else { check("a PSD in colour mode Lab, opened with its layers and numbers", false) }
        await choose(modeItem("RGB Color"))
        await key(36, "\r")
        check("back to RGB", d.document.canvas.modeLabel == "RGB/16", d.document.canvas.modeLabel)
    }
}
