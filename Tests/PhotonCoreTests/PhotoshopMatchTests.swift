import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Numbers measured from the pixels of files Photoshop saved (levels, 0…255), and the settings that carry them.
struct PhotoshopMatchTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Match.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func solid(_ r: Double, _ g: Double, _ b: Double) -> DocLayer { DocLayer(.fill(FillContent(.solid(RGB(r, g, b))))) }

    /// sRGB levels of a rendered document at (x, y).
    func at(_ layers: [DocLayer], _ x: Int = 5, _ y: Int = 5, size: Int = 20) -> [Double] {
        let out = TestImages.srgb8(renderer.render(PhotonDocument(canvas: DocCanvas(width: size, height: size), layers: layers), scale: 1))
        return (0..<4).map { Double(out.p[(y * out.w + x) * 4 + $0]) }
    }

    func near(_ a: [Double], _ b: [Double], _ tol: Double = 1.5) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tol } }

    func adjusted(_ c: (Double, Double, Double), _ a: Adjustment) -> [Double] {
        Array(at([solid(c.0 / 255, c.1 / 255, c.2 / 255), DocLayer(.adjustment(a))]).prefix(3))
    }

    // MARK: Adjustments

    @Test func brightnessThenContrast() {
        var p = BrightnessContrast(); p.brightness = -61; p.contrast = 62
        let f = LUT.brightnessContrast(p)
        for (x, y) in [(17.19, 6.68), (35.99, 15.17), (67.0, 31.81), (94.9, 49.54)] {
            #expect(abs(f(x / 255) * 255 - y) < 0.6, "\(x) → \(f(x / 255) * 255), not \(y)")
        }
        #expect(f(0) == 0)
        p.legacy = true
        #expect(abs(LUT.brightnessContrast(p)(0.5) - f(0.5)) > 0.02, "Use Legacy is another way")
    }

    /// Reds at Saturation −100, Lightness −45: 0.275 of the pixel's highest channel and 0.725 of its lowest.
    @Test func aRangeActsOnThePixelsColourOnly() {
        var h = HueSaturation()
        h.ranges[0].saturation = -100; h.ranges[0].lightness = -45
        #expect(near(adjusted((200, 50, 50), .hueSaturation(h)), [91.25, 91.25, 91.25]))
        #expect(near(adjusted((90, 90, 90), .hueSaturation(h)), [90, 90, 90]), "greys belong to no range")
        #expect(near(adjusted((50, 50, 200), .hueSaturation(h)), [50, 50, 200]), "blue isn't in Reds")
    }

    @Test func movedStopsMoveTheRange() {
        var h = HueSaturation()
        #expect(h.weight(of: 0, in: 0) == 1 && h.weight(of: 30, in: 0) == 0.5 && h.weight(of: 330, in: 0) == 0.5 && h.weight(of: 60, in: 0) == 0)
        h.ranges[4].saturation = -100
        #expect(near(adjusted((50, 200, 50), .hueSaturation(h)), [50, 200, 50]))
        h.setStops(4, [90, 110, 130, 150])                      // Blues, moved onto green
        #expect(h.isMoved(4) && !h.isMoved(0))
        #expect(near(adjusted((50, 200, 50), .hueSaturation(h)), [125, 125, 125]))
        h.setStops(4, ColorRange.blues.stops)
        #expect(h.rangeStops == nil, "back where they were: nothing to keep")
    }

    @Test func draggingTheStops() {
        let blues = ColorRange.blues.stops                      // 195, 225, 255, 285
        #expect(HueSaturation.dragging(blues, .stop(1), by: 10) == [195, 235, 255, 285])
        #expect(HueSaturation.dragging(blues, .stop(1), by: 90) == [195, 255, 255, 285], "never past the next one")
        #expect(HueSaturation.dragging(blues, .stop(0), by: 500) == [225, 225, 255, 285])
        #expect(HueSaturation.dragging(blues, .fade(leading: true), by: -20) == [175, 205, 255, 285], "the fade keeps its width")
        #expect(HueSaturation.dragging(blues, .fade(leading: false), by: -90) == [195, 225, 225, 255])
        let wide = HueSaturation.dragging(blues, .stop(3), by: 1000)
        #expect(wide[3] - wide[0] == 359, "never round to itself")
        var h = HueSaturation()
        h.setStops(4, HueSaturation.dragging(blues, .middle, by: 120))
        #expect(h.stops(4) == [315, 345, 15, 45])
        #expect(h.stopsText(4) == "315°/345° \\ 15°/45°")
        #expect(HueSaturation.dragging(ColorRange.reds.stops, .stop(0), by: -5) == [310, 345, 375, 405], "across 0°")
    }

    /// The panel's bars show what the picture gets.
    @Test func thePreviewBarIsWhatTheAdjustmentDoes() {
        var h = HueSaturation()
        h.master.hue = 25; h.master.saturation = -20; h.master.lightness = 10
        h.ranges[1].hue = -30; h.ranges[1].saturation = -60; h.ranges[1].lightness = -25; h.ranges[5].lightness = 40
        var tint = HueSaturation(); tint.colorize = true; tint.master.hue = 210; tint.master.saturation = 60
        for hue in stride(from: 0.0, to: 360, by: 24) {
            let c = h.preview(hue: hue, adjusted: false), want = h.preview(hue: hue, adjusted: true)
            let got = adjusted((c.r * 255, c.g * 255, c.b * 255), .hueSaturation(h))
            #expect(near(got, [want.r * 255, want.g * 255, want.b * 255], 3), "\(hue)°: \(got) \(want)")
            #expect(tint.preview(hue: hue, adjusted: true) == tint.preview(hue: 0, adjusted: true), "Colorize has one colour")
        }
    }

    // MARK: Text edges

    /// Half-covered black on white, mixed at gamma 1.45: lighter than plain mixing's 128.
    @Test func textEdgesMixAtGamma145() {
        let ext = CGRect(x: 0, y: 0, width: 4, height: 4)
        let white = CIImage(color: .white).cropped(to: ext), half = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: ext)
        // a document is put together in its own encoded numbers, so what comes out is the level itself
        let out = Double(TestImages.pixels(DocKernels.blendText(half, onto: white, opacity: 1, mask: nil, extent: ext)).p[0]) * 255
        let light = pow(0.5, 1.45), want = (1.055 * pow(light, 1 / 2.4) - 0.055) * 255
        #expect(abs(out - want) <= 1, "\(out), not \(want)")
        let full = CIImage(color: .black).cropped(to: ext)
        #expect(TestImages.srgb8(DocKernels.blendText(full, onto: white, opacity: 1, mask: nil, extent: ext)).p[0] == 0)
    }

    // MARK: Effects

    /// A layer's see-through pixels take the overlay's colour whole and fade as they did.
    @Test func anOverlayOnSeeThroughPixels() throws {
        let img = CIImage(color: CIColor(red: 0, green: 0, blue: 1, alpha: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 20))
        let cg = try #require(CIContext().createCGImage(img, from: img.extent))
        var l = DocLayer(.paint(PaintContent(width: 20, height: 20, transform: LayerTransform(x: 10, y: 10),
                                             bitmapAssetID: try package.addAsset(image: cg, format: .legacy))))
        l.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        let direct = at([solid(1, 1, 1), l])
        #expect(near(direct, [255, 128, 128, 255], 3), "\(direct): half red over white, no blue left")
        var g = l; g.styles = []
        var group = DocLayer(.group(GroupContent(children: [g])))
        group.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        #expect(near(at([solid(1, 1, 1), group]), direct, 3), "a pass-through group's overlay too: \(at([solid(1, 1, 1), group]))")
    }

    /// A 1 px stroke outside an edge that covers a part of its pixel is itself split over two pixels.
    @Test func thinStrokesFollowTheEdgeWithinAPixel() throws {
        let img = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        let id = try package.addAsset(image: try #require(CIContext().createCGImage(img, from: img.extent)), format: .legacy)
        // spans 5.25…15.25: its left pixel (5) is covered 0.75
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 10, pixelHeight: 10, transform: LayerTransform(x: 10.25, y: 10))))
        var st = StyleStroke(); st.width = 1; st.position = .outside; st.color = RGB(1, 0, 0)
        l.styles = [.stroke(st)]
        let edge = at([solid(1, 1, 1), l], 5, 10), next = at([solid(1, 1, 1), l], 4, 10), far = at([solid(1, 1, 1), l], 3, 10)
        #expect(abs(edge[0] - 64) < 14 && edge[1] < 14, "a quarter red over black: \(edge)")
        #expect(next[0] > 250 && abs(next[1] - 64) < 14, "three quarters red over white: \(next)")
        #expect(near(far, [255, 255, 255, 255], 2), "\(far)")
    }

    /// Photoshop draws a shape's stroke over the layers clipped to the shape.
    @Test func aShapesStrokeGoesOverItsClippedLayers() {
        var s = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 12, height: 12)), fill: FillContent(.solid(RGB(1, 1, 1))), transform: LayerTransform(x: 10, y: 10))
        var st = ShapeStroke(); st.color = RGB(0, 1, 0); st.width = 2; st.alignment = .inside
        s.stroke = st
        var red = solid(1, 0, 0); red.clipped = true
        let l = [solid(0, 0, 0), DocLayer(.shape(s)), red]
        #expect(near(at(l, 10, 10), [255, 0, 0, 255], 2))
        #expect(near(at(l, 4, 10), [0, 255, 0, 255], 2), "\(at(l, 4, 10))")
        #expect(near(at(l, 1, 10), [0, 0, 0, 255], 2))
    }

    // MARK: Files

    func roundTrip(_ layers: [DocLayer]) throws -> (file: PSDFile, document: PhotonDocument, package: DocumentPackage) {
        let d = PhotonDocument(canvas: DocCanvas(width: 60, height: 40, ppi: 72), layers: layers)
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("MatchBack-\(UUID().uuidString).photon", isDirectory: true))
        try p.ensureFolders()
        return (try PSDFile.parse(data), try PSDImport.read(data: data, into: p).document, p)
    }

    @Test func stopsAndLegacyTravel() throws {
        var h = HueSaturation(); h.ranges[2].hue = 12; h.setStops(2, [70, 90, 160, 200])
        var b = BrightnessContrast(); b.brightness = -80; b.contrast = -90; b.legacy = true
        var n = BrightnessContrast(); n.brightness = 40
        let back = try roundTrip([solid(1, 1, 1), DocLayer(.adjustment(.hueSaturation(h))), DocLayer(.adjustment(.brightnessContrast(b))),
                                  DocLayer(.adjustment(.brightnessContrast(n)))]).document
        let got = back.layers.compactMap { l -> Adjustment? in if case .adjustment(let a) = l.content { return a }; return nil }
        #expect(got == [.hueSaturation(h), .brightnessContrast(b), .brightnessContrast(n)])
    }

    @Test func aGroupsEffectsTravelInTheirOwnBlock() throws {
        var g = DocLayer(.group(GroupContent(children: [solid(0, 0, 1)])), name: "Group")
        var st = StyleStroke(); st.width = 3; st.color = RGB(1, 0, 0)
        g.styles = [.stroke(st), .colorOverlay(StyleColorOverlay(color: RGB(0, 1, 0)))]
        let r = try roundTrip([solid(1, 1, 1), g])
        let rec = try #require(r.file.layers.first { $0.block("lfxs") != nil })
        #expect(rec.block("lfx2") == nil && rec.block("lmfx") == nil)
        #expect(r.document.layers.last?.styles == g.styles)
    }

    static func strokes() -> [ShapeStroke] {
        var a = ShapeStroke(); a.color = RGB(1, 0, 0); a.width = 2; a.alignment = .center
        var b = a; b.alignment = .outside; b.dash = [4, 2]; b.cap = .round; b.join = .bevel
        var c = a; c.alignment = .inside; c.cap = .square; c.join = .round; c.width = 3.5
        return [a, b, c]
    }

    @Test(arguments: strokes()) func outlinedShapesTravel(_ st: ShapeStroke) throws {
        var g = GradientFill(); g.stops = [GradientStop(0, RGB(1, 0, 0)), GradientStop(1, RGB(0, 0, 1))]; g.angle = 30
        for fill in [FillContent(.solid(RGB(0.2, 0.4, 0.8))), FillContent(.gradient(g)), nil] {
            let s = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 16)), fill: fill, stroke: st, transform: LayerTransform(x: 30, y: 20))
            let layers = [solid(1, 1, 1), DocLayer(.shape(s), name: "Box")]
            let r = try roundTrip(layers)
            #expect(r.file.layers[1].block("vscg") != nil && r.file.layers[1].block("vsms") != nil && r.file.layers[1].block("vstk") != nil)
            guard case .shape(let back) = r.document.layers[1].content else { Issue.record("not a shape"); continue }
            #expect(back.stroke == st && back.fill == fill)
            #expect(back.psdPixels != nil, "drawn with the file's pixels while it's as it came")
            let d = PhotonDocument(canvas: DocCanvas(width: 60, height: 40, ppi: 72), layers: layers)
            let was = TestImages.srgb8(renderer.render(d, scale: 1)).p, now = TestImages.srgb8(DocumentRenderer(package: r.package).render(r.document, scale: 1)).p
            #expect(zip(was, now).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        }
    }

    /// Moved, it keeps the file's pixels; changed, it's drawn here.
    @Test func aChangedShapeLeavesTheFilesPixels() throws {
        let s = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 16)), stroke: Self.strokes()[0], transform: LayerTransform(x: 30, y: 20))
        let r = try roundTrip([solid(1, 1, 1), DocLayer(.shape(s))])
        guard case .shape(var back) = r.document.layers[1].content else { Issue.record("not a shape"); return }
        let old = try #require(back.psdPixels)
        back.transform.x += 5
        #expect(back.psdPixels?.transform.x == old.transform.x + 5)
        var bigger = back; bigger.transform.scaleX = 2
        #expect(bigger.psdPixels == nil)
        back.stroke?.width = 6
        #expect(back.psdPixels == nil)
    }

    /// Documents from before these settings.
    @Test func oldSettingsStillOpen() throws {
        func opens<T: Codable & Equatable>(_ v: T, without keys: [String]) throws {
            var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any])
            for k in keys { #expect(o[k] == nil, "\(k) isn't written unless it's used"); o[k] = nil }
            #expect(try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: o)) == v)
        }
        try opens(HueSaturation(), without: ["rangeStops"])
        try opens(BrightnessContrast(), without: ["useLegacy"])
        try opens(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 4, height: 4)), transform: LayerTransform(x: 2, y: 2)), without: ["psd"])
    }
}
