import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The Background Eraser and the Magic Eraser: what goes, what stays, and what they do to a
/// Background, a photo and a layer with locked transparency.
struct DocumentErasersTests {
    static let W = 120, H = 80

    /// Sky blue, with a red square in x 50…89, y 20…59 and a second patch of blue shut in at 65…74 × 35…44.
    static let picture = TestImages.cgImage(W, H) { x, y in
        let red = (50..<90).contains(x) && (20..<60).contains(y), hole = (65..<75).contains(x) && (35..<45).contains(y)
        return red && !hole ? (200, 30, 30) : (90, 150, 230)
    }

    struct Fixture { var d: PhotonDocument; let id: UUID; let pkg: DocumentPackage; let r: DocumentRenderer }

    enum Kind { case pixels, photo }

    func fixture(_ kind: Kind, background: Bool = false) throws -> Fixture {
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Erase.photon", isDirectory: true))
        try pkg.ensureFolders()
        let c = DocCanvas(width: Self.W, height: Self.H)
        let asset = try pkg.addAsset(image: Self.picture, format: .legacy)
        var l: DocLayer
        switch kind {
        case .pixels:
            var p = PaintContent(width: Self.W, height: Self.H, transform: .centred(in: c))
            p.bitmapAssetID = asset
            l = DocLayer(.paint(p), name: background ? "Background" : "Pixels")
        case .photo:
            l = DocLayer(.image(ImageContent(assetID: asset, pixelWidth: Self.W, pixelHeight: Self.H, transform: .centred(in: c))), name: background ? "Background" : "Photo")
        }
        l.isBackground = background
        return Fixture(d: PhotonDocument(canvas: c, layers: [l]), id: l.id, pkg: pkg, r: DocumentRenderer(package: pkg))
    }

    /// The alpha at canvas px, 0…1.
    func alpha(_ f: Fixture) -> (Int, Int) -> Double {
        let b = RGBABitmap(ciImage: f.r.render(f.d, scale: 1).composited(over: CIImage(color: .clear)).cropped(to: CGRect(x: 0, y: 0, width: Self.W, height: Self.H)))
        return { x, y in Double(b.pixels[(y * b.width + x) * 4 + 3]) / 255 }
    }

    func options(_ set: (inout BackgroundEraser.Options) -> Void = { _ in }) -> BackgroundEraser.Options {
        var o = BackgroundEraser.Options()
        o.tolerance = 20
        set(&o)
        return o
    }

    func along(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat, radius: CGFloat = 15) -> BackgroundEraser.Stroke {
        .init(points: stride(from: x0, through: x1, by: 4).map { CGPoint(x: $0, y: y) }, radius: radius)
    }

    @Test func colourUnderTheCentreGoesAndTheRestStays() throws {
        for kind in [Kind.pixels, .photo] {
            var f = try fixture(kind)
            // along the top edge of the square: the brush reaches 5 px into it
            #expect(try DocumentErasers.backgroundErase(along(10, 10, 110), options: options(), layer: f.id, selection: nil, in: &f.d, renderer: f.r, package: f.pkg))
            let a = alpha(f)
            #expect(a(20, 10) < 0.01 && a(70, 15) < 0.01, "sky erased")
            #expect(a(70, 22) > 0.99 && a(60, 24) > 0.99, "the red stays under the same brush")
            #expect(a(20, 40) > 0.99, "out of the brush's reach")
        }
    }

    @Test func limitsSayWhereItGoes() throws {
        // clicked in the sky left of the square with a brush reaching over it to the shut-in patch
        let click = BackgroundEraser.Stroke(points: [CGPoint(x: 40, y: 40)], radius: 45)
        func erased(_ l: BackgroundEraser.Limits) throws -> (sky: Double, hole: Double) {
            var f = try fixture(.pixels)
            try DocumentErasers.backgroundErase(click, options: options { $0.limits = l }, layer: f.id, selection: nil, in: &f.d, renderer: f.r, package: f.pkg)
            let a = alpha(f)
            return (1 - a(30, 40), 1 - a(70, 40))
        }
        #expect(try erased(.discontiguous) == (1, 1))
        #expect(try erased(.contiguous) == (1, 0))
        #expect(try erased(.findEdges) == (1, 0))
    }

    @Test func onceAndTheSwatchKeepTheirColour() throws {
        // from the sky into the red: Continuous takes both, Once only the sky
        func red(_ s: BackgroundEraser.Sampling, swatch: RGB = .white) throws -> Double {
            var f = try fixture(.pixels)
            try DocumentErasers.backgroundErase(along(40, 20, 60, radius: 6), options: options { $0.sampling = s; $0.background = swatch }, layer: f.id, selection: nil,
                                                in: &f.d, renderer: f.r, package: f.pkg)
            return 1 - alpha(f)(56, 40)
        }
        #expect(try red(.continuous) == 1)
        #expect(try red(.once) == 0)
        #expect(try red(.backgroundSwatch) == 0)
        #expect(try red(.backgroundSwatch, swatch: RGB(200.0 / 255, 30.0 / 255, 30.0 / 255)) == 1)
    }

