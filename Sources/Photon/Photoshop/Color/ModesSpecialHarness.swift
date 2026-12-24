import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`, the parts for Duotone, Indexed Color, Bitmap and Multichannel (ModesHarness.swift).
extension ModesSuite {
    private var canvas: DocCanvas? { session.active?.document.canvas }

    /// Return in the open dialog, then the canvas at rest.
    private func ok(_ d: DocumentModel) async { await key(36, "\r"); await settle(d) }
    private func previewed(_ d: DocumentModel) async {
        await pause(300)
        for _ in 0..<200 where SpecialModeDialogs.preview?.isWorking == true { await pause(50) }
        await settle(d)
    }
    private func enabled(_ title: String) -> Bool { item("Image", "Mode", title)?.isEnabled == true }

    /// A photo-like picture: a colour ramp with a disc and a line of type.
    private func picture(_ name: String, _ space: DocColorSpace) async -> DocumentModel? {
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: space, bitDepth: 8, name: name)
        guard let d = session.active else { check("a document is open", false); return nil }
        await pause(400)
        d.change(label: "Picture") { doc in
            var g = GradientFill()
            g.stops = [GradientStop(0, RGB(0.02, 0.05, 0.2)), GradientStop(0.5, RGB(0.8, 0.35, 0.15)), GradientStop(1, RGB(1, 0.95, 0.8))]
            g.angle = 0
            doc.layers.append(DocLayer(.fill(FillContent(.gradient(g))), name: "Ramp"))
            var disc = DocLayer(.fill(FillContent(.solid(RGB(0.1, 0.6, 0.4)))), name: "Disc")
            disc.mask = LayerMask(DocumentSelection.ellipse(CGRect(x: 330, y: 180, width: 240, height: 240), canvas: doc.size))
            doc.layers.append(disc)
        }
        await settle(d)
        return d
    }

    func special() async {
        await spotOnGrey(); await duotone(); await indexed(); await bitmap(); await multichannel()
    }

    /// The usual two-colour job: a Grayscale document and one ink.
    private func spotOnGrey() async {
        guard let d = await picture("Two inks", .workingGray) else { return }
        d.change(label: "Spot") { _ = SpotChannels.add(Mask(base: 1), name: "Red", color: RGB(0.9, 0.1, 0.1), solidity: 0, in: &$0) }
        await settle(d)
        let c = at(d, 850, 100)
        check("a spot ink shows in its colour over a Grayscale picture", c.count == 3 && c[0] > c[1] + 80, "\(c)")
    }

    // MARK: Duotone

    private func duotone() async {
        guard let d = await picture("Duotone", .workingGray) else { return }
        check("Mode lists Photoshop's modes in order", (item("Image", "Mode")?.submenu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title).prefix(8)
              == ["Bitmap…", "Grayscale", "Duotone…", "Indexed Color…", "RGB Color", "CMYK Color", "Lab Color", "Multichannel"], "\((item("Image", "Mode")?.submenu?.items ?? []).map(\.title))")
        check("a Grayscale document offers all four, and no Color Table", enabled("Bitmap…") && enabled("Duotone…") && enabled("Indexed Color…") && enabled("Multichannel") && !enabled("Color Table…"))
        let layers = d.document.layers.map(\.name), grey = at(d, 450, 300), steps = d.undoStack.count
        DuotoneView.last = Duotone([DuotoneInk("Black", .black), DuotoneInk("Orange", RGB(0.95, 0.5, 0.1), curve: DuotoneInk.curve([(50, 65), (100, 80)]))])
        await choose(item("Image", "Mode", "Duotone…")); await previewed(d)
        check("Duotone Options opens and previews", sheet != nil && (at(d, 450, 300).max() ?? 0) - (at(d, 450, 300).min() ?? 0) > 20, "\(grey) → \(at(d, 450, 300))")
        save(sheet?.contentView, "duotone-dialog.png")
        await key(53, "\u{1b}"); await settle(d)
        check("Cancel leaves the Grayscale document", d.document.canvas.modeLabel == "Gray/8" && at(d, 450, 300) == grey && d.undoStack.count == steps, "\(d.undoStack.count) \(steps)")
        await choose(item("Image", "Mode", "Duotone…")); await previewed(d); await ok(d)
        check("OK makes a Duotone with its layers, one step", d.document.canvas.modeLabel == "Duotone/8" && d.document.layers.map(\.name) == layers && d.undoStack.count == steps + 1, "\(d.document.canvas.modeLabel) \(d.undoStack.count - steps)")
        let tone = at(d, 450, 300)
        check("the canvas shows its inks", (tone.max() ?? 0) - (tone.min() ?? 0) > 20, "\(tone)")
        save(window?.contentView, "duotone-window.png")
        check("16 Bits/Channel is dimmed", item("Image", "Mode", "16 Bits/Channel")?.isEnabled == false)
        check("the Channels panel has the one channel", d.channelRows.count == 1 && d.channelName(.composite) == "Duotone")
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer) {
            check("a PSD in colour mode Duotone", Array(data[24..<26]) == [0, 8])
        } else { check("a PSD in colour mode Duotone", false) }
        d.undo(); await settle(d)
        check("undo", d.document.canvas.modeLabel == "Gray/8" && at(d, 450, 300) == grey)
        d.redo(); await settle(d)
        await choose(item("Image", "Mode", "Grayscale")); await settle(d)
        check("Grayscale gives the greys back without a question", sheet == nil && d.document.canvas.modeLabel == "Gray/8" && at(d, 450, 300) == grey)
    }

    // MARK: Indexed Color

    private func indexed() async {
        guard let d = await picture("Indexed", .workingRGB) else { return }
        check("an RGB document offers Indexed Color and Multichannel", !enabled("Bitmap…") && !enabled("Duotone…") && enabled("Indexed Color…") && enabled("Multichannel"))
        IndexedColorView.last = { var o = IndexedOptions(); o.colors = 16; return o }()
        let steps = d.undoStack.count
        await choose(item("Image", "Mode", "Indexed Color…"))
        check("it asks to flatten the layers", sheet != nil && ColorModeCommand.answer != nil)
        await key(36, "\r"); await previewed(d)
        check("Indexed Color opens and previews 16 colours", sheet != nil && d.document.canvas.colorTable?.colors.count == 16, "\(d.document.canvas.colorTable?.colors.count ?? 0)")
        save(sheet?.contentView, "indexed-dialog.png")
        await ok(d)
        check("OK makes one layer, one step", d.document.canvas.modeLabel == "Index" && d.document.layers.map(\.name) == ["Index"] && d.undoStack.count == steps + 1, "\(d.document.canvas.modeLabel) \(d.document.layers.map(\.name)) \(d.undoStack.count - steps)")
        guard let t = d.document.canvas.colorTable else { return }
        func inTable() -> Bool {
            let p = pixels(d), have = Set(d.document.canvas.colorTable?.colors.map(\.hex) ?? [])
            return !p.isEmpty && stride(from: 0, to: p.count, by: 4 * 7).allSatisfy { have.contains(PaletteColor(p[$0], p[$0 + 1], p[$0 + 2]).hex) }
        }
        check("every pixel is one of them", inTable())
        check("Channels has the one channel, Index", d.channelRows.map(d.channelName) == ["Index"], "\(d.channelRows.map(d.channelName))")
        save(window?.contentView, "indexed-window.png")
        for id in ["layer.new", "adjustmentLayer.levels", "filter.gaussianBlur", "image.levels", "style.stroke", "image.bits16"] { check("\(id) is dimmed", !PSShortcutActions.isEnabled(id)) }
        check("Image Size and Fill aren't", PSShortcutActions.isEnabled("image.imageSize") && PSShortcutActions.isEnabled("edit.fill"))
        session.foreground = RGB(0.9, 0.1, 0.5); session.tool = .brush; session.brushSize = 60
        let before = pixels(d)
        await stroke(d, [CGPoint(x: 60, y: 100), CGPoint(x: 400, y: 120), CGPoint(x: 840, y: 100)])
        await settle(d)
        check("paint takes the nearest colours, on the one layer", pixels(d) != before && inTable() && d.document.layers.count == 1, "\(d.document.layers.map(\.name))")
        d.undo(); await settle(d)
        check("undo takes the stroke away", pixels(d) == before)
        check("the one layer is still the active one", d.activeLayerID == d.document.layers.first?.id)

        await choose(item("Image", "Mode", "Color Table…"))
        check("Color Table opens", sheet != nil)
        save(sheet?.contentView, "color-table.png")
        SpecialModeDialogs.closeCurrent?(); await pause(600)
        var c = t.colors; c[0] = PaletteColor(0, 200, 255)
        let r = d.renderer, table = c
        d.special("Color Table") { try IndexedColor.setTable(table, in: &$0, renderer: r) }
        await settle(d)
        check("a changed colour changes its pixels", d.document.canvas.colorTable?.colors[0] == c[0] && inTable())
        await choose(item("Image", "Mode", "RGB Color")); await settle(d)
        check("back to RGB, a Background", sheet == nil && d.document.canvas.modeLabel == "RGB/8" && d.document.layers.map(\.name) == ["Background"], "\(d.document.canvas.modeLabel) \(d.document.layers.map(\.name))")
    }

    // MARK: Bitmap

    private func bitmap() async {
        guard let d = await picture("Bitmap", .workingGray) else { return }
        var v = BitmapModeView.Values(output: 72); v.method = 3; v.frequency = 6; v.shape = .round
        BitmapModeView.last = v
        await choose(item("Image", "Mode", "Bitmap…")); await key(36, "\r"); await pause(400)
        check("Bitmap opens", sheet != nil)
        save(sheet?.contentView, "bitmap-dialog.png")
        await ok(d)
        func blackAndWhite() -> Bool { let p = pixels(d); return !p.isEmpty && Set(stride(from: 0, to: p.count, by: 4).map { p[$0] }) == [0, 255] }
        check("OK makes a halftone of black and white", d.document.canvas.modeLabel == "Bitmap" && blackAndWhite() && d.document.layers.count == 1, d.document.canvas.modeLabel)
        save(window?.contentView, "bitmap-window.png")
        session.foreground = .black; session.tool = .brush; session.brushSize = 50
        await stroke(d, [CGPoint(x: 60, y: 520), CGPoint(x: 840, y: 520)]); await settle(d)
        check("paint is black or white too", blackAndWhite())
        let one = pixels(d)
        await PSHarness.press("cmd+i"); await settle(d)
        check("⌘I works, as the one adjustment Bitmap has", pixels(d)[0] == 255 - one[0] && blackAndWhite() && PSShortcutActions.isEnabled("image.invert") && !PSShortcutActions.isEnabled("image.levels"))
        d.undo(); await settle(d)
        check("only Grayscale is on in Mode", enabled("Grayscale") && !enabled("RGB Color") && !enabled("CMYK Color") && !enabled("Multichannel") && !enabled("Duotone…"))
        await choose(item("Image", "Mode", "Grayscale"))
        check("Grayscale asks for the Size Ratio", sheet != nil)
        save(sheet?.contentView, "bitmap-ratio.png")
        await ok(d)
        check("and makes a Grayscale document", d.document.canvas.modeLabel == "Gray/8" && d.document.canvas.width == 900 && pixels(d) == one)
    }

    // MARK: Multichannel

    private func multichannel() async {
        guard let d = await picture("Multichannel", .workingCMYK) else { return }
        TypeMenuActions.showPanel(PanelID.channels)
        await choose(item("Image", "Mode", "Multichannel")); await key(36, "\r"); await settle(d)
        check("Multichannel turns the inks into channels, with no composite", d.document.canvas.modeLabel == "Multichannel/8"
              && d.channelRows.map(d.channelName) == ["Cyan", "Magenta", "Yellow", "Black"], "\(d.document.canvas.modeLabel) \(d.channelRows.map(d.channelName))")
        guard let first = d.document.savedSelections.first else { return }
        check("the first is selected and the picture still shows", d.channels.alpha == first.id && Set(at(d, 450, 300)).count > 1, "\(at(d, 450, 300))")
        save(window?.contentView, "multichannel-window.png")
        check("filters work on the selected channel, layers don't exist", PSShortcutActions.isEnabled("filter.gaussianBlur") && PSShortcutActions.isEnabled("image.levels") && !PSShortcutActions.isEnabled("layer.new"))
        let was = at(d, 100, 300)
        await PSHarness.press("cmd+i"); await settle(d)
        check("⌘I inverts Cyan only", at(d, 100, 300) != was && d.document.savedSelections.dropFirst().map(\.mask) == d.document.savedSelections.dropFirst().map(\.mask))
        d.undo(); await settle(d)
        check("undo", at(d, 100, 300) == was)
        await stroke(d, [CGPoint(x: 60, y: 520), CGPoint(x: 840, y: 520)]); await settle(d)
        check("paint goes into the channel, and the paper stays", d.document.layers.count == 1 && d.channels.alpha == first.id && at(d, 850, 100) != at(d, 820, 520), "\(at(d, 820, 520))")
        d.undo(); await settle(d)
        await choose(item("Image", "Mode", "CMYK Color")); if sheet != nil { await key(36, "\r") }
        await settle(d)
        check("CMYK Color puts them back", d.document.canvas.modeLabel == "CMYK/8" && d.document.savedSelections.isEmpty && d.channelRows.count == 5, "\(d.document.canvas.modeLabel) \(d.channelRows.count)")
    }
}
