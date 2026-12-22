import CoreGraphics
import Testing
@testable import PhotonCore

struct QuickDevelopTests {
    @Test func stepsGoFromWhereEachPhotoIs() {
        var a = EditSettings(), b = EditSettings()
        a.light.exposure = -0.5; b.light.exposure = 1.2; b.light.contrast = 90
        a = QuickDevelop.nudge(a, .exposure, by: 1); b = QuickDevelop.nudge(b, .exposure, by: 1)
        #expect(a.light.exposure == 0.5 && b.light.exposure == 2.2)
        #expect(QuickDevelop.nudge(b, .contrast, by: 20).light.contrast == 100, "stops at the end of the slider")
    }

    @Test func thirdsOfAStopStayThirds() {
        var e = EditSettings(), seen: [Double] = []
        for _ in 0..<6 { e = QuickDevelop.nudge(e, .exposure, by: QuickDevelop.Control.exposure.step); seen.append(e.light.exposure) }
        #expect(seen == [0.33, 0.67, 1, 1.33, 1.67, 2])
        for _ in 0..<6 { e = QuickDevelop.nudge(e, .exposure, by: -QuickDevelop.Control.exposure.step) }
        #expect(e == EditSettings(), "and come back to nothing")
    }

    @Test func everyControlMovesOnlyItself() {
        for c in QuickDevelop.Control.allCases {
            let up = QuickDevelop.nudge(EditSettings(), c, by: c.bigStep)
            #expect(up != EditSettings(), "\(c)")
            #expect(QuickDevelop.nudge(up, c, by: -c.bigStep) == EditSettings(), "\(c)")
        }
        #expect(QuickDevelop.nudge(EditSettings(), .sharpening, by: -5).detail.sharpenAmount == 0)
    }

    @Test func aRAWsTemperatureMovesFromItsKelvin() {
        var e = EditSettings()
        e.light.setRAWWhiteBalance(kelvin: 4000, tint: 10)
        let k = QuickDevelop.nudge(e, .temperature, by: 5).light.effectiveWhiteBalance(asShotKelvin: 5000, asShotTint: 0)
        #expect(k.kelvin > 4100 && k.kelvin < 4200 && k.tint == 10, "warmer, from 4000 K: \(k)")
    }

    @Test func whiteBalanceAndCrop() {
        #expect(QuickDevelop.whiteBalance(EditSettings(), .tungsten, isRAW: true).light.whiteBalance.kelvin == 2850)
        #expect(QuickDevelop.whiteBalance(EditSettings(), .tungsten, isRAW: false) == EditSettings(), "a JPEG has no light source")
        let c = QuickDevelop.crop(EditSettings(), .r1x1, sourceSize: CGSize(width: 300, height: 200)).crop
        #expect(abs(c.w - 2.0 / 3) < 1e-9 && c.h == 1 && c.ratio == .r1x1)
        var turned = EditSettings(); turned.quarterTurns = 1
        let t = QuickDevelop.crop(turned, .r1x1, sourceSize: CGSize(width: 300, height: 200)).crop
        #expect(t.w == 1 && abs(t.h - 2.0 / 3) < 1e-9, "a turned photo is cropped as it stands")
    }
}