    @Test func protectedForegroundStays() throws {
        // so high a tolerance that everything would go
        func red(_ protect: Bool) throws -> (Double, Double) {
            var f = try fixture(.pixels)
            try DocumentErasers.backgroundErase(along(10, 10, 110), options: options {
                $0.tolerance = 100; $0.sampling = .once; $0.protectForeground = protect; $0.foreground = RGB(200.0 / 255, 30.0 / 255, 30.0 / 255)
            }, layer: f.id, selection: nil, in: &f.d, renderer: f.r, package: f.pkg)
            let a = alpha(f)
            return (a(70, 22), a(70, 10))
        }
        #expect(try red(false).0 < 0.5)
        let kept = try red(true)
        #expect(kept.0 == 1 && kept.1 == 0)

        // the colour under the crosshair is the kept one: nothing goes
        var f = try fixture(.pixels)
        #expect(try !DocumentErasers.backgroundErase(along(10, 10, 110), options: options {
            $0.protectForeground = true; $0.foreground = RGB(90.0 / 255, 150.0 / 255, 230.0 / 255)
        }, layer: f.id, selection: nil, in: &f.d, renderer: f.r, package: f.pkg))
        #expect(alpha(f)(20, 10) == 1)
    }

    @Test func aBackgroundBecomesALayer() throws {
        for kind in [Kind.pixels, .photo] {
            var f = try fixture(kind, background: true)
            #expect(try DocumentErasers.magicErase(at: CGPoint(x: 5, y: 5), options: .init(tolerance: 32, antiAlias: false), layer: f.id, background: .white,
                                                   selection: nil, in: &f.d, renderer: f.r, package: f.pkg))
            let l = try #require(f.d.layer(f.id))
            #expect(!l.isBackground && l.name == "Layer 0" && !l.locks.position)
            let a = alpha(f)
            #expect(a(5, 5) == 0 && a(60, 25) == 1 && a(70, 40) == 1, "contiguous: the shut-in patch stays")
        }
    }

    @Test func magicEraserOptions() throws {
        // not contiguous, at 40 %
        var f = try fixture(.photo)
        try DocumentErasers.magicErase(at: CGPoint(x: 5, y: 5), options: .init(tolerance: 32, contiguous: false, antiAlias: false), opacity: 0.4, layer: f.id, background: .white,
                                       selection: nil, in: &f.d, renderer: f.r, package: f.pkg)
        var a = alpha(f)
        #expect(abs(a(5, 5) - 0.6) < 0.01 && abs(a(70, 40) - 0.6) < 0.01 && a(60, 25) == 1)
        // the selection keeps it in
        f = try fixture(.pixels)
        let left = Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.25, height: 1))))])
        try DocumentErasers.magicErase(at: CGPoint(x: 5, y: 5), options: .init(tolerance: 32), layer: f.id, background: .white, selection: left,
                                       in: &f.d, renderer: f.r, package: f.pkg)
        a = alpha(f)
        #expect(a(10, 40) == 0 && a(40, 40) == 1)
        // the transparent pixels locked: the background colour instead
        f = try fixture(.pixels)
        f.d.update(f.id) { $0.locks.transparency = true }
        try DocumentErasers.magicErase(at: CGPoint(x: 5, y: 5), options: .init(tolerance: 32), layer: f.id, background: RGB(0, 1, 0), selection: nil,
                                       in: &f.d, renderer: f.r, package: f.pkg)
        let p = TestImages.srgb8(f.r.render(f.d, scale: 1)).p
        #expect(alpha(f)(5, 5) == 1 && p[(5 * Self.W + 5) * 4 + 1] > 250 && p[(5 * Self.W + 5) * 4] < 5)
    }

    @Test func aMovedAndTurnedPhotoLosesTheRightPixels() throws {
        var f = try fixture(.photo)
        f.d.update(f.id) { l in
            guard case .image(var i) = l.content else { return }
            i.transform.rotation = 30; i.transform.scaleX = 0.8; i.transform.scaleY = 0.8
            l.content = .image(i)
        }
        let before = alpha(f)
        // the middle is the shut-in patch, wherever it is turned
        #expect(before(60, 40) == 1)
        try DocumentErasers.magicErase(at: CGPoint(x: 66, y: 43), options: .init(tolerance: 40, antiAlias: false), layer: f.id, background: .white, selection: nil,
                                       in: &f.d, renderer: f.r, package: f.pkg)
        let a = alpha(f)
        #expect(a(66, 43) < 0.02, "\(a(66, 43))")
        #expect(a(82, 50) > 0.98, "the red around it stays: \(a(82, 50))")
    }

    @Test func refusalsSayWhy() throws {
        let f = try fixture(.pixels)
        var d = f.d
        let fill = DocLayer(.fill(FillContent(.solid(.white))), name: "Color Fill 1")
        d.layers.append(fill)
        #expect(DocumentErasers.refusal(fill.id, tool: "magic eraser", in: d) == .notPixels("Color Fill 1", tool: "magic eraser"))
        #expect(DocumentErasers.refusal(nil, tool: "magic eraser", in: d) == .noLayer)
        d.update(f.id) { $0.locks.all = true }
        #expect(DocumentErasers.refusal(f.id, tool: "magic eraser", in: d) == .locked("Pixels", tool: "magic eraser"))
    }

    @Test func savedOnlyWhenUsed() throws {
        var f = try fixture(.photo)
        let plain = try String(decoding: JSONEncoder().encode(f.d), as: UTF8.self)
        #expect(!plain.contains("eraseAreas"))
        try DocumentErasers.backgroundErase(along(10, 10, 60), options: options(), layer: f.id, selection: nil, in: &f.d, renderer: f.r, package: f.pkg)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(f.d))
        #expect(back.layers == f.d.layers)
        guard case .image(let i)? = back.layer(f.id)?.content, case .raster(let id)? = i.eraseAreas?.first?.area.items.first?.shape else { Issue.record("no area"); return }
        #expect(back.referencedFiles.contains(MaskRasterPlacement.file(id)), "the package keeps its file")
    }
}
