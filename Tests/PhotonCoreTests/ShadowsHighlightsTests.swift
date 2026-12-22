import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Adjustments ▸ Shadows/Highlights on made-up pictures: what moves, what doesn't, halos,
/// scale, depth, and that it stays an editable filter.
struct ShadowsHighlightsTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("SH.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// A document whose pixel layer has these numbers (grey unless `rgb`), 16 bits unless told otherwise.
    func document(_ w: Int, _ h: Int, space: DocColorSpace = .sRGB, bits: Int = 16, _ f: (Int, Int) -> (Float, Float, Float)) throws -> PhotonDocument {
        let canvas = DocCanvas(width: w, height: h, colorSpace: space, bitDepth: bits)
        var im = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w { let v = f(x, y), i = (y * w + x) * 3; im.rgb[i] = v.0; im.rgb[i + 1] = v.1; im.rgb[i + 2] = v.2 } }
        let id = try package.addAsset(image: try #require(im.cgImage(format: canvas.pixelFormat)), format: canvas.pixelFormat)
        return PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: id)), name: "Pixels")])
    }

    func apply(_ v: [String: Double], to d: PhotonDocument) -> PhotonDocument {
        var o = d
        o.layers[0].filters = [SmartFilter(.shadowsHighlights, v)]
        return o
    }

    /// The document's numbers, row by row.
    func numbers(_ d: PhotonDocument, scale: CGFloat = 1) -> CAImage {
        let img = renderer.render(d, scale: scale)
        var f = d.canvas.pixelFormat; f.bits = 16
        return CAImage(ciImage: img, rect: img.extent, format: DocPixelFormat(space: f.space, bits: 16))
    }

    @Test func defaultsArePhotoshops() {
        let f = SmartFilter(.shadowsHighlights)
        #expect(["shadows", "shadowtone", "shadowradius", "highlights", "highlighttone", "highlightradius", "color", "midtone", "blackclip", "whiteclip"].map(f.value)
                == [35, 50, 30, 0, 50, 30, 20, 0, 0.01, 0.01])
        #expect(f.kind.param("shadowradius")?.max == 2500)
    }

    @Test func shadowsOpenAndHighlightsComeDownWithTheRestLeftAlone() throws {
        // three flat bands: dark, mid, bright (and black and white patches, so the ends stay put)
        let d = try document(240, 90) { x, y in
            if y < 6 { return x < 120 ? (0, 0, 0) : (1, 1, 1) }
            let v: Float = x < 80 ? 0.12 : x < 160 ? 0.55 : 0.92
            return (v, v, v)
        }
        let s = numbers(apply(["shadows": 60], to: d))
        #expect(s.pixel(30, 60).0 > 0.2 && abs(s.pixel(120, 60).0 - 0.55) < 0.01 && abs(s.pixel(210, 60).0 - 0.92) < 0.01, "\(s.pixel(30, 60)) \(s.pixel(120, 60)) \(s.pixel(210, 60))")
        let h = numbers(apply(["shadows": 0, "highlights": 60], to: d))
        #expect(h.pixel(210, 60).0 < 0.84 && abs(h.pixel(120, 60).0 - 0.55) < 0.01 && abs(h.pixel(30, 60).0 - 0.12) < 0.01, "\(h.pixel(210, 60))")
        // more amount, more change; wider tone reaches further up
        let more = numbers(apply(["shadows": 100], to: d)).pixel(30, 60).0
        #expect(more > s.pixel(30, 60).0 + 0.05)
        let wide = numbers(apply(["shadows": 60, "shadowtone": 100], to: d)).pixel(120, 60).0
        #expect(wide > 0.6)
        // black stays black, white stays white
        #expect(s.pixel(40, 2).0 < 0.01 && s.pixel(200, 2).0 > 0.99)
    }

    /// A hazy picture without a true black or white: its darkest part opens as much as anywhere
    /// else, and the rest isn't pulled along by the clips.
    @Test func aPictureWithoutBlackOpensToo() throws {
        let d = try document(240, 90) { x, _ in let v: Float = x < 40 ? 0.12 : x < 160 ? 0.55 : 0.85; return (v, v, v) }
        let s = numbers(apply(["shadows": 60], to: d))
        #expect(s.pixel(15, 60).0 > 0.2 && abs(s.pixel(100, 60).0 - 0.55) < 0.01 && abs(s.pixel(220, 60).0 - 0.85) < 0.01, "\(s.pixel(15, 60)) \(s.pixel(100, 60)) \(s.pixel(220, 60))")
        let h = numbers(apply(["shadows": 0, "highlights": 60], to: d))
        #expect(h.pixel(220, 60).0 < 0.78 && abs(h.pixel(100, 60).0 - 0.55) < 0.01, "\(h.pixel(220, 60)) \(h.pixel(100, 60))")
    }

    /// The point of Radius's edge-stopping blur: along a hard edge between dark and light neither
    /// side gets a rim. A Gaussian of the same radius would leave one of 0.05 or more.
    @Test(arguments: [10.0, 30, 120]) func noHalosAlongAHardEdge(_ radius: Double) throws {
        let d = try document(400, 60) { x, y in y < 4 ? (x < 200 ? (0, 0, 0) : (1, 1, 1)) : x < 200 ? (0.1, 0.1, 0.1) : (0.85, 0.85, 0.85) }
        let o = numbers(apply(["shadows": 80, "shadowradius": radius, "highlights": 50, "highlightradius": radius], to: d))
        let dark = (0..<198).map { o.pixel($0, 40).0 }, light = (202..<400).map { o.pixel($0, 40).0 }
        #expect(dark.max()! - dark.min()! < 0.025, "dark side \(dark.min()!)…\(dark.max()!)")
        #expect(light.max()! - light.min()! < 0.025, "light side \(light.min()!)…\(light.max()!)")
        // and the order of tones is kept across it
        #expect(dark.max()! < light.min()!)
    }

    /// Detail inside a dark area keeps (at least) its contrast while the area lightens.
    @Test func detailInTheShadowsSurvives() throws {
        let d = try document(200, 200) { x, y in let v: Float = 0.12 + ((x / 4 + y / 4) % 2 == 0 ? 0.02 : -0.02); return y < 4 ? (x < 100 ? (0, 0, 0) : (1, 1, 1)) : (v, v, v) }
        let o = numbers(apply(["shadows": 70], to: d))
        let row = (60..<140).map { o.pixel($0, 100).0 }
        #expect(row.min()! > 0.2)
        #expect(row.max()! - row.min()! > 0.05, "\(row.max()! - row.min()!)")
    }

    @Test func colourSlider() throws {
        let d = try document(80, 80) { x, y in y < 3 ? (x < 40 ? (0, 0, 0) : (1, 1, 1)) : (0.2, 0.1, 0.08) }
        func sat(_ c: Double) -> Float { let p = numbers(apply(["shadows": 70, "color": c], to: d)).pixel(40, 50); return (max(p.0, p.1, p.2) - min(p.0, p.1, p.2)) / max(p.0, p.1, p.2) }
        let low = sat(-100), mid = sat(20), high = sat(100)
        #expect(low < mid && mid < high)
        #expect(abs(mid - 0.6) < 0.06, "\(mid)")                      // the default keeps the colour's saturation
    }

    @Test func identityAndClips() throws {
        let d = try document(64, 64) { x, _ in let v = 0.2 + Float(x) / 63 * 0.5; return (v, v, v) }
        let before = numbers(d)
        let zero = numbers(apply(["shadows": 0, "highlights": 0], to: d))
        #expect(before == zero)
        // the default clips don't stretch a flat picture; bigger ones do
        let flat = numbers(apply(["shadows": 1], to: d))
        #expect(abs(flat.pixel(0, 5).0 - 0.2) < 0.02 && abs(flat.pixel(63, 5).0 - 0.7) < 0.01)
        let clipped = numbers(apply(["shadows": 1, "blackclip": 5, "whiteclip": 5], to: d))
        #expect(clipped.pixel(0, 5).0 < 0.01 && clipped.pixel(63, 5).0 > 0.99)
        // midtone contrast spreads the middle
        let mid = numbers(apply(["shadows": 0, "midtone": 80], to: d))
        #expect(mid.pixel(10, 5).0 < before.pixel(10, 5).0 && mid.pixel(55, 5).0 > before.pixel(55, 5).0)
    }

    /// A preview at a third of the size looks like the full render scaled down.
    @Test func sameAtEveryScale() throws {
        let d = try document(600, 300) { x, y in
            if y < 12 { return x < 300 ? (0, 0, 0) : (1, 1, 1) }
            let v: Float = x < 280 ? 0.1 + Float(y) / 3000 : 0.8
            return (v, v * 0.95, v * 0.9)
        }
        let f = apply(["shadows": 70, "highlights": 30, "shadowradius": 40], to: d)
        let full = numbers(f), third = numbers(f, scale: 1.0 / 3)
        for (x, y) in [(50, 50), (150, 80), (240, 60), (40, 30)] {
            let a = third.pixel(x * 2 / 3, y), b = full.pixel(x * 2, y * 3)
            #expect(abs(a.0 - b.0) < 0.015, "\(x),\(y): \(a.0) \(b.0)")
        }
    }

    /// 16-bit steps and colours outside sRGB come through; alpha isn't touched.
    @Test func depthGamutAndAlpha() throws {
        let fine = try document(256, 8) { x, _ in let v = 0.1 + Float(x) / 255 * 8 / 255; return (v, v, v) }
        let o = numbers(apply(["shadows": 50], to: fine))
        #expect(Set((0..<256).map { Int((o.pixel($0, 4).0 * 65535).rounded()) }).count > 100)
        let wide = try document(64, 64, space: .proPhotoRGB) { x, y in y < 4 ? (x < 32 ? (0, 0, 0) : (1, 1, 1)) : (0.05, 0.6, 0.05) }
        let w = numbers(apply(["shadows": 60], to: wide)).pixel(30, 40)
        #expect(w.1 > 0.6 && w.0 < 0.2 && w.2 < 0.2, "\(w)")             // still a green sRGB doesn't have
        var cut = apply(["shadows": 60], to: fine)
        cut.layers[0].mask = LayerMask(Mask(base: 0))
        #expect(numbers(cut).alpha.allSatisfy { $0 == 0 })
    }

    @Test func worksOnASmartObjectAndRoundTrips() throws {
        let id = try package.addAsset(image: TestImages.cgImage(60, 60) { x, _ in x < 30 ? (30, 28, 25) : (220, 225, 230) }, format: .legacy)
        let canvas = DocCanvas(width: 60, height: 60)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 60, pixelHeight: 60, transform: .centred(in: canvas))))
        l.filters = [SmartFilter(.shadowsHighlights, ["shadows": 80])]
        l.filterMask = LayerMask(Mask(base: 1))
        let d = PhotonDocument(canvas: canvas, layers: [l])
        let back = try JSONDecoder().decode(PhotonDocument.self, from: DocumentPackage.encode(d))
        #expect(back == d && back.layers[0].filters[0].value("shadows") == 80)
        #expect(numbers(d).pixel(10, 30).0 > 0.16)
        #expect(SmartFilterKind.named("shadows-highlights") == .shadowsHighlights && SmartFilterKind.named("Shadows/Highlights") == .shadowsHighlights)
    }
}
