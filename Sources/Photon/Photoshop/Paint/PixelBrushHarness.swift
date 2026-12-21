import AppKit
import PhotonCore

// The Mixer Brush and Blur / Sharpen / Smudge in --ps-pixels-suite: presets, the load / clean
// toggles, ⌥-click loading, Sample All Layers, and strokes at 8 and 16 bits, through the tool's
// own handler on documents made here.
extension PixelsSuite {
    /// The last patch stroke's bitmap in layer `id` (what a pixel-brush stroke painted back).
    private func lastPatch(_ d: DocumentModel, _ id: UUID) -> CGImage? {
        guard case .paint(let p) = d.document.layer(id)?.content,
              let asset = p.strokes.last(where: { $0.sourceAssetID != nil })?.sourceAssetID else { return nil }
        return d.package.bitmap(asset)
    }

    func pixelBrushes() {
        let s = PixelBrushSettings.shared, h = PixelBrushToolHandler.shared
        let saved = (s.mixer, s.loadAfterStroke, s.cleanAfterStroke, s.sampleAll, s.smudgeStrength, session.tool, session.foreground,
                     session.brushSize, session.brushHardness)
        defer {
            s.mixer = saved.0; s.loadAfterStroke = saved.1; s.cleanAfterStroke = saved.2; s.sampleAll = saved.3; s.smudgeStrength = saved.4
            session.tool = saved.5; session.foreground = saved.6; session.brushSize = saved.7; session.brushHardness = saved.8
            s.clean(); s.started = false
        }
        session.brushSize = 12; session.brushHardness = 100

        // presets
        s.choose(.veryWetHeavyMix)
        check("mixer: Very Wet, Heavy Mix sets Wet 100 / Load 50 / Mix 100",
              s.mixer.wet == 1 && s.mixer.load == 0.5 && s.mixer.mix == 1 && s.preset == .veryWetHeavyMix, "\(s.mixer)")
        s.mixer.wet = 0.33
        check("mixer: other numbers read Custom", s.preset == nil)

        // 8 bits: a dry, heavily loaded blue brush paints blue over the white and the red square
        guard let d = makeDocument(), let px = paintLayer(d)?.id else { check("mixer: document", false); return }
        s.clean(); s.started = false
        s.choose(.dryHeavyLoad)
        s.mixer.flow = 1
        s.loadAfterStroke = true; s.cleanAfterStroke = true
        session.foreground = RGB(0, 0, 1)
        session.tool = .mixerBrush
        drag(d, from: CGPoint(x: 80, y: 20), to: CGPoint(x: 180, y: 20), handler: h)
        check("mixer: one History step", d.undoLabel == PSTool.mixerBrush.label, d.undoLabel ?? "-")
        check("mixer 8-bit: Dry, Heavy Load lays the foreground", near(pixel(d, 150, 20), (0, 0, 255, 255), 4), "\(pixel(d, 150, 20))")
        check("mixer 8-bit: the patch is 8-bit", lastPatch(d, px)?.bitsPerComponent == 8, "\(lastPatch(d, px)?.bitsPerComponent ?? 0)")
        check("mixer: load + clean after each stroke: full and clean again",
              s.load.amount == 1 && s.load.pickup == nil && s.load.reservoir != nil)

        // Clean only: the next stroke starts empty
        s.loadAfterStroke = false
        s.choose(.wet)
        drag(d, from: CGPoint(x: 20, y: 80), to: CGPoint(x: 60, y: 80), handler: h)
        check("mixer: clean after each stroke without loading empties the brush", s.load.isClean)
        // neither: the brush stays dirty and drains
        s.cleanAfterStroke = false; s.loadColor(RGB(0, 0, 1))
        drag(d, from: CGPoint(x: 20, y: 50), to: CGPoint(x: 120, y: 50), handler: h)
        check("mixer: neither toggle: dirty and drained", s.load.pickup != nil && s.load.amount < 1 && s.load.reservoir != nil,
              "amount \(s.load.amount)")
        // ⌥-click over the red square loads its paint
        h.down(ev(CGPoint(x: 40, y: 50), [.option]), doc: d, session: session)
        h.up(ev(CGPoint(x: 40, y: 50), [.option]), doc: d, session: session)
        let r = s.load.reservoir
        check("mixer: ⌥-click loads the canvas's paint", s.loadedFromCanvas && r.map { $0.px[0] > 0.9 && $0.px[1] < 0.1 } == true,
              r.map { "\($0.px.prefix(4))" } ?? "empty")

        // Smudge 100% drags the red square's colour the whole stroke; 25% hardly leaves it
        session.tool = .smudge
        s.smudgeStrength = 100
        drag(d, from: CGPoint(x: 40, y: 40), to: CGPoint(x: 120, y: 40), handler: h)
        check("smudge 100%: the start colour all the way", pixel(d, 115, 40).0 > 200 && pixel(d, 115, 40).1 < 60, "\(pixel(d, 115, 40))")
        s.smudgeStrength = 25
        drag(d, from: CGPoint(x: 40, y: 64), to: CGPoint(x: 120, y: 64), handler: h)
        check("smudge 25%: a short smear", pixel(d, 115, 64).1 > 200, "\(pixel(d, 115, 64))")

        // Sample All Layers: Smudge on an empty layer above smears the picture into it
        d.change(label: "New Layer") { doc in _ = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: doc), active: px, in: &doc) }
        let empty = d.document.allLayers.last { $0.id != px && $0.name != "Background" }?.id
        if let empty { d.selectedLayerIDs = [empty]; d.activeLayerID = empty }
        s.sampleAll = [.smudge]
        s.smudgeStrength = 100
        let start = pixel(d, 50, 45)
        drag(d, from: CGPoint(x: 50, y: 45), to: CGPoint(x: 100, y: 45), handler: h)
        let own = empty.map { layerPixel(d, $0, 90, 45) } ?? (-1, -1, -1, -1)
        check("smudge Sample All Layers: the empty layer gets the picture's colour from the start",
              own.3 > 240 && near((own.0, own.1, own.2, 255), start, 12), "\(own) start \(start)")

        // 16 bits, ProPhoto: a colour outside sRGB stays unclipped through the Mixer Brush and Smudge
        guard let w = makeDocument(space: .proPhotoRGB), let wpx = paintLayer(w)?.id else { check("mixer 16-bit: document", false); return }
        w.setBitDepth(16)
        s.sampleAll = []
        s.clean(); s.started = false
        s.choose(.dryHeavyLoad); s.loadAfterStroke = true; s.cleanAfterStroke = true
        session.foreground = DocumentPixels.compositorColor(RGB(0.1, 0.9, 0.1), from: .proPhotoRGB)
        session.tool = .mixerBrush
        drag(w, from: CGPoint(x: 80, y: 20), to: CGPoint(x: 180, y: 20), handler: h)
        let g = pixel16(w, 150, 20)
        check("mixer 16-bit: ProPhoto green unclipped", abs(g.0 - 0.1) < 0.01 && abs(g.1 - 0.9) < 0.01, "\(g)")
        check("mixer 16-bit: the patch is 16-bit", lastPatch(w, wpx)?.bitsPerComponent == 16, "\(lastPatch(w, wpx)?.bitsPerComponent ?? 0)")
        session.tool = .smudge
        drag(w, from: CGPoint(x: 150, y: 20), to: CGPoint(x: 150, y: 90), handler: h)
        let sm = pixel16(w, 150, 85)
        check("smudge 16-bit: drags the green unclipped", abs(sm.1 - 0.9) < 0.02 && sm.0 < 0.15, "\(sm)")
        check("smudge 16-bit: the patch is 16-bit", lastPatch(w, wpx)?.bitsPerComponent == 16)
    }
}
