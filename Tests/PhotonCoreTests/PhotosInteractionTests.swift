import Foundation
import Testing
@testable import PhotonCore

/// Logic behind Photos mode's Lightroom mouse behaviour (docs/photos-mode-interaction-audit.md).
@Suite struct PhotosInteractionTests {
    // MARK: Group resets (⌥ "Reset Tone", double-click a group label)

    @Test func eachGroupResetsOnlyItsOwnValues() {
        var e = EditSettings()
        e.light.exposure = 1; e.light.contrast = 20; e.light.texture = 10; e.light.vibrance = 15
        e.light.temperature = 12; e.hsl.hue[2] = 30; e.hsl.saturation[5] = -40; e.detail.sharpenAmount = 60
        e.detail.noiseColor = 25; e.effects.vignetteAmount = -30; e.effects.grainAmount = 20
        e.toneCurve.lights = 25; e.toneCurve.rgb = [CurvePoint(0, 0), CurvePoint(128, 150), CurvePoint(255, 255)]

        let tone = DevelopGroup.tone.resetting(e)
        #expect(tone.light.exposure == 0 && tone.light.contrast == 0)
        #expect(tone.light.texture == 10 && tone.light.vibrance == 15 && tone.light.temperature == 12)

        let presence = DevelopGroup.presence.resetting(e)
        #expect(presence.light.texture == 0 && presence.light.vibrance == 0 && presence.light.exposure == 1)

        #expect(DevelopGroup.whiteBalance.resetting(e).light.temperature == 0)
        #expect(DevelopGroup.hue.resetting(e).hsl.hue == [Double](repeating: 0, count: 8))
        #expect(DevelopGroup.hue.resetting(e).hsl.saturation[5] == -40)
        #expect(DevelopGroup.sharpening.resetting(e).detail.sharpenAmount == 0)
        #expect(DevelopGroup.sharpening.resetting(e).detail.noiseColor == 25)
        #expect(DevelopGroup.noiseReduction.resetting(e).detail.noiseColor == 0)

        let vignette = DevelopGroup.vignette.resetting(e)
        #expect(vignette.effects.vignetteAmount == 0 && vignette.effects.grainAmount == 20)
        #expect(DevelopGroup.grain.resetting(e).effects.grainAmount == 0)
        #expect(DevelopGroup.grain.resetting(e).effects.vignetteAmount == -30)

        let region = DevelopGroup.region.resetting(e)
        #expect(region.toneCurve.lights == 0 && region.toneCurve.rgb.count == 3)
    }

    @Test func groupsKnowWhenThereIsNothingToReset() {
        var e = EditSettings()
        #expect(DevelopGroup.allCases.allSatisfy { $0.isDefault(e) })
        e.light.blacks = -10
        #expect(!DevelopGroup.tone.isDefault(e) && DevelopGroup.presence.isDefault(e))
        #expect(DevelopGroup.tone.resetTitle == "Reset Tone")
    }

    @Test func groupsAreFoundByNameOrLabel() {
        #expect(DevelopGroup.named("tone") == .tone)
        #expect(DevelopGroup.named("Noise Reduction") == .noiseReduction)
        #expect(DevelopGroup.named("noise-reduction") == .noiseReduction)
        #expect(DevelopGroup.named("Post-Crop Vignetting") == .vignette)
        #expect(DevelopGroup.named("wb") == .whiteBalance)
        #expect(DevelopGroup.named("B&W Mix") == .bwMix)
        #expect(DevelopGroup.named("nope") == nil)
    }

    // MARK: History ▸ Clear History Above This Step

    @Test func clearingAboveAStepKeepsItAndWhatCameBefore() {
        var h = EditHistory()
        var a = EditSettings(), b = a, c = a
        b.light.exposure = 1; c.light.exposure = 2
        h.record(from: a, to: b); h.record(from: b, to: c)
        let now = h.jump(to: 1, from: c)
        #expect(now == b && h.canRedo)
        h.dropRedo()
        #expect(!h.canRedo && h.canUndo && h.count == 2)
        a.light.exposure = 0
        #expect(h.undo(from: now) == a)
    }

    // MARK: Panel headers: ⌘-click (expand / collapse all), Solo Mode

