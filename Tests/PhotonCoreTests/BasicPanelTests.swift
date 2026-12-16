import Testing
import CoreImage
import Foundation
@testable import PhotonCore

// White balance (Kelvin for RAW), Profile and Treatment: the top of the Basic panel.

/// A Sony ARW to test RAW white balance on. Set PHOTON_TEST_RAW to use another file; the RAW
/// tests are skipped when there is none.
private let rawPath = ProcessInfo.processInfo.environment["PHOTON_TEST_RAW"]
    ?? "/private/tmp/claude-501/s/506435057657/scratchpad/ptest/DSC03866.ARW"
private let haveRAW = FileManager.default.fileExists(atPath: rawPath)

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat patch whose gamma-2.2 value is (r, g, b).
private func patch(_ r: Double, _ g: Double, _ b: Double, size: CGFloat = 8) -> CIImage {
    CIImage(color: CIColor(red: pow(r, 2.2), green: pow(g, 2.2), blue: pow(b, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// Gamma-2.2 RGB of the first pixel.
private func value(_ img: CIImage) -> (Double, Double, Double) {
    let px = TestImages.pixels(img.cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
    func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
    return (e(px.p[0]), e(px.p[1]), e(px.p[2]))
}

/// Mean linear RGB.
private func mean(_ img: CIImage) -> (Double, Double, Double) { AutoWhiteBalance.meanRGB(img) }

/// Colour patches across the hue circle plus greys, as one strip.
private let swatches: [(Double, Double, Double)] = [
    (0.85, 0.2, 0.15), (0.9, 0.55, 0.2), (0.85, 0.8, 0.2), (0.3, 0.7, 0.25), (0.2, 0.7, 0.75),
    (0.2, 0.35, 0.85), (0.5, 0.25, 0.8), (0.8, 0.25, 0.6), (0.82, 0.62, 0.5), (0.5, 0.5, 0.5), (0.1, 0.1, 0.1), (0.95, 0.95, 0.95),
]
private func strip() -> CIImage {
    swatches.enumerated().map { i, c in patch(c.0, c.1, c.2).transformed(by: CGAffineTransform(translationX: CGFloat(i) * 8, y: 0)) }
        .reduce(CIImage.empty()) { $1.composited(over: $0) }
}
private func stripValues(_ img: CIImage) -> [(Double, Double, Double)] {
    (0..<swatches.count).map { i in value(img.transformed(by: CGAffineTransform(translationX: -CGFloat(i) * 8 - 4, y: -4))) }
}

private func light(_ build: (inout LightParams) -> Void) -> LightParams { var l = LightParams(); build(&l); return l }

private func writePNG(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (URL, URL) {
    let dir = TestImages.dir()
    let url = dir.appendingPathComponent("p.png")
    TestImages.write(TestImages.cgImage(32, 32) { x, y in
        // a warm-cast scene: a few tones, all pushed orange
        let k = Double((x / 8 + y / 8) % 3) * 0.25 + 0.5
        return (UInt8(Double(r) * k), UInt8(Double(g) * k), UInt8(Double(b) * k))
    }, to: url)
    return (dir, url)
}

// MARK: White balance

@Test(.enabled(if: haveRAW)) func rawReadsAsShotKelvin() throws {
    let src = try SourceImage(url: URL(fileURLWithPath: rawPath), isRAW: true)
    let f = try #require(CIRAWFilter(imageURL: URL(fileURLWithPath: rawPath)))
    let wb = try #require(src.asShotWhiteBalance)
    #expect(abs(wb.kelvin - Double(f.neutralTemperature)) < 0.01 && abs(wb.tint - Double(f.neutralTint)) < 0.01)
    #expect(WhiteBalance.kelvinRange.contains(wb.kelvin))
    // untouched settings show the as-shot values and render with them
    let shown = try #require(src.whiteBalance(LightParams()))
    #expect(shown.kelvin == wb.kelvin && shown.tint == wb.tint)
    #expect(LightParams().whiteBalanceMode(isRAW: true) == .asShot)
}

@Test(.enabled(if: haveRAW)) func rawKelvinRendersAndRoundTrips() throws {
    let src = try SourceImage(url: URL(fileURLWithPath: rawPath), isRAW: true)
    let asShot = mean(src.image(light: LightParams(), maxDimension: 200))
    var l = LightParams()
    l.setRAWWhiteBalance(kelvin: 3200, tint: 0)
    #expect(src.whiteBalance(l)?.kelvin == 3200)
    let cool = mean(src.image(light: l, maxDimension: 200))
    #expect(cool.2 / cool.0 > asShot.2 / asShot.0 * 1.3)          // 3,200 K on a daylight scene: much bluer
    l.setRAWWhiteBalance(kelvin: 9000, tint: 0)
    let warm = mean(src.image(light: l, maxDimension: 200))
    #expect(warm.2 / warm.0 < asShot.2 / asShot.0)
    l.setRAWWhiteBalance(kelvin: 9000, tint: 40)
    let magenta = mean(src.image(light: l, maxDimension: 200))
    #expect(magenta.1 / (magenta.0 + magenta.2) < warm.1 / (warm.0 + warm.2) * 0.95)   // + tint = magenta
    // the same settings through JSON render the same
    let back = try JSONDecoder().decode(LightParams.self, from: JSONEncoder().encode(l))
    #expect(back == l && back.whiteBalance.kelvin == 9000 && back.whiteBalance.tint == 40)
    // relative sliders still apply on top of Kelvin (the Develop eyedropper tool sets them)
    l.temperature = 100
    #expect(abs((src.whiteBalance(l)?.kelvin ?? 0) - 18000) < 0.01)
}

@Test func kelvinValuesRoundTripThroughSettings() throws {
    var e = EditSettings()
    e.light.setRAWWhiteBalance(kelvin: 5450, tint: -12, mode: nil)
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back.light.whiteBalance == WhiteBalance(kelvin: 5450, tint: -12))
    // the harness's flat alias
    let flat = try JSONDecoder().decode(LightParams.self, from: Data(#"{"kelvin": 3200, "kelvinTint": 7}"#.utf8))
    #expect(flat.whiteBalance.kelvin == 3200 && flat.whiteBalance.tint == 7)
    // out-of-range values are clamped, junk ignored
    let odd = try JSONDecoder().decode(LightParams.self, from: Data(#"{"whiteBalance": {"kelvin": 90000, "tint": -400, "mode": "moonlight"}}"#.utf8))
    #expect(odd.whiteBalance == WhiteBalance(kelvin: 50000, tint: -150))
    let junk = try JSONDecoder().decode(LightParams.self, from: Data(#"{"whiteBalance": "warm", "exposure": 0.5}"#.utf8))
    #expect(junk.whiteBalance.isDefault && junk.exposure == 0.5)
}

@Test func kelvinSliderScale() {
    #expect(abs(KelvinScale.position(2000)) < 1e-9 && abs(KelvinScale.position(50000) - 1) < 1e-9)
    let mid = KelvinScale.position(5500)
    #expect(mid > 0.4 && mid < 0.55)
    var last = -1.0
    for k in stride(from: 2000.0, through: 50000, by: 500) {
        let p = KelvinScale.position(k)
        #expect(p > last)
        last = p
        #expect(abs(KelvinScale.kelvin(p) - k) < 0.5)
    }
}

@Test func whiteBalancePresetsMapToKelvin() {
    let expected: [WhiteBalanceMode: Double] = [.daylight: 5500, .cloudy: 6500, .shade: 7500, .tungsten: 2850, .fluorescent: 3800, .flash: 5500]
    for (m, k) in expected { #expect(m.preset?.kelvin == k) }
    #expect(WhiteBalanceMode.asShot.preset == nil && WhiteBalanceMode.auto.preset == nil && WhiteBalanceMode.custom.preset == nil)
    for m in WhiteBalanceMode.allCases {
        guard let p = m.preset else { continue }
        var l = LightParams()
        l.setRAWWhiteBalance(kelvin: p.kelvin, tint: p.tint, mode: m)
        #expect(l.whiteBalanceMode(isRAW: true) == m)
        // moving a slider afterwards makes it Custom
        var moved = l
        moved.setRAWWhiteBalance(kelvin: p.kelvin + 100, tint: p.tint)
        #expect(moved.whiteBalanceMode(isRAW: true) == .custom)
    }
    // values that happen to match a preset show it even without the stored choice
    var l = LightParams()
    l.setRAWWhiteBalance(kelvin: 2850, tint: 0)
    #expect(l.whiteBalanceMode(isRAW: true) == .tungsten)
    // a relative nudge on top is Custom; going back to As Shot clears it all
    l.temperature = 5
    #expect(l.whiteBalanceMode(isRAW: true) == .custom)
    l.resetWhiteBalance()
    #expect(l.whiteBalanceMode(isRAW: true) == .asShot && l.isDefault)
    #expect(WhiteBalanceMode.menu(isRAW: false) == [.asShot, .auto, .custom])
    #expect(WhiteBalanceMode.menu(isRAW: true).count == 9)
}

@Test(.enabled(if: haveRAW)) func oldRelativeSidecarRendersAsBefore() throws {
    let e = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"light": {"temperature": 30, "tint": -10, "exposure": 0.2}}"#.utf8))
    #expect(e.light.whiteBalance.isDefault && e.light.profile.isDefault && e.light.treatment.isDefault)
    let src = try SourceImage(url: URL(fileURLWithPath: rawPath), isRAW: true)
    let ours = src.image(light: e.light, maxDimension: 160)
    // exactly the old formula, straight on the decoder
    let f = try #require(CIRAWFilter(imageURL: URL(fileURLWithPath: rawPath)))
    _ = f.outputImage          // as SourceImage does when it opens the file
    f.scaleFactor = Float(160 / max(src.size.width, src.size.height))
    f.isDraftModeEnabled = true
    f.boostAmount = RAWDefaults.boostAmount
    if f.isLocalToneMapSupported { f.localToneMapAmount = RAWDefaults.localToneMapAmount }
    if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = false }
    f.exposure = RAWDefaults.exposureOffset + 0.2
    f.neutralTemperature = f.neutralTemperature * Float(pow(2, 0.3))
    f.neutralTint = f.neutralTint + Float(-10 * 1.5)
    let out = try #require(f.outputImage)
    let old = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    let a = TestImages.srgb8(ours), b = TestImages.srgb8(old)
    #expect(a.w == b.w && a.h == b.h)
    #expect(a.p == b.p)
    #expect(e.light.whiteBalanceMode(isRAW: true) == .custom)
}

@Test func untouchedSidecarsDontGrow() throws {
    var l = LightParams(); l.exposure = 0.4; l.temperature = 12
    let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as! [String: Any]
    #expect(obj["whiteBalance"] == nil && obj["profile"] == nil && obj["treatment"] == nil)
    #expect(obj["temperature"] as? Double == 12)
    #expect(try JSONDecoder().decode(LightParams.self, from: JSONEncoder().encode(l)) == l)
}

@Test func rasterPhotosKeepRelativeWhiteBalance() throws {
    let (dir, url) = writePNG(200, 140, 90)
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = try SourceImage(url: url, isRAW: false)
    #expect(src.asShotWhiteBalance == nil && src.whiteBalance(LightParams()) == nil)
    // Kelvin means nothing to a JPEG: it renders as if unset
    var k = LightParams(); k.whiteBalance = WhiteBalance(kelvin: 3000, tint: 50)
    #expect(TestImages.srgb8(src.image(light: k, maxDimension: nil)).p == TestImages.srgb8(src.image(light: LightParams(), maxDimension: nil)).p)
    // the relative slider still works
    let warm = mean(src.image(light: light { $0.temperature = 40 }, maxDimension: nil))
    let base = mean(src.image(light: LightParams(), maxDimension: nil))
    #expect(warm.0 / warm.2 > base.0 / base.2)
}

@Test func autoWhiteBalanceOnAJPEGIsRelative() throws {
    let (dir, url) = writePNG(205, 185, 165)
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = try SourceImage(url: url, isRAW: false)
    let l = AutoWhiteBalance.auto(src, light: LightParams())
    #expect(l.whiteBalance.kelvin == nil && l.whiteBalance.mode == .auto)
    #expect(l.temperature < -10)                                    // an orange cast gets cooled
    #expect(l.whiteBalanceMode(isRAW: false) == .auto)
    let m = mean(src.image(light: l, maxDimension: nil))
    #expect(abs(log(m.2 / m.0)) < 0.08 && abs(log(m.1 / ((m.0 + m.2) / 2))) < 0.08)
}

@Test(.enabled(if: haveRAW)) func autoWhiteBalanceOnARAWGivesKelvin() throws {
    let src = try SourceImage(url: URL(fileURLWithPath: rawPath), isRAW: true)
    let l = AutoWhiteBalance.auto(src, light: LightParams())
    let k = try #require(l.whiteBalance.kelvin), t = try #require(l.whiteBalance.tint)
    #expect(k > 2500 && k < 12000 && abs(t) < 60)
    #expect(l.temperature == 0 && l.tint == 0 && l.whiteBalanceMode(isRAW: true) == .auto)
    let m = mean(src.image(light: l, maxDimension: 256))
    #expect(abs(log(m.2 / m.0)) < 0.05 && abs(log(m.1 / ((m.0 + m.2) / 2))) < 0.05)
    // the eyedropper on the photo's centre also lands on a sane Kelvin
    var e = EditSettings(); e.light = l
    let n = AutoWhiteBalance.neutral(src, e, at: CGPoint(x: 0.5, y: 0.5))
    #expect(WhiteBalance.kelvinRange.contains(n.whiteBalance.kelvin ?? 0) && n.temperature == 0)
}

// MARK: Profile and Treatment

@Test func colorProfileIsIdentity() {
    let img = strip()
    #expect(Profiles.apply(img, LightParams()) === img)
    #expect(Profiles.apply(img, light { $0.profile = ProfileSetting(name: "nonsense") }) === img)
    #expect(Profiles.apply(img, light { $0.profile.amount = 170 }) === img)
}

@Test func profileAmountZeroIsIdentity() {
    let img = strip()
    let before = stripValues(img)
    for look in Profiles.colorLooks {
        let out = stripValues(Profiles.apply(img, light { $0.profile = ProfileSetting(name: look.id, amount: 0) }))
        for (a, b) in zip(before, out) {
            #expect(abs(a.0 - b.0) < 1e-3 && abs(a.1 - b.1) < 1e-3 && abs(a.2 - b.2) < 1e-3, "\(look.id)")
        }
    }
}

@Test func colorProfilesChangeTheLookInTheRightDirection() {
    let img = strip()
    func sat(_ c: (Double, Double, Double)) -> Double { max(c.0, c.1, c.2) - min(c.0, c.1, c.2) }
    func avgSat(_ v: [(Double, Double, Double)]) -> Double { v.prefix(8).map(sat).reduce(0, +) / 8 }
    let base = stripValues(img)
    let vivid = stripValues(Profiles.apply(img, light { $0.profile.name = "vivid" }))
    let neutral = stripValues(Profiles.apply(img, light { $0.profile.name = "neutral" }))
    let vivid200 = stripValues(Profiles.apply(img, light { $0.profile = ProfileSetting(name: "vivid", amount: 200) }))
    #expect(avgSat(vivid) > avgSat(base) && avgSat(vivid200) > avgSat(vivid))
    #expect(avgSat(neutral) < avgSat(base))
    // Neutral is flatter: the dark grey lifts, the light grey comes down; Vivid the opposite
    #expect(neutral[10].0 > base[10].0 && neutral[11].0 < base[11].0)
    #expect(vivid[10].0 < base[10].0 && vivid[11].0 > base[11].0)
    // mid grey stays put and greys stay grey
    for v in [vivid, neutral] {
        #expect(abs(v[9].0 - 0.5) < 0.02 && abs(v[9].0 - v[9].2) < 1e-3)
    }
}

@Test func monochromeHasNoSaturation() {
    let img = strip()
    var cases = Profiles.monochromeLooks.map { look in light { $0.profile.name = look.id } }
    cases.append(light { $0.treatment.monochrome = true })
    cases.append(light { $0.treatment = Treatment(monochrome: true, mix: Profiles.autoMix); $0.profile.name = "vivid" })
    cases.append(light { $0.profile = ProfileSetting(name: "mono-red", amount: 200) })
    for l in cases {
        #expect(l.isMonochrome)
        // the Basic panel's saturation and vibrance can't bring colour back
        var t = l; t.saturation = 100; t.vibrance = 100
        let out = Pipeline.tone(Profiles.apply(img, l), t, exposureInKernel: true)
        for c in stripValues(out) {
            #expect(abs(c.0 - c.1) < 2e-3 && abs(c.1 - c.2) < 2e-3, "\(l.profile.name)")
        }
    }
    // a grey stays the same grey through the plain conversion
    let g = stripValues(Profiles.apply(img, light { $0.treatment.monochrome = true }))
    #expect(abs(g[9].0 - 0.5) < 0.01)
}

@Test func bwMixMovesTheRightBands() {
    let red = patch(0.85, 0.2, 0.15), blue = patch(0.2, 0.35, 0.85), mid = patch(0.5, 0.5, 0.5)
    func grey(_ img: CIImage, _ mix: [Double]) -> Double { value(Profiles.apply(img, light { $0.treatment = Treatment(monochrome: true, mix: mix) })).0 }
    let zero = [Double](repeating: 0, count: 8)
    var darkRed = zero; darkRed[ColorBand.red.rawValue] = -100
    var brightBlue = zero; brightBlue[ColorBand.blue.rawValue] = 100
    #expect(grey(red, darkRed) < grey(red, zero) * 0.7)
    #expect(abs(grey(blue, darkRed) - grey(blue, zero)) < 0.01)        // blue ignores the red slider
    #expect(grey(blue, brightBlue) > grey(blue, zero) * 1.4)
    #expect(abs(grey(red, brightBlue) - grey(red, zero)) < 0.01)
    #expect(abs(grey(mid, darkRed) - grey(mid, zero)) < 1e-3)        // neutrals belong to no band
    // the red-filter look darkens blue skies and lightens reds compared with plain Monochrome
    let plain = light { $0.profile.name = "monochrome" }, filter = light { $0.profile.name = "mono-red" }
    #expect(value(Profiles.apply(blue, filter)).0 < value(Profiles.apply(blue, plain)).0)
    #expect(value(Profiles.apply(red, filter)).0 > value(Profiles.apply(red, plain)).0)
}

@Test func profileAndTreatmentRoundTripAndDecodeLeniently() throws {
    var l = LightParams()
    l.profile = ProfileSetting(name: "landscape", amount: 140)
    l.treatment = Treatment(monochrome: true, mix: Profiles.autoMix)
    let back = try JSONDecoder().decode(LightParams.self, from: JSONEncoder().encode(l))
    #expect(back == l)
    var e = EditSettings(); e.light = l
    #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e)).light == l)
    #expect(!e.isDefault)
    let odd = try JSONDecoder().decode(LightParams.self, from: Data(#"{"profile": {"name": 2, "amount": 900}, "treatment": {"monochrome": 1, "mix": [10, "x", 30]}}"#.utf8))
    #expect(odd.profile == ProfileSetting(name: Profiles.all[2].id, amount: 200))
    #expect(odd.treatment.monochrome && odd.treatment.mix.count == 8)
    let junk = try JSONDecoder().decode(LightParams.self, from: Data(#"{"profile": 7, "treatment": [1], "contrast": 12}"#.utf8))
    #expect(junk.profile.isDefault && junk.treatment.isDefault && junk.contrast == 12)
    let mix = try JSONDecoder().decode(Treatment.self, from: Data(#"{"mix": [500, -500]}"#.utf8))
    #expect(mix.mix == [100, -100, 0, 0, 0, 0, 0, 0] && !mix.monochrome)
}

@Test func whiteBalancePresetGroupCarriesKelvin() {
    var s = EditSettings()
    s.light.setRAWWhiteBalance(kelvin: 3800, tint: 20, mode: .fluorescent)
    s.light.contrast = 20
    s.light.profile = ProfileSetting(name: "vivid", amount: 80)
    let wbOnly = Preset(name: "WB", from: s, groups: [.whiteBalance])
    var target = EditSettings(); target.light.contrast = -5
    let out = wbOnly.apply(to: target)
    #expect(out.light.whiteBalance == s.light.whiteBalance && out.light.contrast == -5)
    // the light group leaves the photo's own white balance (Kelvin included) alone
    let look = Preset(name: "Look", from: s, groups: [.light])
    #expect(look.values.light.whiteBalance.isDefault)
    var raw = EditSettings(); raw.light.setRAWWhiteBalance(kelvin: 6100, tint: 3)
    let looked = look.apply(to: raw)
    #expect(looked.light.whiteBalance == raw.light.whiteBalance && looked.light.contrast == 20)
    // the profile travels in its own "Treatment & Profile" group, not with Light
    #expect(looked.light.profile.name == raw.light.profile.name)
    let withProfile = Preset(name: "Look+", from: s, groups: [.light, .profile]).apply(to: raw)
    #expect(withProfile.light.profile.name == "vivid" && withProfile.light.profile.amount == 80)
}

@Test func treatmentAndProfileFollowEachOther() {
    var l = LightParams()
    l.setTreatment(monochrome: true)
    #expect(l.isMonochrome && l.profile.name == "monochrome" && l.treatment.mix == Profiles.autoMix)
    l.treatment.mix[0] = -40
    l.selectProfile("mono-red")
    #expect(l.isMonochrome && l.treatment.mix[0] == -40)               // the user's mix is kept
    l.selectProfile("vivid")
    #expect(!l.isMonochrome && l.profile == ProfileSetting(name: "vivid"))
    l.profile.amount = 150
    l.setTreatment(monochrome: false)
    #expect(l.profile == ProfileSetting(name: "vivid", amount: 150))  // a colour look stays
    l.setTreatment(monochrome: true)
    l.setTreatment(monochrome: false)
    #expect(l.profile.isDefault && !l.isMonochrome)
}
