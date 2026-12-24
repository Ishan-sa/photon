import Foundation
import Testing
@testable import PhotonCore

/// A catalog's develop settings as Photon's.
@Suite struct LightroomDevelopTests {
    private func convert(_ s: String, raw: Bool = true, size: (Double, Double) = (6000, 4000), shown: Int = 1, file: Int = 1, cropped: (Double, Double)? = nil) throws -> LightroomDevelop.Result {
        try #require(LightroomDevelop.convert("s = { \(s) }", photo: .init(isRAW: raw, width: size.0, height: size.1, shown: shown, file: file, cropped: cropped.map { ($0.0, $0.1) })))
    }
    private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }

    @Test func knowsAnUntouchedPhoto() throws {
        #expect(try convert(LightroomSampleCatalog.defaults(raw: true)).isStarting)
        #expect(try convert(LightroomSampleCatalog.defaults(raw: false), raw: false).isStarting)
        #expect(try !convert(LightroomSampleCatalog.defaults(raw: true) + ", Clarity2012 = 5").isStarting)
        #expect(LightroomDevelop.convert("not a table", photo: .init(isRAW: true, width: 1, height: 1)) == nil)
        #expect(LightroomDevelop.convert("", photo: .init(isRAW: true, width: 1, height: 1)) == nil)
    }

    @Test func mapsTheSliders() throws {
        let r = try convert("""
        Exposure2012 = 0.35, Highlights2012 = -40, WhiteBalance = "Custom", Temperature = 4300, Tint = 12, Sharpness = 55, HueAdjustmentBlue = -12,
        ToneCurvePV2012 = { 0, 10, 128, 140, 255, 250 }, ToneCurvePV2012Red = { 0, 0, 255, 240 }, ParametricDarks = -15, ParametricMidtoneSplit = 45,
        SplitToningShadowHue = 210, SplitToningShadowSaturation = 14, SplitToningHighlightHue = 40, SplitToningHighlightSaturation = 9, SplitToningBalance = 20,
        ColorGradeMidtoneHue = 100, ColorGradeMidtoneSat = 5, ColorGradeBlending = 60, ColorGradeGlobalLum = 4,
        BlueSaturation = 25, ShadowTint = -6, VignetteAmount = 30, VignetteMidpoint = 40, ProcessVersion = "15.4", Look = { Name = "Adobe Vivid", Amount = 0.5 }
        """)
        let e = r.settings
        #expect(e.light.exposure == 0.35 && e.light.highlights == -40 && e.light.whiteBalance == WhiteBalance(kelvin: AdobeWhiteBalance.decoder(kelvin: 4300, tint: 12).kelvin, tint: AdobeWhiteBalance.decoder(kelvin: 4300, tint: 12).tint))
        #expect(e.detail.sharpenAmount == 55 && e.hsl.hue[5] == -12)
        #expect(e.toneCurve.rgb == [CurvePoint(0, 10), CurvePoint(128, 140), CurvePoint(255, 250)] && e.toneCurve.red.last == CurvePoint(255, 240) && e.toneCurve.darks == -15 && e.toneCurve.midSplit == 45)
        #expect(e.colorGrading.shadows == GradeWheel(hue: 210, saturation: 14) && e.colorGrading.highlights.hue == 40 && e.colorGrading.balance == 20 && e.colorGrading.blending == 60)
        #expect(e.colorGrading.midtones.saturation == 5 && e.colorGrading.global.luminance == 4)
        #expect(e.calibration.blueSaturation == 25 && e.calibration.shadowsTint == -6 && e.lens.vignetting == 30 && e.lens.vignettingMidpoint == 40)
        #expect(e.light.profile == ProfileSetting(name: "vivid", amount: 50))
        #expect(r.dropped.isEmpty && !r.isStarting)
    }

    @Test func aJPEGHasItsOwnWhiteBalance() throws {
        let e = try convert("Temperature = 5200, Tint = 7, IncrementalTemperature = -12, IncrementalTint = 4, WhiteBalance = \"Custom\"", raw: false).settings
        #expect(e.light.temperature == -12 && e.light.tint == 4 && e.light.whiteBalance.kelvin == nil)
    }

    @Test func blackAndWhiteKeepsItsMix() throws {
        let e = try convert("ConvertToGrayscale = true, GrayMixerRed = 10, GrayMixerBlue = -30").settings
        #expect(e.light.treatment == Treatment(monochrome: true, mix: [10, 0, 0, 0, 0, -30, 0, 0]))
        #expect(try convert("ConvertToGrayscale = false, GrayMixerRed = 10").settings.light.treatment.isDefault)
    }

    @Test func splitToningFromBeforeColorGradingIsAFullBlend() throws {
        #expect(try convert("SplitToningShadowHue = 210, SplitToningShadowSaturation = 14").settings.colorGrading.blending == 100)
    }

    @Test func aStraightCropComesAsItIs() throws {
        let e = try convert("CropLeft = 0.1, CropTop = 0.2, CropRight = 0.9, CropBottom = 0.7, CropAngle = 0").settings
        #expect(near(e.crop.x, 0.1) && near(e.crop.y, 0.2) && near(e.crop.w, 0.8) && near(e.crop.h, 0.5) && e.transform == TransformParams())
        // a photo on its side: the crop is in the picture as it was taken
        let t = try convert("CropLeft = 0.1, CropTop = 0.2, CropRight = 0.9, CropBottom = 0.7", shown: 8, file: 8).settings
        #expect(near(t.crop.x, 0.2) && near(t.crop.y, 0.1) && near(t.crop.w, 0.5) && near(t.crop.h, 0.8) && t.quarterTurns == 0)
    }

    /// The crop's corners, back on the photo, are where Lightroom has them.
    @Test(arguments: [5.0, -7.5, 30], [(1, 1), (8, 8), (6, 1)]) func anAngledCropLandsOnTheSamePicture(angle: Double, turned: (Int, Int)) throws {
        // a 3000 × 2000 crop about (2900, 2050), its corners turned back onto the photo
        let W = 6000.0, H = 4000.0, q = angle * .pi / 180
        func corner(_ x: Double, _ y: Double) -> (Double, Double) { ((2900 + x * cos(q) - y * sin(q)) / W, (2050 + x * sin(q) + y * cos(q)) / H) }
        let a = corner(-1500, -1000), b = corner(1500, 1000)
        let e = try convert("CropLeft = \(a.0), CropTop = \(a.1), CropRight = \(b.0), CropBottom = \(b.1), CropAngle = \(angle)", shown: turned.0, file: turned.1, cropped: (3000, 2000)).settings
        let sideways = turned.0 >= 5, w = sideways ? H : W, h = sideways ? W : H
        #expect(e.quarterTurns == (turned.0 == turned.1 ? 0 : 1))
        let s = e.transform.scale / 100
        #expect(near(e.crop.w * w / s, sideways ? 2000 : 3000, 1) && near(e.crop.h * h / s, sideways ? 3000 : 2000, 1))
        #expect(e.crop.x >= 0 && e.crop.y >= 0 && e.crop.x + e.crop.w <= 1 + 1e-9 && e.crop.y + e.crop.h <= 1 + 1e-9)
        let m = Geometry.outputMatrix(e.transform, width: w, height: h).inverse()
        let back = [(e.crop.x, e.crop.y), (e.crop.x + e.crop.w, e.crop.y), (e.crop.x + e.crop.w, e.crop.y + e.crop.h), (e.crop.x, e.crop.y + e.crop.h)].map { m.apply($0.0 * w, $0.1 * h) }
        for p in [(-1500.0, -1000.0), (1500, -1000), (1500, 1000), (-1500, 1000)] {
            let c = corner(p.0, p.1), want = LightroomDevelop.shown(c.0, c.1, turned.0)
            #expect(back.contains { hypot($0.x - want.x * w, $0.y - want.y * h) < 2 })
        }
    }

    @Test func turnsAsLightroomShowsIt() throws {
        #expect(LightroomDevelop.exif("AB") == 1 && LightroomDevelop.exif("BC") == 6 && LightroomDevelop.exif("CD") == 3 && LightroomDevelop.exif("DA") == 8 && LightroomDevelop.exif(nil) == nil)
        #expect(LightroomDevelop.turns(from: 1, to: 6) == 1 && LightroomDevelop.turns(from: 8, to: 1) == 1 && LightroomDevelop.turns(from: 6, to: 3) == 1 && LightroomDevelop.turns(from: 1, to: 8) == 3)
        #expect(LightroomDevelop.turns(from: 1, to: 2) == nil)
        #expect(try convert("Exposure2012 = 1", shown: 2).dropped == ["Flip"])
    }

    /// Vertical at −49 widens the top; the largest crop it leaves, as Lightroom made it.
    @Test func verticalWidensTheTop() throws {
        let e = try convert("PerspectiveVertical = -49, CropLeft = 0.0743, CropTop = 0, CropRight = 0.9257, CropBottom = 0.8513").settings
        let m = Geometry.outputMatrix(e.transform, width: 6000, height: 4000).inverse()
        let a = m.apply(e.crop.x * 6000, (e.crop.y + e.crop.h) * 4000), t = m.apply(e.crop.x * 6000, e.crop.y * 4000)
        #expect(abs(a.x) < 60 && t.x > 700)                          // the bottom corner on the photo's edge, the top one well inside
        #expect(near(e.crop.w, 0.8514, 0.02))
    }

    @Test func mapsMasks() throws {
        let r = try convert("""
        MaskGroupBasedCorrections = {
          { CorrectionActive = true, CorrectionAmount = 1, CorrectionName = "Sky", LocalExposure2012 = -0.25, LocalSaturation = 0.2, LocalHue = 0.1, LocalCurveRefineSaturation = 100,
            CorrectionMasks = {
              { What = "Mask/Gradient", MaskActive = true, MaskBlendMode = 0, MaskInverted = false, ZeroX = 0.5, ZeroY = 0.6, FullX = 0.5, FullY = 0.2 },
              { What = "Mask/Image", MaskSubType = 1, MaskActive = true, MaskBlendMode = 1, MaskInverted = true },
            } },
          { CorrectionActive = false, CorrectionAmount = 0.5, LocalContrast2012 = 0.4, CorrectionMasks = {
              { What = "Mask/CircularGradient", MaskActive = true, MaskBlendMode = 0, Top = 0.2, Left = 0.4, Bottom = 0.4, Right = 0.6, Angle = 0, Feather = 50, Flipped = true },
              { What = "Mask/RangeMask", MaskActive = true, MaskBlendMode = 1, MaskInverted = false, CorrectionRangeMask = { Type = 2, Invert = false, LumRange = "0.4 0.5 0.9 1" } },
            } },
          { CorrectionActive = true, LocalTexture = 0.3, CorrectionMasks = {
              { What = "Mask/Paint", MaskActive = true, MaskValue = 1, Radius = 0.02, Flow = 0.8, CenterWeight = 0.3, Dabs = { "d 0.1 0.1", "d 0.12 0.1", "r 0.05", "d 0.13 0.1", "d 0.8 0.8" } },
              { What = "Mask/Paint", MaskActive = true, MaskValue = 0, Radius = 0.02, Dabs = { "d 0.1 0.1" } },
            } },
          { CorrectionActive = true, LocalTexture = 0.3, CorrectionMasks = { { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 50002, MaskActive = true } } },
        }
        """)
        let l = r.settings.layers
        #expect(l.count == 3)
        guard l.count == 3 else { return }
        #expect(l[0].name == "Sky" && l[0].visible && l[0].mask?.items == [MaskItem(.add, .linear(x1: 0.5, y1: 0.2, x2: 0.5, y2: 0.6)), MaskItem(.subtract, .subject)] && l[0].mask?.base == 0)
        if case .develop(let d) = l[0].adjustment { #expect(d.light.exposure == -1 && near(d.light.saturation, 20)) } else { Issue.record("not an adjustment") }
        #expect(!l[1].visible)
        if case .radial(let cx, let cy, let rx, let ry, let f)? = l[1].mask?.items.first?.shape {
            #expect(near(cx, 0.5) && near(cy, 0.3) && near(rx, 0.1) && near(ry, 0.1) && f == 0.5 && l[1].mask?.items.first?.inverted == false)
        } else { Issue.record("no ellipse") }
        #expect(l[1].mask?.items.last?.intersects == true)
        if case .develop(let d) = l[1].adjustment { #expect(near(d.light.contrast, 20)) }
        let brush = l[2].mask?.items ?? []
        #expect(brush.count == 4 && brush.last?.op == .subtract)                                       // 0.02 wide, 0.05 wide, lifted, the eraser
        if case .stroke(let s)? = brush.first?.shape { #expect(s.points.count == 2 && near(s.size, 0.04) && s.flow == 0.8 && s.hardness == 0.3) }
        #expect(r.dropped == ["Mask adjustment: Hue", "AI masks: objects and landscape parts", "Masks of a kind Photon doesn't have"])
        #expect(r.approximate == ["AI masks (found again by Photon)"])
    }

    @Test func masksTurnWithThePhoto() throws {
        let m = "MaskGroupBasedCorrections = { { CorrectionActive = true, LocalTexture = 0.3, CorrectionMasks = { { What = \"Mask/Paint\", MaskActive = true, MaskValue = 1, Radius = 0.03, Dabs = { \"d 0.1 0.2\" } } } } }"
        let e = try convert(m, shown: 8, file: 8).settings
        guard case .stroke(let s)? = e.layers.first?.mask?.items.first?.shape else { Issue.record("no stroke"); return }
        #expect(near(s.points[0].x, 0.2) && near(s.points[0].y, 0.9) && near(s.size, 0.06 * 6000 / 4000))
    }

    @Test func mapsHealingSpots() throws {
        let r = try convert("""
        RetouchAreas = {
          { SpotType = "clone", Opacity = 0.8, Feather = 0.25, SourceX = 0.3, OffsetY = 0.4, Masks = { { What = "Mask/Ellipse", MaskActive = true, MaskValue = 1, X = 0.5, Y = 0.5, SizeX = 0.01, SizeY = 0.01 } } },
          { SpotType = "heal_patchmatch", fill_method = "firefly", Masks = { { What = "Mask/Paint", MaskActive = true, MaskValue = 1, Radius = 0.01, Dabs = { "d 0.1 0.1" } } } },
        }
        """)
        guard case .retouch(let t)? = r.settings.layers.first?.adjustment, let s = t.strokes.first else { Issue.record("no healing"); return }
        #expect(t.strokes.count == 1 && !s.heal && near(s.dx, -0.2) && near(s.dy, -0.1) && near(s.stroke.size, 0.02) && s.stroke.opacity == 0.8 && s.stroke.hardness == 0.75)
        #expect(r.dropped == ["Remove tool areas (Content-Aware and Generative)"])
        let old = try convert("RetouchInfo = { \"centerX = 0.500000, centerY = 0.250000, radius = 0.010000, sourceState = sourceSetExplicitly, sourceX = 0.600000, sourceY = 0.250000, spotType = heal\" }").settings
        guard case .retouch(let u)? = old.layers.first?.adjustment, let v = u.strokes.first else { Issue.record("no old spot"); return }
        #expect(v.heal && near(v.dx, 0.1) && near(v.dy, 0))
    }

    @Test func namesWhatDoesNotComeAcross() throws {
        let r = try convert("""
        PointColors = { "1 2 3" }, CameraProfile = "Camera FL", RedEyeInfo = { "x" }, FilterList = { { a = 1 } }, PerspectiveUpright = 5,
        LensProfileEnable = 1, LensProfileDistortionScale = 80, LensProfileVignettingScale = 150, PostCropVignetteAmount = -20, PostCropVignetteStyle = 3
        """)
        #expect(Set(r.dropped) == ["Point Color", "Camera profile “Camera FL”", "Red eye corrections", "Enhance (Denoise, Super Resolution)", "Upright: Guided",
                                   "Lens profile: Distortion amount", "Post-crop vignette: Color Priority and Paint Overlay"])
        #expect(try convert("ProcessVersion = \"5.7\", Exposure = 0.5, FillLight = 20, Brightness = 50").dropped == ["Fill Light (process version from before 2012)"])
        // damaged numbers never reach the settings
        let bad = try convert("Exposure2012 = 1e999, CropLeft = 0.5, CropRight = 0.5, CropAngle = 0, MaskGroupBasedCorrections = { { LocalTexture = 0.3, CorrectionMasks = { { What = \"Mask/Paint\", Dabs = { \"d nan 1\", \"d\", 5 } } } } }").settings
        #expect(bad.crop.isFull && bad.layers.isEmpty && bad.light.exposure.isFinite)
    }

    @Test func lensBlurAndHDRComeAcross() throws {
        let r = try convert("""
        HDREditMode = 1, HDRMaxValue = 2.5, SDRBrightness = 15, SDRBlend = -20,
        LensBlur = { Active = true, BlurAmount = 70, BokehShape = 0, BokehShapeDetail = 1, CatEyeAmount = 0, FocalRange = "-46 0 24 70", FocalRangeSource = 2, HighlightsBoost = 35, SphericalAberration = 0, Version = 1 }
        """)
        #expect(r.settings.hdr.enabled && r.settings.hdr.limit == 2.5 && r.settings.hdr.sdr.brightness == 15 && r.settings.hdr.sdr.saturation == -20)
        let b = r.settings.lensBlur
        #expect(b.active && b.amount == 70 && b.boost == 35 && b.shape == .blade && b.range == FocalRange(nearEdge: -46, near: 0, far: 24, farEdge: 70))
        #expect(r.dropped.isEmpty && r.approximate == ["Lens Blur (Photon works out the depth itself)"])
        // switched off: its settings come along, and nothing looks different
        let off = try convert("LensBlur = { Active = false, BlurAmount = 70 }")
        #expect(!off.settings.lensBlur.active && off.settings.lensBlur.amount == 70 && off.approximate.isEmpty)
    }
}
