import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Artboards: the model, the canvas growing around them, clipping and backgrounds in the
/// renderer, hit-testing, export documents, `.photon` and PSD round trips.
struct ArtboardTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Artboards.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func paint(_ name: String, _ w: Int, _ h: Int, at c: CGPoint, _ rgb: (UInt8, UInt8, UInt8)) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { _, _ in rgb }, format: .legacy)
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: Double(c.x), y: Double(c.y)), bitmapAssetID: id)),
                        name: name)
    }

    /// 8-bit (r, g, b, a) at (x, y), top-left origin, colour unpremultiplied (sRGB numbers).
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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    @Test func addingAnArtboardNamesItAndGrowsTheCanvas() {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 80))
        let a = ArtboardOps.add(CGRect(x: 0, y: 0, width: 60, height: 40), to: &d)
        #expect(d.layer(a)?.name == "Artboard 1")
        #expect(d.layer(a)?.kindLabel == "Artboard")
        #expect(d.size == CGSize(width: 100, height: 80))            // fits: nothing grows
        let b = ArtboardOps.add(ArtboardOps.nextRect(size: CGSize(width: 60, height: 40), in: d), to: &d)
        #expect(d.layer(b)?.name == "Artboard 2")
        #expect(d.layer(b)?.artboardRect == CGRect(x: 160, y: 0, width: 60, height: 40))   // 100 px to the right
        #expect(d.canvas.width == 220 && d.canvas.height == 80)
    }

    @Test func growingLeftOrUpMovesEverythingWithTheArtboards() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100))
        let p = try paint("P", 10, 10, at: CGPoint(x: 50, y: 50), (255, 0, 0))
        d.layers = [p]
        d.guides = [DocGuide(vertical: true, position: 30)]
        d.slices = [DocSlice(rect: CGRect(x: 10, y: 10, width: 20, height: 20))]
        let a = ArtboardOps.add(CGRect(x: -40, y: -20, width: 30, height: 30), to: &d)
        #expect(d.canvas.width == 140 && d.canvas.height == 120)
        #expect(d.layer(a)?.artboardRect == CGRect(x: 0, y: 0, width: 30, height: 30))
        #expect(d.layer(p.id)?.content.transform?.x == 90 && d.layer(p.id)?.content.transform?.y == 70)
        #expect(d.guides.first?.position == 70)
        #expect(d.slices.first?.rect == CGRect(x: 50, y: 30, width: 20, height: 20))
    }

    @Test func artboardsClipTheirLayersOverTheirBackground() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 50))
        // a red square straddling the artboard's right edge
        let red = try paint("Red", 40, 20, at: CGPoint(x: 50, y: 25), (255, 0, 0))
        var g = GroupContent(children: [red])
        g.artboard = Artboard(rect: CGRect(x: 0, y: 0, width: 50, height: 50), background: .black)
        d.layers = [DocLayer(.group(g), name: "Artboard 1")]
        let img = renderer.render(d, scale: 1)
        #expect(near(px(img, 40, 25), (255, 0, 0, 255)))          // inside, over the layer
        #expect(near(px(img, 5, 5), (0, 0, 0, 255)))              // inside, the black background
        #expect(px(img, 60, 25).3 == 0)                           // the layer is clipped outside
        // transparent and custom backgrounds
        d.update(d.layers[0].id) { $0.artboard?.background = .transparent }
        #expect(px(renderer.render(d, scale: 1), 5, 5).3 == 0)
        d.update(d.layers[0].id) { $0.artboard?.background = .other; $0.artboard?.color = RGB(0, 0, 1) }
        #expect(near(px(renderer.render(d, scale: 1), 5, 5), (0, 0, 255, 255)))
        // opacity and visibility
        d.update(d.layers[0].id) { $0.visible = false }
        #expect(px(renderer.render(d, scale: 1), 5, 5).3 == 0)
    }

    @Test func fromLayersAndFromGroup() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100))
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        let a = try paint("A", 20, 20, at: CGPoint(x: 30, y: 30), (255, 0, 0))
        let b = try paint("B", 20, 20, at: CGPoint(x: 70, y: 50), (0, 255, 0))
        let c = try paint("C", 10, 10, at: CGPoint(x: 150, y: 50), (0, 0, 255))
        d.layers = [bg, a, b, c]
        let ab = try #require(ArtboardOps.fromLayers([bg.id, a.id, b.id], in: &d))
        // the Background stays out; the artboard takes the selected layers' bounds, above them
        #expect(d.layers.map(\.name) == ["Background", "Artboard 1", "C"])
        #expect(d.layer(ab)?.children.map(\.name) == ["A", "B"])
        #expect(d.layer(ab)?.artboardRect == CGRect(x: 20, y: 20, width: 60, height: 40))
        // a nested group becomes a top-level artboard
        let gid = try #require(DocumentLayerOps.group([c.id], in: &d))
        let outer = try #require(DocumentLayerOps.group([gid], in: &d))
        _ = ArtboardOps.fromGroup(gid, in: &d)
        #expect(d.layer(gid)?.isArtboard == true)
        #expect(d.location(of: gid)?.parent == nil)
        #expect(d.layer(gid)?.artboardRect == CGRect(x: 145, y: 45, width: 10, height: 10))
        #expect(d.layer(outer)?.children.isEmpty == true)
    }

    @Test func hitTestingStaysInsideTheArtboard() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100))
        let fill = DocLayer(.fill(FillContent(.solid(.white))), name: "Fill")
        let ab = ArtboardOps.add(CGRect(x: 0, y: 0, width: 100, height: 100), to: &d)
        d.update(ab) { l in if case .group(var g) = l.content { g.children = [fill]; l.content = .group(g) } }
        let empty = ArtboardOps.add(CGRect(x: 120, y: 0, width: 50, height: 50), to: &d)
        #expect(d.hitTest(CGPoint(x: 50, y: 50)) == fill.id)        // the fill covers its artboard only
        #expect(d.hitTest(CGPoint(x: 130, y: 10)) == empty)         // an empty artboard picks itself
        #expect(d.hitTest(CGPoint(x: 190, y: 90)) == nil)           // the pasteboard between
        #expect(d.artboard(at: CGPoint(x: 130, y: 10))?.id == empty)
        #expect(d.artboard(containing: fill.id)?.id == ab)
    }

    @Test func movingAnArtboardTakesItsLayers() throws {
        let p = try paint("P", 10, 10, at: CGPoint(x: 20, y: 20), (255, 0, 0))
        var e = PhotonDocument(canvas: DocCanvas(width: 200, height: 100))
        e.layers = [p]
        let id = try #require(ArtboardOps.fromLayers([p.id], rect: CGRect(x: 0, y: 0, width: 50, height: 50), in: &e))
        ArtboardOps.move(id, dx: 100, dy: 10, in: &e)
        #expect(e.layer(id)?.artboardRect == CGRect(x: 100, y: 10, width: 50, height: 50))
        #expect(e.layer(p.id)?.content.transform?.x == 120 && e.layer(p.id)?.content.transform?.y == 30)
        // resizing leaves the layers where they are
        ArtboardOps.resize(id, to: CGRect(x: 100, y: 10, width: 80, height: 30), in: &e)
        #expect(e.layer(p.id)?.content.transform?.x == 120)
        #expect(e.layer(id)?.artboardRect?.width == 80)
    }

    @Test func plusHandlesAddOrDuplicateBeside() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100))
        let p = try paint("P", 10, 10, at: CGPoint(x: 20, y: 20), (255, 0, 0))
        d.layers = [p]
        let ab = try #require(ArtboardOps.fromLayers([p.id], rect: CGRect(x: 0, y: 0, width: 100, height: 100), in: &d))
        let below = try #require(ArtboardOps.addAdjacent(to: ab, side: .bottom, in: &d))
        #expect(d.layer(below)?.artboardRect == CGRect(x: 0, y: 200, width: 100, height: 100))
        #expect(d.layer(below)?.children.isEmpty == true)
        #expect(d.canvas.height == 300)
        let copy = try #require(ArtboardOps.addAdjacent(to: ab, side: .left, duplicate: true, in: &d))
        // the canvas grew 200 px to the left: everything moved right by 200
        #expect(d.layer(ab)?.artboardRect == CGRect(x: 200, y: 0, width: 100, height: 100))
        #expect(d.layer(copy)?.artboardRect == CGRect(x: 0, y: 0, width: 100, height: 100))
        let kid = try #require(d.layer(copy)?.children.first)
        #expect(kid.id != p.id && kid.name == "P")
        #expect(kid.content.transform?.x == 20)
        #expect(d.layer(p.id)?.content.transform?.x == 220)
    }

    @Test func exportDocumentIsTheArtboardAlone() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100))
        let p = try paint("P", 10, 10, at: CGPoint(x: 120, y: 20), (255, 0, 0))
        let loose = try paint("Loose", 200, 100, at: CGPoint(x: 100, y: 50), (0, 255, 0))
        d.layers = [loose, p]
        let ab = try #require(ArtboardOps.fromLayers([p.id], rect: CGRect(x: 100, y: 0, width: 50, height: 50), in: &d))
        let solo = try #require(ArtboardOps.document(for: ab, in: d))
        #expect(solo.size == CGSize(width: 50, height: 50))
        #expect(solo.layers.count == 1)
        let img = renderer.render(solo, scale: 1)
        #expect(near(px(img, 20, 20), (255, 0, 0, 255)))
        #expect(near(px(img, 40, 40), (255, 255, 255, 255)))
        let clear = try #require(ArtboardOps.document(for: ab, in: d, options: .init(includeBackground: false)))
        #expect(px(renderer.render(clear, scale: 1), 40, 40).3 == 0)
        let overlapping = try #require(ArtboardOps.document(for: ab, in: d, options: .init(includeOverlapping: true, includeBackground: false)))
        #expect(near(px(renderer.render(overlapping, scale: 1), 40, 40), (0, 255, 0, 255)))
    }

    @Test func photonFilesKeepArtboards() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100))
        let ab = ArtboardOps.add(CGRect(x: 10, y: 20, width: 30, height: 40), background: .other, color: RGB(0.2, 0.4, 0.6),
                                 preset: "iPhone SE", to: &d)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: try DocumentPackage.encode(d))
        #expect(back == d)
        #expect(back.layer(ab)?.artboard?.presetName == "iPhone SE")
        // older files without the key read as plain groups
        let plain = try JSONDecoder().decode(GroupContent.self, from: Data(#"{"children":[]}"#.utf8))
        #expect(plain.artboard == nil)
    }

    @Test func psdRoundTripKeepsArtboards() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 120, height: 60, ppi: 72))
        let p = try paint("P", 10, 10, at: CGPoint(x: 20, y: 20), (255, 0, 0))
        d.layers = [p]
        let a = try #require(ArtboardOps.fromLayers([p.id], name: "Phone", rect: CGRect(x: 0, y: 0, width: 50, height: 60), background: .black, in: &d))
        _ = ArtboardOps.add(CGRect(x: 70, y: 0, width: 50, height: 60), background: .other, color: RGB(1, 0, 0), to: &d)
        _ = a
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let target = DocumentPackage(directory: TestImages.dir().appendingPathComponent("ArtboardsBack.photon", isDirectory: true))
        try target.ensureFolders()
        let back = try PSDImport.read(data: data, into: target).document
        let abs = back.artboards
        #expect(abs.count == 2)
        #expect(abs.first?.name == "Phone")
        #expect(abs.first?.artboardRect == CGRect(x: 0, y: 0, width: 50, height: 60))
        #expect(abs.first?.artboard?.background == .black)
        #expect(abs.first?.children.map(\.name) == ["P"])
        #expect(abs.last?.artboard?.background == .other)
        #expect(abs.last?.artboard?.color == RGB(1, 0, 0))
    }

    /// An artboard's background is the artboard's: its layers stay see-through in the PSD.
    @Test func psdLayersDontCarryTheArtboardsBackground() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 60, height: 60, ppi: 72))
        var p = try paint("P", 20, 20, at: CGPoint(x: 30, y: 30), (255, 0, 0))
        p.content.transform?.rotation = 45                         // see-through corners in its rectangle
        d.layers = [p]
        _ = try #require(ArtboardOps.fromLayers([p.id], name: "Phone", rect: CGRect(x: 0, y: 0, width: 60, height: 60), background: .white, in: &d))
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let target = DocumentPackage(directory: TestImages.dir().appendingPathComponent("ArtboardsClear.photon", isDirectory: true))
        try target.ensureFolders()
        var back = try PSDImport.read(data: data, into: target).document
        back.layers = back.artboards[0].children
        let img = DocumentRenderer(package: target).render(back, scale: 1)
        #expect(px(img, 30, 30).3 == 255 && px(img, 19, 19).3 == 0, "\(px(img, 19, 19))")
    }

    @Test func presetsInPixels() {
        #expect(ArtboardPreset.named("A4")?.pixels(ppi: 72) == CGSize(width: 595, height: 842))
        #expect(ArtboardPreset.named("letter")?.pixels(ppi: 300) == CGSize(width: 2550, height: 3300))
        #expect(ArtboardPreset.named("Web 1920")?.pixels(ppi: 300) == CGSize(width: 1920, height: 1080))
        #expect(ArtboardPreset.groups == ["iPhone", "iPad", "Web", "Social", "Print"])
    }
}

extension ArtboardTests {
    @Test func looseLayersStillDrawBesideArtboards() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 200, height: 100))
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        let red = try paint("Red", 20, 20, at: CGPoint(x: 30, y: 30), (255, 0, 0))
        d.layers = [bg, red]
        _ = ArtboardOps.add(CGRect(x: 100, y: 0, width: 50, height: 50), background: .black, to: &d)
        let img = renderer.render(d, scale: 1)
        #expect(near(px(img, 30, 30), (255, 0, 0, 255)), "\(px(img, 30, 30))")
        #expect(near(px(img, 120, 20), (0, 0, 0, 255)), "\(px(img, 120, 20))")
        #expect(near(px(img, 180, 80), (255, 255, 255, 255)), "\(px(img, 180, 80))")
    }
}

