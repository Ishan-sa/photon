import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photos mode keeps the colours a photo has: outside sRGB, above white, and neutral greys.
struct PhotoColourTests {
    /// ProPhoto numbers of colours Display P3 or Adobe RGB hold and sRGB doesn't, and one inside it.
    static let wide = [[0.25, 0.75, 0.25], [0.75, 0.2, 0.1], [0.2, 0.55, 0.75], [0.45, 0.12, 0.6]]
    let dir: URL
    init() { dir = TestImages.dir() }

    static func inside(_ c: [Double]) -> [Double] { c.map { min(1, max(0, $0)) } }

    @Test(arguments: PhotoColours.neutral)
    func neutralSettingsKeepEveryColour(_ s: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for c in Self.wide + [[0.5, 0.4, 0.35]] {
            let was = try PhotoColours.through(PhotoColours.neutral[0], c, dir: dir), now = try PhotoColours.through(s, c, dir: dir)
            #expect(PhotoColours.deltaE(was, now) < 0.5, "\(s.name) on \(c): \(was) → \(now)")
        }
    }

    /// A colour outside sRGB stays apart from the colour an sRGB file would have in its place, and
    /// neither jumps to another colour: a small move of a slider makes a small change.
    @Test(arguments: PhotoColours.develop + PhotoColours.layers)
    func coloursOutsideSRGBSurviveASetting(_ s: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        guard !s.replacesColour else { return }
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        for c in Self.wide {
            let was = try PhotoColours.through(PhotoColours.neutral[0], c, dir: dir)
            let now = try PhotoColours.through(s, c, dir: dir)
            let twin = try PhotoColours.through(s, Self.inside(was), in: linear, dir: dir)
            #expect(PhotoColours.deltaE(now, twin) > 0.5 * PhotoColours.deltaE(was, Self.inside(was)), "\(s.name) on \(c): \(now), from sRGB \(twin)")
            #expect(abs(PhotoColours.lab(now)[0] - PhotoColours.lab(twin)[0]) < 12, "\(s.name) on \(c): \(now), from sRGB \(twin)")
        }
    }

    /// Light above white is still there after a stage that leaves white where it is.
    @Test(arguments: PhotoColours.neutral + PhotoColours.develop + PhotoColours.layers)
    func lightAboveWhiteSurvives(_ s: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        guard !s.movesWhite, !s.replacesColour else { return }
        let a = try PhotoColours.through(s, [0.8, 0.8, 0.8], dir: dir) { $0.light.exposure = 1 }
        let b = try PhotoColours.through(s, [0.9, 0.9, 0.9], dir: dir) { $0.light.exposure = 1 }
        #expect(b[1] - a[1] > 0.1, "\(s.name): \(a) and \(b)")
    }

    @Test(arguments: PhotoColours.neutral + PhotoColours.develop + PhotoColours.layers)
    func greysStayNeutral(_ s: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        guard !s.tints else { return }
        for v in [0.02, 0.2, 0.45, 0.8, 1] {
            let p = try PhotoColours.through(s, [v, v, v], dir: dir)
            #expect(p.max()! - p.min()! < 0.002, "\(s.name) on \(v): \(p)")
        }
    }

    // MARK: Layers on the picture's numbers

    static func enc(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    /// sRGB numbers (0…255) of a grey photo at `v` under `layers`.
    func number(_ v: Double, _ layers: [Layer]) throws -> Double {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        var e = EditSettings(); e.layers = layers
        return Self.enc(PhotoColours.middle(Pipeline.render(try PhotoColours.flat([v / 255, v / 255, v / 255], in: sRGB, dir: dir), e, maxDimension: nil))[1]) * 255
    }

    @Test func adjustmentLayersAreExactOnDarkNumbers() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        for v in [5.0, 20, 64, 128, 200, 250] {
            var lv = Levels(); lv.rgb.inBlack = 20; lv.rgb.inWhite = 220
            let inv = try number(v, [Layer(.invert)]), l = try number(v, [Layer(.levels(lv))]), t = try number(v, [Layer(.threshold(level: 64))])
            let solid = try number(128, [Layer(.solidColor(RGB(v / 255, v / 255, v / 255)))])
            #expect(abs(inv - (255 - v)) < 0.8, "Invert \(v): \(inv)")
            #expect(abs(l - min(max((v - 20) / 200, 0), 1) * 255) < 1, "Levels 20…220 on \(v): \(l)")
            #expect(abs(t - (v >= 64 ? 255 : 0)) < 1, "Threshold 64 on \(v): \(t)")
            #expect(abs(solid - v) < 0.8, "Solid Color \(v): \(solid)")
        }
    }

