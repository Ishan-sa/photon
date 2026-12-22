import AppKit
import PhotonCore
import SwiftUI

/// Harness flags for Color Lookup, Shadows/Highlights, Replace Color, Match Color, Equalize and Sky
/// Replacement, applied to the active layer in this order:
///
///   --ps-rasterize-yes                 answers OK when a command asks to rasterize a smart object
///   --ps-color-lookup <file>           Image ▸ Adjustments ▸ Color Lookup with this LUT
///   --ps-sh-more                       Shadows/Highlights: Show More Options (open the dialog with
///                                      --ps-filter-dialog shadows-highlights)
///   --ps-adjust-select x,y,w,h         a rectangular selection first (canvas px)
///   --ps-replace-color x,y[:k=v,…]     the Replace Color dialog, sampled at canvas x,y (fuzziness, hue, saturation, lightness)
///   --ps-match-color <doc|none>[:k=v,…] the Match Color dialog, from an open document by title (luminance, intensity, fade, neutralize)
///   --ps-apply-image k=v,…             the Apply Image dialog: source, layer, channel, invert, mode, opacity, scale, offset,
///                                      preserve, mask (its layer, or merged), maskchannel, maskinvert (names; --ps-target-mask for the mask)
///   --ps-calculations k=v,…            the Calculations dialog: layer1, channel1, invert1, layer2, channel2, invert2, mode,
///                                      opacity, scale, offset, result (New Channel, New Document, Selection)
///   --ps-equalize                      Equalize (its dialog when there is a selection)
///   --ps-sky [name]                    the Sky Replacement dialog, with this sky
///   --ps-sky-set k=v,…                 shift, fade, brightness, temperature, scale, flip, mode, lighting, edge, color, output
///   --ps-sky-move dx,dy                a Sky Move tool drag (canvas px) · --ps-sky-brush add|remove:x1,y1,x2,y2@size a Sky Brush stroke
///   --ps-sky-picker                    also writes the sky picker to out.picker.png
///   --ps-sky-wait-full                 waits for the full-size preview
///   --ps-adjust-ok | --ps-adjust-cancel   closes the open dialog; with --snapshot out.png the dialog is
///                                      written to out.dialog.png before that
///   --ps-adjust-history                undoes and redoes the last step and says whether the picture came back
extension PSHarness {
    static func adjust(_ a: [String], session: DocumentSession) async {
        let mine = ["--ps-color-lookup", "--ps-replace-color", "--ps-match-color", "--ps-apply-image", "--ps-calculations", "--ps-equalize", "--ps-sky", "--ps-adjust-history", "--ps-adjust-select"]
        guard a.contains(where: mine.contains), let doc = session.active else { return }
        if a.contains("--ps-rasterize-yes") { PixelAdjustCommands.rasterizeAnswer = true } else { PixelAdjustCommands.rasterizeAnswer = false }
        if let n = value(a, "--ps-adjust-select")?.split(separator: ",").compactMap({ Double($0) }), n.count == 4 {
            doc.selection = DocumentSelection.rect(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), canvas: doc.document.size)
        }
        if let f = value(a, "--ps-color-lookup") {
            doc.addClippedAdjustment(.colorLookup(ColorLookup()), kind: .colorLookup)
            if let id = doc.activeLayerID { print("ps-color-lookup:", ColorLookupActions.load(URL(fileURLWithPath: f), for: id, in: doc), doc.activeLayer?.name ?? "-", session.alert ?? "") }
        }
        func pairs(_ s: String?) -> [String: String] {
            Dictionary((s ?? "").split(separator: ",").map { p in let k = p.split(separator: "=", maxSplits: 1).map(String.init); return (k[0], k.count > 1 ? k[1] : "1") }) { $1 }
        }
        if let v = value(a, "--ps-replace-color") {
            let p = v.split(separator: ":", maxSplits: 1).map(String.init), n = p[0].split(separator: ",").compactMap { Double($0) }
            PixelAdjustCommands.present(.replace, doc)
            if let m = ReplaceColorDialog.current, n.count == 2 {
                for _ in 0..<100 where m.mask == nil { try? await Task.sleep(for: .milliseconds(50)) }
                if let h = CanvasTools.handler(for: session.tool, doc: doc) { h.down(CanvasEvent(point: CGPoint(x: n[0], y: n[1]), viewPoint: .zero, modifiers: []), doc: doc, session: session) }
                let k = pairs(p.count > 1 ? p[1] : nil)
                var s = m.settings
                if let x = k["fuzziness"].flatMap(Double.init) { s.fuzziness = x }
                if let x = k["hue"].flatMap(Double.init) { s.hue = x }
                if let x = k["saturation"].flatMap(Double.init) { s.saturation = x }
                if let x = k["lightness"].flatMap(Double.init) { s.lightness = x }
                m.settings = s
                try? await Task.sleep(for: .milliseconds(900))
                print("ps-replace-color: sample", DocumentPixels.documentNumbers(m.color, in: doc.document.canvas.colorSpace), "result", m.result)
            } else { print("ps-replace-color: didn't open;", session.alert ?? "") }
        }
        if let v = value(a, "--ps-match-color") {
            let p = v.split(separator: ":", maxSplits: 1).map(String.init)
            PixelAdjustCommands.present(.match, doc)
            if let m = MatchColorDialog.current {
                for _ in 0..<100 where m.settings.target == nil { try? await Task.sleep(for: .milliseconds(50)) }
                if let d = session.documents.first(where: { $0.title == p[0] }) { m.source = d.id }
                let k = pairs(p.count > 1 ? p[1] : nil)
                if let x = k["luminance"].flatMap(Double.init) { m.settings.luminance = x }
                if let x = k["intensity"].flatMap(Double.init) { m.settings.intensity = x }
                if let x = k["fade"].flatMap(Double.init) { m.settings.fade = x }
                if k["neutralize"] != nil { m.settings.neutralize = true }
                try? await Task.sleep(for: .milliseconds(1500))
                print("ps-match-color: source", m.sourceDoc?.title ?? "None", m.settings.source.map { "\($0.mean)" } ?? "-")
            } else { print("ps-match-color: didn't open;", session.alert ?? "") }
        }
        if let v = value(a, "--ps-apply-image") {
            ApplyImageDialog.present(doc)
            if let m = ApplyImageDialog.current {
                let k = pairs(v)
                func pick(_ p: ApplyImagePick, _ layer: String?, _ channel: String?, _ invert: Bool) -> ApplyImagePick {
                    var p = p
                    guard let d = m.document(p.doc) else { return p }
                    p.picture.layer = layer.flatMap { n in ApplyImage.layers(in: d).first { $0.name == n }?.id }
                    if let c = channel { p.picture.channel = ApplyImage.channels(of: p.picture.layer, in: d).first { ApplyImage.label($0, in: d).lowercased() == c.lowercased() } ?? .rgb }
                    p.picture.invert = invert
                    return p
                }
                var from = m.source
                if let n = k["source"], let d = m.documents.first(where: { $0.title == n }) { from = ApplyImagePick(doc: d.id) }
                m.source = pick(from, k["layer"], k["channel"], k["invert"] != nil)
                if let l = k["mask"] { m.mask = pick(m.mask, l, k["maskchannel"], k["maskinvert"] != nil); m.useMask = true }
                var s = ApplyImage()
                if let b = k["mode"] { s.blending = ApplyImage.Blending.all.first { $0.label.lowercased() == b.lowercased() } ?? .mode(.multiply) }
                if let x = k["opacity"].flatMap(Double.init) { s.opacity = x }
                if let x = k["scale"].flatMap(Double.init) { s.scale = x }
                if let x = k["offset"].flatMap(Double.init) { s.offset = x }
                s.preserveTransparency = k["preserve"] != nil
                m.settings = s
                let want = m.shown + 1
                for _ in 0..<200 where m.shown < want { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(600))
                print("ps-apply-image: target", m.targetLabel, "blending", m.settings.blending.label, "problem", m.problem ?? "-", "previews", m.shown)
            } else { print("ps-apply-image: didn't open;", session.alert ?? "") }
        }
        if let v = value(a, "--ps-calculations") {
            CalculationsDialog.present(doc)
            if let m = CalculationsDialog.current, let d = m.document(doc.id) {
                let k = pairs(v)
                func pick(_ n: String) -> ApplyImagePick {
                    var p = ApplyImagePick(doc: doc.id)
                    p.picture.layer = k["layer" + n].flatMap { x in ApplyImage.layers(in: d).first { $0.name == x }?.id }
                    if let c = k["channel" + n] { p.picture.channel = ApplyImage.channels(of: p.picture.layer, in: d).first { Calculations.label($0, in: d).lowercased() == c.lowercased() } ?? .rgb }
                    p.picture.invert = k["invert" + n] != nil
                    return p
                }
                m.source1 = pick("1"); m.source2 = pick("2")
                var s = Calculations()
                if let b = k["mode"] { s.blending = ApplyImage.Blending.all.first { $0.label.lowercased() == b.lowercased() } ?? .mode(.multiply) }
                if let x = k["opacity"].flatMap(Double.init) { s.opacity = x }
                if let x = k["scale"].flatMap(Double.init) { s.scale = x }
                if let x = k["offset"].flatMap(Double.init) { s.offset = x }
                m.settings = s
                if let r = k["result"] { m.output = Calculations.Output.allCases.first { $0.label.lowercased() == r.lowercased() } ?? .newChannel }
                for _ in 0..<200 where m.shown < 1 { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(600))
                print("ps-calculations: blending", m.settings.blending.label, "result", m.output.label, "problem", m.problem ?? "-", "previews", m.shown)
            } else { print("ps-calculations: didn't open;", session.alert ?? "") }
        }
        if a.contains("--ps-equalize") {
            PixelAdjustCommands.present(.equalize, doc)
            if PSDialog.isOpen { try? await Task.sleep(for: .milliseconds(500)); sheetSnapshot(a); PSDialog.closeCurrent(); print("ps-equalize: dialog shown (there is a selection)") } else {
                await PixelAdjustCommands.lastTask?.value
                print("ps-equalize:", doc.historyLabels.suffix(2), session.alert ?? "")
            }
        }
        if a.contains("--ps-sky") { await sky(a, doc: doc, session: session, pairs) }