    @Test func expandAndCollapseAllActOnOneSide() {
        var l = WorkspaceLayout(left: DockLayout(panels: ["presets", "history"]), right: DockLayout(panels: ["basic", "detail", "effects"]))
        l.setAllCollapsed(true, in: .right)
        #expect(l.collapsed == ["basic", "detail", "effects"])
        l.toggleCollapsed("presets")
        l.setAllCollapsed(false, in: .right)
        #expect(l.collapsed == ["presets"])
    }

    @Test func soloOpensOnePanelAndFoldsTheRestOfItsDock() {
        var l = WorkspaceLayout(left: DockLayout(panels: ["presets", "history"]), right: DockLayout(panels: ["basic", "detail", "effects"]))
        l.collapsed = ["detail"]
        l.soloExpand("detail")
        #expect(l.collapsed == ["basic", "effects"])
        l.soloExpand("nowhere")                      // not docked: nothing changes
        #expect(l.collapsed == ["basic", "effects"])
    }

    // MARK: Tone curve points

    @Test func pointsAreFoundNearThePointerAndEndsNeverGo() {
        let pts = [CurvePoint(0, 0), CurvePoint(64, 50), CurvePoint(192, 210), CurvePoint(255, 255)]
        // a 255-point square: view x = curve x, view y = 255 - curve y
        #expect(CurveEditing.pointIndex(near: CGPoint(x: 66, y: 203), in: pts, side: 255) == 1)
        #expect(CurveEditing.pointIndex(near: CGPoint(x: 120, y: 120), in: pts, side: 255) == nil)
        #expect(CurveEditing.removing(1, from: pts) == [CurvePoint(0, 0), CurvePoint(192, 210), CurvePoint(255, 255)])
        #expect(CurveEditing.removing(0, from: pts) == pts)
        #expect(CurveEditing.removing(3, from: pts) == pts)
        #expect(!CurveEditing.canRemove(1, from: [CurvePoint(0, 0), CurvePoint(255, 255)]))
    }

    @Test func optionDragMovesAQuarterOfThePointer() {
        let p = CurveEditing.fineMove(CurvePoint(100, 100), by: CGSize(width: 40, height: -20), side: 255)
        #expect(abs(p.x - 110) < 1e-9 && abs(p.y - 105) < 1e-9)
    }

    @Test func pointCurvePresetsAreRecognised() {
        #expect(CurveEditing.presetName(ToneCurveParams.identity) == "Linear")
        #expect(CurveEditing.presetName(CurveEditing.strongContrast.reversed()) == "Strong Contrast")
        #expect(CurveEditing.presetName([CurvePoint(0, 0), CurvePoint(100, 120), CurvePoint(255, 255)]) == nil)
        // the contrast curves are S-shaped round the middle grey
        for c in [CurveEditing.mediumContrast, CurveEditing.strongContrast] {
            let f = LUT.curve(c)
            #expect(f(0.25) < 0.25 && f(0.75) > 0.75 && abs(f(0.5) - 0.5) < 0.01)
        }
    }

    // MARK: Histogram regions

    @Test func histogramRegionsRunBlacksToWhitesAndMoveTheirSlider() {
        #expect(HistogramRegion.at(0.02) == .blacks)
        #expect(HistogramRegion.at(0.2) == .shadows)
        #expect(HistogramRegion.at(0.5) == .exposure)
        #expect(HistogramRegion.at(0.8) == .highlights)
        #expect(HistogramRegion.at(0.97) == .whites && HistogramRegion.at(1.5) == .whites && HistogramRegion.at(-1) == .blacks)
        // the full width is 4 EV of exposure, in 0.05 steps; 200 on the others, clamped
        #expect(HistogramRegion.exposure.value(from: 0, dragged: 0.25) == 1)
        #expect(HistogramRegion.exposure.value(from: 4.5, dragged: 1) == 5)
        #expect(HistogramRegion.shadows.value(from: 10, dragged: -0.1) == -10)
        #expect(HistogramRegion.whites.value(from: 90, dragged: 0.5) == 100)
        var l = LightParams()
        l[keyPath: HistogramRegion.highlights.keyPath] = -30
        #expect(l.highlights == -30)
    }