    /// The Tone Curve panel's points are the picture's numbers, as its histogram shows them.
    @Test func toneCurvePointsAreThePicturesNumbers() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        for (x, y) in [(20.0, 40.0), (64, 40), (128, 160), (200, 180)] {
            var e = EditSettings(); e.toneCurve.rgb = [CurvePoint(0, 0), CurvePoint(x, y), CurvePoint(255, 255)]
            let p = PhotoColours.middle(Pipeline.render(try PhotoColours.flat([x / 255, x / 255, x / 255], in: sRGB, dir: dir), e, maxDimension: nil))
            #expect(abs(Self.enc(p[1]) * 255 - y) < 1, "\(x) → \(Self.enc(p[1]) * 255), not \(y)")
        }
    }

    /// Photoshop's formulas on the numbers, for a grey photo under a Solid Color layer.
    @Test func blendModesWorkOnThePicturesNumbers() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let modes: [(BlendMode, @Sendable (Double, Double) -> Double)] = [
            (.normal, { $1 }), (.multiply, { $0 * $1 }), (.screen, { $0 + $1 - $0 * $1 }), (.darken, { min($0, $1) }), (.lighten, { max($0, $1) }),
            (.overlay, { b, s in b <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s) }), (.hardLight, { b, s in s <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s) }),
            (.softLight, { b, s in s <= 0.5 ? b - (1 - 2 * s) * b * (1 - b) : b + (2 * s - 1) * (b.squareRoot() - b) }),
            (.difference, { abs($0 - $1) }), (.exclusion, { $0 + $1 - 2 * $0 * $1 }), (.colorDodge, { b, s in s >= 1 ? 1 : min(1, b / (1 - s)) }),
            (.colorBurn, { b, s in s <= 0 ? 0 : 1 - min(1, (1 - b) / s) }), (.linearBurn, { max(0, $0 + $1 - 1) }), (.linearDodge, { min(1, $0 + $1) }),
            (.linearLight, { b, s in min(1, max(0, b + 2 * s - 1)) }), (.subtract, { max(0, $0 - $1) }), (.divide, { b, s in s <= 0 ? 1 : min(1, b / s) }),
        ]
        for (mode, f) in modes {
            for (b, s) in [(60.0, 100.0), (128, 128), (200, 60), (90, 220)] {
                var l = Layer(.solidColor(RGB(s / 255, s / 255, s / 255))); l.blend = mode
                let want = f(b / 255, s / 255) * 255, all = try number(b, [l])
                #expect(abs(all - want) < 1.2, "\(mode), \(s) over \(b): \(all), not \(want)")
                l.opacity = 0.5
                let half = try number(b, [l])
                #expect(abs(half - (want + b) / 2) < 1.2, "\(mode) at 50%, \(s) over \(b): \(half), not \((want + b) / 2)")
            }
        }
    }

    @Test func neutralLayersInABlendModeChangeNothing() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let neutral: [(BlendMode, RGB)] = [(.multiply, .white), (.darken, .white), (.colorBurn, .white), (.linearBurn, .white), (.divide, .white),
                                           (.screen, .black), (.lighten, .black), (.colorDodge, .black), (.linearDodge, .black), (.difference, .black),
                                           (.exclusion, .black), (.subtract, .black)]
        for c in Self.wide {
            let was = try PhotoColours.through(PhotoColours.neutral[0], c, dir: dir)
            for (mode, n) in neutral {
                let s = PhotoColours.Stage(name: "\(mode)", set: { var l = Layer(.solidColor(n)); l.blend = mode; $0.layers = [l] })
                let now = try PhotoColours.through(s, c, dir: dir)
                #expect(PhotoColours.deltaE(was, now) < 0.5, "\(mode) on \(c): \(was) → \(now)")
            }
        }
    }

    // MARK: Depth and size

    /// A smooth 16-bit ramp stays smooth in the preview's downsized copy.
    @Test func previewsKeepSixteenBits() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try PhotoColours.picture(1600, 64, dir: dir) { x, _ in let v = 0.3 + 0.1 * Double(x) / 1600; return [v, v, v] }
        let img = Pipeline.render(src, EditSettings(), maxDimension: 800)
        let (w, h, p) = TestImages.pixels(img)
        let row = Set((0..<w).map { p[((h / 2) * w + $0) * 4 + 1] })
        #expect(row.count > 300, "\(row.count) different levels in \(w) pixels")
    }

    /// The preview is the export, smaller: the same colours from a proxy as from the full photo.
    @Test(arguments: PhotoColours.develop + PhotoColours.layers)
    func previewMatchesExport(_ s: PhotoColours.Stage) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try PhotoColours.picture(1200, 800, dir: dir) { x, y in
            [0.2 + 0.6 * Double(x) / 1200, 0.5 + 0.3 * sin(Double(y) / 130), 0.7 - 0.5 * Double(x) / 1200]
        }
        var e = EditSettings(); s.set(&e)
        let full = Pipeline.render(src, e, maxDimension: nil), small = Pipeline.render(src, e, maxDimension: 600)
        let a = TestImages.pixels(full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5]).cropped(to: small.extent)), b = TestImages.pixels(small)
        #expect(a.w == b.w && a.h == b.h)
        var worst = 0.0, sum = 0.0, n = 0.0
        for y in stride(from: 20, to: a.h - 20, by: 7) { for x in stride(from: 20, to: a.w - 20, by: 7) {
            let i = (y * a.w + x) * 4
            let d = PhotoColours.deltaE((0..<3).map { Double(a.p[i + $0]) }, (0..<3).map { Double(b.p[i + $0]) })
            worst = max(worst, d); sum += d; n += 1
        } }
        // The proxy's smoothing moves a channel by up to 0.0016 of linear light; where one is almost 0 the
        // display curve makes that a few ΔE (worst: 4.1, Vivid). Grain is noise: only its average is the same.
        #expect(sum / n < (s.name == "Grain" ? 3 : 0.2) && (s.name == "Grain" || worst < 5), "\(s.name): \(worst), \(sum / n) on average")
    }
}
