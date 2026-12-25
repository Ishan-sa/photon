import AppKit
import PhotonCore
import SwiftUI

/// `--ps-modes-suite`, the part that nothing changes inks quietly (ModesHarness.swift): files placed,
/// linked and dropped, copies pasted, and the retouching tools, over a picture in black ink alone.
extension ModesSuite {
    func keeps(lab: Bool) async {
        let what = lab ? "Lab" : "CMYK"
        session.newDocument(width: 600, height: 400, ppi: 72, background: .white, color: .white, colorSpace: lab ? .lab : .workingCMYK, bitDepth: 8, name: "Keeps \(what)")
        guard let d = session.active, d.document.canvas.modeLabel == "\(what)/8" else { return check("a \(what) document is open", false) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-keeps-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        // a broad stroke in one ink (or one a and b)
        let dark = lab ? InkProfile.lab(LabColor(l: 20, a: 30, b: -40)) : InkProfile.working.color(Ink(0, 0, 0, 1))
        session.foreground = dark
        d.newPixelLayer()
        guard let art = d.activeLayerID else { return check("a pixel layer", false) }
        session.tool = .brush; session.brushSize = 160; session.brushHardness = 100
        await pause(300)
        await stroke(d, [CGPoint(x: 60, y: 200), CGPoint(x: 300, y: 200), CGPoint(x: 540, y: 200)])
        func numbers(_ x: Double, _ y: Double) -> [Double] {
            guard let s = DocInfo.sample(d.document, renderer: d.renderer, at: CGPoint(x: x, y: y), size: 1) else { return [] }
            return lab ? s.ink?.lab.map { [$0.l, $0.a, $0.b] } ?? [] : s.ink?.values.map { $0 * 100 } ?? []
        }
        let was = numbers(300, 200)
        func same(_ n: String, _ x: Double = 300, _ y: Double = 200) {
            let now = numbers(x, y)
            check("\(what): \(n)", now.count == was.count && !was.isEmpty && zip(now, was).allSatisfy { abs($0 - $1) < (lab ? 0.6 : 0.05) }, "\(now) was \(was)")
        }
        check("\(what): the stroke is what was picked", lab ? abs(was[1] - 30) < 0.6 && abs(was[2] + 40) < 0.6 : was == [0, 0, 0, 100], "\(was)")

        // files
        var files: [URL] = []
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer) { files.append(temp.appendingPathComponent("k.psd")); try? data.write(to: files[0]) }
        if !lab {
            for f in [ExportOptions.Format.tiff, .jpeg] {
                var o = ExportOptions(); o.format = f; o.quality = 100
                guard let (data, _) = try? DocExporter.encoded(d.document, renderer: d.renderer, options: o) else { check("CMYK: writes a \(f.rawValue)", false); continue }
                let u = temp.appendingPathComponent("k.\(f.fileExtension)"); try? data.write(to: u); files.append(u)
            }
        }
        for u in files {
            let start = d.document
            d.select([art])
            session.place([u], into: d, at: CGPoint(x: 300, y: 200))          // as when it is dropped there
            d.commitTransform()
            await pause(300)
            check("\(what): \(u.pathExtension) dropped makes a layer", d.document.layers.count == start.layers.count + 1)
            same("a dropped \(u.pathExtension)")
            d.change(label: "Back") { $0 = start }
            d.select([art])
            session.placeLinked([u], into: d, transform: false)
            await pause(300)
            check("\(what): \(u.pathExtension) linked makes a layer", d.document.layers.count == start.layers.count + 1)
            same("a linked \(u.pathExtension)")
            d.change(label: "Back") { $0 = start }
        }

        // copy and paste, on a pasteboard of its own
        let pb = PSClipboard.pasteboard
        PSClipboard.pasteboard = NSPasteboard(name: NSPasteboard.Name("photon.keeps.\(ProcessInfo.processInfo.processIdentifier)"))
        d.select([art])
        d.setSelection(DocumentSelection.rect(CGRect(x: 200, y: 140, width: 200, height: 120), canvas: d.document.size), label: "Marquee")
        PSClipboard.copy(d, merged: false)
        PSClipboard.paste(d, inPlace: true)
        same("a pasted copy")
        PSClipboard.pasteboard.releaseGlobally()
        PSClipboard.pasteboard = pb
        d.undo()

        // retouching
        d.select([art])
        d.setSelection(DocumentSelection.rect(CGRect(x: 270, y: 180, width: 60, height: 40), canvas: d.document.size), label: "Marquee")
        guard let sel = d.selection else { return check("a selection", false) }
        ContentAwareUI.shared.lastMessage = nil
        CAFModel.run(doc: d, selection: sel, settings: ContentAwareFillSettings(), strokes: [], engine: nil, label: "Content-Aware Fill")
        // (it takes its time in a debug build on a busy Mac; a message means it gave up)
        let began = Date()
        while d.undoLabel != "Content-Aware Fill", ContentAwareUI.shared.lastMessage == nil, -began.timeIntervalSinceNow < 90 { await pause(50) }
        while ContentAwareUI.shared.busy != nil, -began.timeIntervalSinceNow < 90 { await pause(50) }
        check("\(what): Content-Aware Fill makes its layer", d.undoLabel == "Content-Aware Fill",
              String(format: "%.0f s, ", -began.timeIntervalSinceNow) + (ContentAwareUI.shared.busy != nil ? "still working" : ContentAwareUI.shared.lastMessage ?? d.undoLabel ?? "-"))
        print("content-aware fill in \(what): \(String(format: "%.1f", -began.timeIntervalSinceNow)) s")
        same("Content-Aware Fill")
        same("beside Content-Aware Fill", 266, 200)
        for t in ["Sky Replacement…", "Generative Fill…"] { check("\(what): dimmed: \(t)", item("Edit", t).map { !$0.isEnabled } ?? false) }
        d.setSelection(nil, label: "Deselect")
        d.select([art])
        session.tool = .spotHealing; session.brushSize = 40
        await pause(300)
        let before = d.undoLabel
        await stroke(d, [CGPoint(x: 280, y: 210), CGPoint(x: 300, y: 200), CGPoint(x: 330, y: 195)])
        for _ in 0..<400 where d.undoLabel == before { await pause(50) }
        check("\(what): the Spot Healing Brush makes a step", d.undoLabel != before, d.undoLabel ?? "-")
        same("the Spot Healing Brush")
        session.tool = .brush
        await settle(d)
        save(window?.contentView, "\(what.lowercased())-keeps-window.png")
    }

