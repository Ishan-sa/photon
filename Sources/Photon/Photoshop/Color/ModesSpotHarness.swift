import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`, the spot channels' part (ModesHarness.swift).
extension ModesSuite {
    func spots() async {
        session.newDocument(width: 900, height: 600, ppi: 72, background: .white, color: .white, colorSpace: .workingCMYK, bitDepth: 8, name: "Spots")
        guard let d = session.active else { return check("a document is open", false) }
        await pause(400)
        // a picture on the left, paper on the right
        let cyan = InkProfile.generic.color(Ink(0.6, 0, 0, 0))
        d.change(label: "Fill") { doc in
            var l = DocLayer(.fill(FillContent(.solid(cyan))), name: "Cyan")
            l.mask = LayerMask(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 450, height: 600), canvas: doc.size))
            doc.layers.append(l)
        }
        await settle(d)
        let paper = at(d, 820, 300), tint = at(d, 80, 300)
        check("New Spot Channel… is in the panel's menu", PSMenuActions.action("channel.newSpot") != nil)
        check("Merge Spot Channel is dimmed without one", PSMenuActions.action("channel.mergeSpot")?.enabled() == false)
        PSShortcutActions.perform("channel.newSpot"); await pause(600)
        check("New Spot Channel opens", sheet != nil)
        save(sheet?.contentView, "spot-dialog.png")
        await key(36, "\r")
        guard let id = d.document.spots.first?.id else { return check("OK makes a spot channel", false) }
        check("OK makes “Spot Color 1”, empty and selected", d.document.spots[0].name == "Spot Color 1" && d.channels.alpha == id && d.document.spots[0].mask == Mask(base: 0))
        d.setChannelOptions(id, name: "Orange", options: .spot(InkProfile.generic.color(Ink(0, 0.6, 1, 0))))
        session.foreground = .black; session.tool = .brush; session.brushSize = 90
        TypeMenuActions.showPanel(PanelID.channels)
        // painted over the picture: the composite's eye on, the channel selected
        d.clickChannel(.composite); d.clickChannel(.alpha(id))
        await settle(d)
        check("the picture stays while the ink is selected", at(d, 80, 300) == tint && d.channels.targetsAlpha)
        let before = d.document.layers
        await stroke(d, [CGPoint(x: 60, y: 300), CGPoint(x: 450, y: 300), CGPoint(x: 840, y: 300)])
        await settle(d)
        let on = at(d, 820, 300), over = at(d, 80, 300)
        check("paint shows as the ink on paper", on != paper && (on.max() ?? 0) - (on.min() ?? 0) > 100, "\(paper) → \(on)")
        check("and multiplies with the picture under it", zip(over, on).allSatisfy { $0 <= $1 + 2 } && zip(over, tint).allSatisfy { $0 <= $1 + 2 } && over != on, "\(tint) → \(over)")
        check("the layers never saw it", d.document.layers == before)
        save(window?.contentView, "spot-window.png")
        d.setChannelOptions(id, name: "Orange", options: .spot(InkProfile.generic.color(Ink(0, 0.6, 1, 0)), solidity: 1))
        await settle(d)
        let solid = at(d, 80, 300)
        check("100% Solidity covers", zip(solid, at(d, 820, 300)).allSatisfy { abs($0 - $1) <= 2 }, "\(solid)")
        d.undo(); await settle(d)
        d.toggleChannelEye(.alpha(id)); await settle(d)
        check("its eye hides it", at(d, 820, 300) == paper, "\(at(d, 820, 300))")
        d.toggleChannelEye(.alpha(id)); await settle(d)
        check("and shows it", at(d, 820, 300) == on)
        // a live edit: Gaussian Blur and Invert work on an alpha channel, so on this one
        await PSHarness.press("cmd+i"); await settle(d)
        check("⌘I inverts the ink", at(d, 820, 300) != on && at(d, 820, 100) != paper)
        d.undo(); await settle(d)

        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer), let pkg = try? DocumentPackage.newUntitled(),
           let back = try? PSDImport.read(data: data, into: pkg).document {
            check("a PSD keeps the channel, its ink and its strokes", back.spots.first?.name == "Orange" && back.spots.first?.shown.color.ink?.values.map { ($0 * 100).rounded() } == [0, 60, 100, 0]
                  && DocumentChannels.values(back.spots[0], in: back, package: pkg).pixels[300 * 900 + 450] < 3, "\(String(describing: back.spots.first?.shown))")
        } else { check("a PSD keeps the channel, its ink and its strokes", false) }

        d.clickChannel(.composite); d.clickChannel(.alpha(id))
        check("Merge Spot Channel is on", PSMenuActions.action("channel.mergeSpot")?.enabled() == true)
        PSShortcutActions.perform("channel.mergeSpot"); await settle(d)
        func inks(_ x: Int) -> [Double] { DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: 300), size: 1)?.ink?.values.map { ($0 * 100).rounded() } ?? [] }
        check("merged: one Background with the ink in its own four", d.document.layers.count == 1 && d.document.spots.isEmpty && inks(820) == [0, 60, 100, 0] && inks(80) == [60, 60, 100, 0], "\(inks(820)) \(inks(80))")
        d.undo()
        check("undo brings the channel back", d.document.spots.count == 1 && d.document.layers == before)
    }
}