    // MARK: Sliders: ↑ / ↓ under the pointer, scrubbing the number

    @Test func arrowStepsFollowLightroom() {
        #expect(SliderNudge.value(0, range: -100...100, step: 1, up: true, large: false) == 5)
        #expect(SliderNudge.value(0, range: -100...100, step: 1, up: false, large: true) == -20)
        #expect(SliderNudge.value(98, range: -100...100, step: 1, up: true, large: true) == 100)
        #expect(SliderNudge.value(0, range: -5...5, step: 0.05, up: true, large: false) == 0.1)
        #expect(abs(SliderNudge.value(0, range: -5...5, step: 0.05, up: true, large: true) - 0.35) < 1e-9)   // ⅓ EV on the 0.05 grid
        #expect(SliderNudge.value(1, range: 0.5...3, step: 0.1, up: true, large: false) == 1.1)
        #expect(SliderNudge.value(25, range: 0...100, step: 1, up: false, large: false) == 20)
    }

    @Test func scrubbingCoversTheRangeInAbout200Points() {
        #expect(SliderNudge.scrubbed(0, dx: 40, range: -5...5, step: 0.05) == 2)
        #expect(SliderNudge.scrubbed(0, dx: 30, range: -100...100, step: 1) == 30)
        #expect(SliderNudge.scrubbed(0, dx: -500, range: -100...100, step: 1) == -100)
        #expect(SliderNudge.scrubbed(1, dx: 3, range: 0.5...3, step: 0.1) == 1.3)
    }

    // MARK: Targeted Adjustment Tool

    @Test func colourIsSharedBetweenTheTwoNearestBands() {
        let red = TargetedAdjustment.bandWeights(hue: 0)
        #expect(red[ColorBand.red.rawValue] == 1 && red.reduce(0, +) == 1)
        let between = TargetedAdjustment.bandWeights(hue: 15)          // halfway red → orange
        #expect(abs(between[0] - 0.5) < 1e-9 && abs(between[1] - 0.5) < 1e-9)
        let wrap = TargetedAdjustment.bandWeights(hue: 337.5)          // halfway magenta → red
        #expect(abs(wrap[7] - 0.5) < 1e-9 && abs(wrap[0] - 0.5) < 1e-9)
        #expect(abs(TargetedAdjustment.hue(RGB(0, 0, 1)) - 240) < 1e-9)
    }

    @Test func draggingUpOnAColourRaisesItsBands() {
        let e = EditSettings()
        let blue = RGB(0.1, 0.2, 0.9)                                    // hue 232.5°: mostly blue, a little purple
        let t = TargetedAdjustment.saturation.target(for: blue, in: e)
        let after = TargetedAdjustment.saturation.apply(t, to: e, dy: -60)  // 60 points up
        let b = ColorBand.blue.rawValue, a = ColorBand.purple.rawValue
        #expect(after.hsl.saturation[b] == 25 && after.hsl.saturation[a] == 5)
        #expect(after.hsl.saturation[b] + after.hsl.saturation[a] == 30)
        #expect(after.hsl.saturation[ColorBand.red.rawValue] == 0 && after.hsl.hue == e.hsl.hue)
        let down = TargetedAdjustment.bwMix.apply(TargetedAdjustment.bwMix.target(for: blue, in: e), to: e, dy: 400)
        #expect(down.light.treatment.mix[b] < 0 && down.light.treatment.mix.allSatisfy { $0 >= -100 })
    }

    @Test func toneCurveTargetsTheRegionOfTheBrightness() {
        let e = EditSettings()
        func region(_ v: Double) -> Int? { TargetedAdjustment.toneCurve.target(for: RGB(v, v, v), in: e).region }
        #expect(region(0.1) == 0 && region(0.4) == 1 && region(0.6) == 2 && region(0.9) == 3)
        let t = TargetedAdjustment.toneCurve.target(for: RGB(0.6, 0.6, 0.6), in: e)
        let after = TargetedAdjustment.toneCurve.apply(t, to: e, dy: -40)
        #expect(after.toneCurve.lights == 20 && after.toneCurve.darks == 0)
    }
}
