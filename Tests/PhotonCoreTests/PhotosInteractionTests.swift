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
}
