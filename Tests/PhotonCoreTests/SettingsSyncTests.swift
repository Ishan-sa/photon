import Foundation
import Testing
@testable import PhotonCore

/// Auto Sync's rule: what changed on one photo changes on the others, and nothing else.
@Suite struct SettingsSyncTests {
    @Test func onlyWhatChangedGoes() {
        var before = EditSettings()
        before.light.exposure = 0.2; before.light.contrast = 10; before.hsl.hue[2] = 5
        var after = before
        after.light.exposure = 1; after.hsl.saturation[5] = -30; after.toneCurve.rgb = [CurvePoint(0, 10), CurvePoint(255, 240)]
        after.effects.grainAmount = 12
        var other = EditSettings()
        other.light.exposure = -2; other.light.contrast = 44; other.light.whiteBalance.kelvin = 4300; other.hsl.saturation[1] = 9
        other.toneCurve.lights = 7; other.effects.vignetteAmount = -20; other.crop = CropRect(x: 0.1, y: 0, w: 0.5, h: 0.5)
        var want = other
        want.light.exposure = 1; want.hsl.saturation[5] = -30; want.toneCurve.rgb = after.toneCurve.rgb; want.effects.grainAmount = 12
        let c = SettingsChange(from: before, to: after)
        #expect(c.apply(to: other) == want)
        #expect(!c.isEmpty && SettingsChange(from: before, to: before).isEmpty)
        #expect(c.apply(to: before) == after)
    }

    @Test func backToAsShotGoesToo() {
        var before = EditSettings()
        before.light.whiteBalance.kelvin = 4300
        var other = before
        other.light.whiteBalance.kelvin = 6000; other.light.exposure = 1
        let out = SettingsChange(from: before, to: EditSettings()).apply(to: other)
        #expect(out.light.whiteBalance.kelvin == nil && out.light.exposure == 1)
    }

    @Test func cropAndSlidersGoWhenTheyChange() {
        var after = EditSettings()
        after.crop = CropRect(x: 0, y: 0.1, w: 1, h: 0.8)
        var other = EditSettings()
        other.light.exposure = 1; other.transform.rotate = 2
        var out = SettingsChange(from: EditSettings(), to: after).apply(to: other)
        #expect(out.crop == after.crop && out.light.exposure == 1 && out.transform.rotate == 2)
        after = EditSettings(); after.transform.vertical = -12
        out = SettingsChange(from: EditSettings(), to: after).apply(to: other)
        #expect(out.transform.vertical == -12 && out.transform.rotate == 2 && out.crop.isFull)
    }

    @Test func uprightIsWorkedOutForEachAndTurnsStay() {
        var after = EditSettings()
        after.transform.upright = UprightCorrection(mode: .auto); after.transform.upright.matrix = Matrix3.scale(1.1, 1.1).m
        #expect(SettingsChange(from: EditSettings(), to: after).apply(to: EditSettings()).transform.upright == UprightCorrection(mode: .auto))
        let turned = EditSettings().rotated(clockwise: true, sourceSize: CGSize(width: 60, height: 40))
        #expect(SettingsChange(from: EditSettings(), to: turned).isEmpty)
        var cropped = EditSettings(); cropped.crop = CropRect(x: 0, y: 0, w: 0.5, h: 0.5)
        #expect(SettingsChange(from: cropped, to: cropped.rotated(clockwise: true, sourceSize: CGSize(width: 60, height: 40))).apply(to: cropped) == cropped,
                "turning one photo doesn't take the others' crop away")
    }

    @Test func layersAreFoundAgainByTheirIDs() {
        var l = Layer(.brightnessContrast(.init())); l.opacity = 1
        var a = EditSettings(); a.layers = [l]
        var mine = Layer(.brightnessContrast(.init())); mine.name = "Own"
        var other = EditSettings(); other.layers = [mine]
        other = SettingsChange(from: EditSettings(), to: a).apply(to: other)
        #expect(other.layers.map(\.id) == [mine.id, l.id])
        var b = a; b.layers[0].opacity = 0.4
        other = SettingsChange(from: a, to: b).apply(to: other)
        #expect(other.layers[1].opacity == 0.4 && other.layers[0] == mine)
        other = SettingsChange(from: b, to: EditSettings()).apply(to: other)
        #expect(other.layers == [mine], "deleted here, deleted there")
    }

    @Test func healingGoesAndRemoveFillsStay() {
        var r = Retouch()
        r.fills = [FillPatch(file: "a.png", x: 0, y: 0, w: 0.1, h: 0.1, engine: "content-aware")]
        var a = EditSettings(); a.layers = [Layer(.retouch(r))]
        let c = SettingsChange(from: EditSettings(), to: a)
        #expect(c.leavesFills && c.apply(to: EditSettings()).layers.isEmpty, "a fill is a picture of this photo")
        var b = a
        if case .retouch(var p) = b.layers[0].adjustment {
            p.strokes = [RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.05, hardness: 1), dx: 0.1, dy: 0)]
            b.layers[0].adjustment = .retouch(p)
        }
        let out = SettingsChange(from: EditSettings(), to: b).apply(to: EditSettings())
        #expect(out.layers.count == 1)
        if case .retouch(let p) = out.layers[0].adjustment { #expect(p.strokes.count == 1 && p.fills.isEmpty) }
    }

    @Test func exposureFitsThePhoto() throws {
        var hdr = EditSettings(); hdr.light.exposure = 8.5
        let jpg = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString).jpg")
        #expect(hdr.fitting(jpg).light.exposure == 5)
        hdr.light.exposure = -7
        #expect(hdr.fitting(jpg).light.exposure == -5)
        hdr.light.exposure = 4.2
        #expect(hdr.fitting(jpg).light.exposure == 4.2)
    }

    @Test func twoHundredPhotosAreQuick() {
        var after = EditSettings(); after.light.exposure = 0.7
        let c = SettingsChange(from: EditSettings(), to: after)
        var others: [EditSettings] = (0..<200).map { i in var e = EditSettings(); e.light.contrast = Double(i + 1); return e }
        let t = Date()
        for i in others.indices { others[i] = c.apply(to: others[i]) }
        #expect(others.allSatisfy { $0.light.exposure == 0.7 })
        #expect(Date().timeIntervalSince(t) < 1.5)
    }
}