    /// The menu bar, the blend menus and whole panels ask for the document's mode. They must not be made
    /// again for every stroke, only when the mode changes: that is time on every mouse-up.
    func menusStayQuiet() async {
        final class Seen: @unchecked Sendable { var n = 0 }
        guard let d = session.active, let l = d.document.layers.last else { return check("a document for the menus", false) }
        func asked(_ body: () -> Void, _ change: () -> Void) -> Int {
            let s = Seen()
            withObservationTracking(body) { s.n += 1 }
            change()
            return s.n
        }
        func stroke() { d.change(label: "Opacity") { $0.update(l.id) { $0.opacity = $0.opacity == 1 ? 0.5 : 1 } } }
        let loud = PSCommandTable.all.map(\.id).filter { id in asked({ _ = PSShortcutActions.action(id) }, stroke) > 0 }
        check("looking a command up doesn't watch the whole document", loud.isEmpty, "\(loud.count): \(loud.prefix(8))")
        check("nor do the blend menus", asked({ _ = BlendMenu.has(.darken) }, stroke) == 0)
        check("both follow the mode", asked({ _ = BlendMenu.has(.darken) }) { d.setColorMode(to: .lab) } > 0
              && asked({ _ = PSShortcutActions.action("image.crop") }) { d.setColorMode(to: .sRGB) } > 0)
    }
}
