import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Filter ▸ Lens Correction as a smart filter: the model, the directions of its settings and the
/// four Edge choices, rendered through the compositor.
struct LensCorrectionTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("LensCorrection.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// A 200×200 photo layer filling the canvas, one colour.
    func flat(_ c: (UInt8, UInt8, UInt8), _ filter: SmartFilter) throws -> PhotonDocument {
        let id = try package.addAsset(image: TestImages.cgImage(200, 200) { _, _ in c }, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 200, transform: LayerTransform(x: 100, y: 100))))
        l.filters = [filter]
        return PhotonDocument(canvas: DocCanvas(width: 200, height: 200), layers: [l])
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    @Test func kindParamsAndNames() {
        let k = SmartFilterKind.lensCorrection
        #expect(SmartFilterKind.named("lens-correction") == k)
        #expect(SmartFilterKind.named("Lens Correction") == k)
        #expect(SmartFilterKind.named("lens") == .lensBlur, "the short alias stays Lens Blur's")
        #expect(k.params.map(\.key) == ["distortion", "redcyan", "greenmagenta", "blueyellow", "vignette", "midpoint",
                                        "vertical", "horizontal", "angle", "scale", "edge"])
        #expect(k.defaults["scale"] == 100 && k.defaults["edge"] == 1 && k.defaults["midpoint"] == 50)
        #expect(Set(k.params.map(\.section)) == ["Geometric Distortion", "Chromatic Aberration", "Vignette", "Transform", "Edge"])
        #expect(k.hasDialog)
        #expect(!SmartFilterKind.menus.contains { $0.1.contains(k) }, "a top-level Filter menu item, like Liquify")
    }

    @Test func defaultsChangeNothing() throws {
        #expect(LensCorrection.Model(SmartFilter(.lensCorrection)).isIdentity)
        #expect(LensCorrection.Model(SmartFilter(.lensCorrection, ["angle": 360])).isIdentity)
        let out = renderer.render(try flat((120, 60, 200), SmartFilter(.lensCorrection)), scale: 1)
        let c = px(out, 0, 0)
        #expect(abs(c.0 - 120) <= 1 && abs(c.1 - 60) <= 1 && abs(c.2 - 200) <= 1 && c.3 == 255)
    }

    @Test func directionsOfTheGeometry() {
        // Remove Distortion > 0 fixes barrel: a corner reads from nearer the centre
        let d = LensCorrection.Model(SmartFilter(.lensCorrection, ["distortion": 50])).source(SIMD2(0.6, 0.6))
        #expect(d.x < 0.6 && d.y < 0.6)
        // negative Vertical straightens verticals that lean in at the top: the top (y up) reads a
        // narrower stretch of the photo, so it gets wider; the bottom the other way
        let v = LensCorrection.Model(SmartFilter(.lensCorrection, ["vertical": -50]))
        #expect(v.source(SIMD2(0.5, 0.5)).x < 0.5)
        #expect(v.source(SIMD2(0.5, -0.5)).x > 0.5)
        // Angle turns the photo clockwise: the output's top reads from the photo's top-left side
        let a = LensCorrection.Model(SmartFilter(.lensCorrection, ["angle": 90])).source(SIMD2(0, 0.5))
        #expect(abs(a.x + 0.5) < 1e-9 && abs(a.y) < 1e-9)
        // Scale 50% reads twice as far out
        let s = LensCorrection.Model(SmartFilter(.lensCorrection, ["scale": 50])).source(SIMD2(0.2, 0.1))
        #expect(abs(s.x - 0.4) < 1e-9 && abs(s.y - 0.2) < 1e-9)
    }

    @Test func edgeChoicesFillWhatTheShrunkPhotoUncovers() throws {
        func corner(_ edge: Double) throws -> (Int, Int, Int, Int) {
            px(renderer.render(try flat((200, 40, 40), SmartFilter(.lensCorrection, ["scale": 60, "edge": edge])), scale: 1), 2, 2)
        }
        let ext = try corner(0), clear = try corner(1), black = try corner(2), white = try corner(3)
        #expect(ext.3 == 255 && abs(ext.0 - 200) <= 2 && abs(ext.1 - 40) <= 2, "Edge Extension repeats the edge: \(ext)")
        #expect(clear.3 == 0, "Transparency: \(clear)")
        #expect(black.3 == 255 && black.0 <= 2 && black.1 <= 2 && black.2 <= 2, "Black: \(black)")
        #expect(white.3 == 255 && white.0 >= 253 && white.1 >= 253 && white.2 >= 253, "White: \(white)")
        // the photo itself is untouched in the middle
        let mid = px(renderer.render(try flat((200, 40, 40), SmartFilter(.lensCorrection, ["scale": 60, "edge": 2])), scale: 1), 100, 100)
        #expect(abs(mid.0 - 200) <= 2 && abs(mid.1 - 40) <= 2)
    }

    @Test func vignetteDarkensOrLightensTheCornersOnly() throws {
        let dark = renderer.render(try flat((128, 128, 128), SmartFilter(.lensCorrection, ["vignette": -100])), scale: 1)
        let light = renderer.render(try flat((128, 128, 128), SmartFilter(.lensCorrection, ["vignette": 100])), scale: 1)
        #expect(px(dark, 1, 1).0 < 80, "\(px(dark, 1, 1))")
        #expect(px(light, 1, 1).0 > 180, "\(px(light, 1, 1))")
        #expect(abs(px(dark, 100, 100).0 - 128) <= 2 && abs(px(light, 100, 100).0 - 128) <= 2)
    }

    @Test func fringeFixesMoveOneChannelAgainstTheOthers() throws {
        // a white square on black: resizing red puts red without green beside the square's edge
        let id = try package.addAsset(image: TestImages.cgImage(200, 200) { x, y in
            (40..<160).contains(x) && (40..<160).contains(y) ? (255, 255, 255) : (0, 0, 0)
        }, format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 200, transform: LayerTransform(x: 100, y: 100))))
        l.filters = [SmartFilter(.lensCorrection, ["redcyan": -100])]
        let out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 200, height: 200), layers: [l]), scale: 1)
        // red reads from nearer the centre, so the red square grows past the white one's corner
        var redOnly = 0
        for x in 156..<164 { let c = px(out, x, 100); if c.0 > c.1 + 40 { redOnly += 1 } }
        #expect(redOnly >= 1, "a red fringe outside the right edge")
        let centre = px(out, 100, 100)
        #expect(centre.0 > 250 && centre.1 > 250 && centre.2 > 250)
    }

    @Test func settingsParseFromWordsWithSpacesOrCommas() throws {
        let f = try SmartFilterParams.apply(try SmartFilterParams.pairs(["scale=70 edge=black", "vertical=-20,angle=2.5"]),
                                            to: SmartFilter(.lensCorrection))
        #expect(f.value("scale") == 70 && f.value("edge") == 2 && f.value("vertical") == -20 && f.value("angle") == 2.5)
        let g = try SmartFilterParams.apply(try SmartFilterParams.pairs(["edge=edge-extension", "remove-distortion=12.5"]),
                                            to: SmartFilter(.lensCorrection))
        #expect(g.value("edge") == 0 && g.value("distortion") == 12.5)
    }
}