        if AdjustPanel.isOpen {
            if let out = value(a, "--snapshot") {
                let u = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("dialog.png")
                AdjustPanel.snapshot(to: u)
                print("ps-adjust dialog snapshot:", u.path)
            }
            for (flag, ok) in [("--ps-adjust-ok", true), ("--ps-adjust-cancel", false)] where a.contains(flag) {
                SkyReplacementDialog.finish(ok); ReplaceColorDialog.finish(ok); MatchColorDialog.finish(ok); ApplyImageDialog.finish(ok); CalculationsDialog.finish(ok)
                await SkyModel.commit?.value
                await PixelAdjustCommands.lastTask?.value
            }
        }
        if a.contains("--ps-adjust-history") {
            func picture() -> [UInt8] {
                let img = doc.renderer.render(doc.document, scale: min(1, 800 / max(doc.document.size.width, doc.document.size.height)))
                return doc.renderer.cgImage(img, colorSpace: .sRGB)?.dataProvider?.data.map { [UInt8]($0 as Data) } ?? []
            }
            let after = picture(), label = doc.undoLabel ?? "-", steps = doc.undoStack.count
            doc.undo()
            let before = picture()
            doc.redo()
            let again = picture(), off = zip(again, after).map { abs(Int($0) - Int($1)) }
            print("ps-adjust-history:", label, "steps", steps, "undo changes the picture:", before != after,
                  "redo brings it back:", again == after, "largest difference", off.max() ?? -1, "of 255 in", off.filter { $0 > 0 }.count, "of", off.count)
        }
        print("ps-adjust:", "channels", doc.document.savedSelections.map(\.name), "selection", doc.selection != nil, "documents", session.documents.map(\.title))
        print("ps-adjust:", "history", doc.historyLabels.suffix(3), "layers", doc.document.allLayers.map(\.name), "alert:", session.alert ?? "-")
    }

    private static func sheetSnapshot(_ a: [String]) {
        guard let out = value(a, "--snapshot"), let w = NSApp.windows.first(where: { $0.isSheet }), let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("dialog.png"))
    }

    private static func sky(_ a: [String], doc: DocumentModel, session: DocumentSession, _ pairs: (String?) -> [String: String]) async {
        if let n = value(a, "--ps-sky"), !n.hasPrefix("--"), let i = SkyLibrary.shared.find(n) { SkyModel.last.sky = i.id }
        SkyReplacementDialog.present(doc)
        guard let m = SkyReplacementDialog.current else { print("ps-sky: didn't open"); return }
        let t0 = Date()
        for _ in 0..<600 where m.found == nil { try? await Task.sleep(for: .milliseconds(50)) }
        print("ps-sky: found", m.found.map(String.init) ?? "?", String(format: "in %.1f s", Date().timeIntervalSince(t0)))
        let k = pairs(value(a, "--ps-sky-set"))
        if !k.isEmpty {
            var s = m.settings
            for (key, v) in k {
                let d = Double(v) ?? 0
                switch key {
                case "shift": s.shiftEdge = d
                case "fade": s.fadeEdge = d
                case "brightness": s.brightness = d
                case "temperature": s.temperature = d
                case "scale": s.scale = d
                case "flip": s.flip = d != 0
                case "mode": s.lightingMode = SkyLightingMode(rawValue: v) ?? .multiply
                case "lighting": s.foregroundLighting = d
                case "edge": s.edgeLighting = d
                case "color": s.colorAdjustment = d
                case "output": s.output = v == "duplicate" ? .duplicateLayer : .newLayers
                default: print("ps-sky-set: unknown", key)
                }
            }
            m.settings = s
        }
        func drag(_ n: [Double]) {
            guard n.count >= 4, let h = CanvasTools.handler(for: session.tool, doc: doc) else { return }
            func ev(_ t: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t), viewPoint: .zero, modifiers: []) }
            h.down(ev(0), doc: doc, session: session)
            for i in 1...12 { h.drag(ev(Double(i) / 12), doc: doc, session: session) }
            h.up(ev(1), doc: doc, session: session)
        }
        if let n = value(a, "--ps-sky-move")?.split(separator: ",").compactMap({ Double($0) }), n.count == 2 {
            m.tool = .move
            drag([100, 100, 100 + n[0], 100 + n[1]])
            print("ps-sky-move:", m.settings.moveX, m.settings.moveY)
        }
        for v in values(a, "--ps-sky-brush") {
            let p = v.split(separator: ":", maxSplits: 1).map(String.init), q = (p.last ?? "").split(separator: "@").map(String.init)
            m.tool = .brush
            m.brushAdds = p[0] != "remove"
            if q.count > 1, let s = Double(q[1]) { session.brushSize = s }
            drag(q[0].split(separator: ",").compactMap { Double($0) })
            print("ps-sky-brush: strokes", m.strokes.count)
        }
        if a.contains("--ps-sky-picker"), let out = value(a, "--snapshot") {
            let v = NSHostingView(rootView: SkyPicker(selection: .constant(m.settings.sky)).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua); w.contentView = v
            try? await Task.sleep(for: .seconds(4))                     // thumbnails
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("picker.png"))
            }
        }
        let want = m.shown + 1
        for _ in 0..<400 where m.shown < want { try? await Task.sleep(for: .milliseconds(50)) }
        if a.contains("--ps-sky-wait-full") { for _ in 0..<1200 where !m.fullSize { try? await Task.sleep(for: .milliseconds(100)) }; print("ps-sky: full size shown", String(format: "after %.1f s", Date().timeIntervalSince(t0))) }
    }
}
