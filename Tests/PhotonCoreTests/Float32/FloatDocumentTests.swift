import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// 32 Bits/Channel documents: light with no end at white (Sources/PhotonCore/Float32).
struct FloatDocumentTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Float.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// Light `(r, g, b)` in linear sRGB as a colour layers keep.
    static func light(_ r: Double, _ g: Double, _ b: Double) -> RGB { DocumentPixels.compositorColor(light: RGB(r, g, b), from: .sRGB) }

    /// The composite's light at a pixel (linear sRGB, straight).
    func at(_ d: PhotonDocument, _ x: Int = 2, _ y: Int = 2) -> [Double] {
        var px = [Float](repeating: 0, count: 4)
        let r = CGRect(x: x, y: d.canvas.height - 1 - y, width: 1, height: 1)
        DocumentPixels.floatContext.render(renderer.render(d, scale: 1).cropped(to: r), toBitmap: &px, rowBytes: 16, bounds: r, format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
        let a = Double(px[3])
        return [Double(px[0]) / max(a, 1e-9), Double(px[1]) / max(a, 1e-9), Double(px[2]) / max(a, 1e-9), a]
    }

    func close(_ a: [Double], _ b: [Double], _ t: Double = 0.004) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= t * max(1, abs($1)) }
    }

    func doc(_ layers: [DocLayer], _ space: DocColorSpace = .sRGB, w: Int = 8, h: Int = 8) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: 72, colorSpace: space, bitDepth: 32), layers: layers)
    }
    func fill(_ c: RGB, _ blend: BlendMode = .normal, opacity: Double = 1) -> DocLayer {
        var l = DocLayer(.fill(FillContent(.solid(c))), name: blend.label)
        l.blend = blend; l.opacity = opacity
        return l
    }
    /// A bitmap of light, stored as a 32-bit document stores it.
    func bitmap(_ canvas: DocCanvas, _ c: [CGFloat]) throws -> DocLayer {
        let i = CIImage(color: try #require(CIColor(red: c[0], green: c[1], blue: c[2], alpha: 1, colorSpace: DocumentPixels.linearSRGB)))
            .cropped(to: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        let id = try package.addAsset(image: try #require(DocumentPixels.cgImage(i, canvas.pixelFormat)), format: canvas.pixelFormat)
        return DocumentLayerOps.bitmapLayer(asset: id, name: "Light", canvas: canvas)
    }

    @Test func depthsAreEightSixteenAndThirtyTwo() throws {
        #expect([1, 8, 12, 16, 24, 32, 64].map(DocCanvas.validDepth) == [8, 8, 8, 16, 16, 32, 32])
        var c = DocCanvas(width: 4, height: 4, colorSpace: .displayP3, bitDepth: 32)
        c.floatPreview = FloatPreview(method: .highlightCompression, exposure: 1.5, gamma: 1.2)
        #expect(c.isFloat && c.deepMasks && c.modeLabel == "RGB/32" && c.pixelFormat.isFloat)
        #expect(try JSONDecoder().decode(DocCanvas.self, from: JSONEncoder().encode(c)) == c)
    }

    @Test(arguments: [DocColorSpace.sRGB, .displayP3, .adobeRGB, .proPhotoRGB]) func bitmapsKeepLightPastWhiteAndPastTheGamut(_ space: DocColorSpace) throws {
        let d = doc([], space)
        let l = try bitmap(d.canvas, [100.123, 0.5, -0.25])
        guard case .paint(let p) = l.content, let id = p.bitmapAssetID else { Issue.record("no bitmap"); return }
        #expect(id.hasSuffix(".tif"))
        let cg = try #require(package.bitmap(id))
        #expect(cg.bitsPerComponent == 32 && DocumentPixels.isLight(cg.colorSpace))
        #expect(cg.bitsPerPixel == 96)                          // opaque: no alpha kept
        let got = at(doc([l], space))
        // the compositor works in half floats: a colour's channels are exact to a part in some thousands of its brightest
        #expect(zip(got, [100.123, 0.5, -0.25, 1]).allSatisfy { abs($0 - $1) < 0.1 }, "\(got)")
        var px = [Float](repeating: 0, count: 4)
        DocumentPixels.floatContext.render(DocumentPixels.light(cg), toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 2, y: 2, width: 1, height: 1), format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
        #expect(abs(px[0] - 100.123) < 1e-4 && px[1] == 0.5 && px[2] == -0.25, "\(px)")      // what is stored is exact
    }

    @Test func layersBlendAsLight() throws {
        let a = Self.light(0.5, 2, 0.1), b = Self.light(0.25, 3, 0.4)
        let want: [(BlendMode, [Double])] = [
            (.normal, [0.25, 3, 0.4]), (.multiply, [0.125, 6, 0.04]), (.linearDodge, [0.75, 5, 0.5]), (.darken, [0.25, 2, 0.1]),
            (.lighten, [0.5, 3, 0.4]), (.difference, [0.25, 1, 0.3]), (.subtract, [0.25, 0, 0]), (.divide, [2, 2.0 / 3, 0.25])]
        for (m, v) in want {
            let got = at(doc([fill(a), fill(b, m)]))
            #expect(close(got, v), "\(m.label): \(got)")
        }
        // half of white over black is half the light, not half the 8-bit number
        let half = at(doc([fill(.black), fill(.white, opacity: 0.5)]))
        #expect(close(half, [0.5, 0.5, 0.5]), "\(half)")
    }

    @Test func adjustmentsDontEndAtWhite() throws {
        var e = ExposureAdjust(); e.exposure = 3
        let up = at(doc([fill(Self.light(0.5, 1, 2)), DocLayer(.adjustment(.exposure(e)), name: "Exposure")]))
        #expect(close(up, [4, 8, 16], 0.01), "\(up)")
        var m = ChannelMixer(); m.monochrome = false
        let same = at(doc([fill(Self.light(0.5, 1, 6)), DocLayer(.adjustment(.channelMixer(m)), name: "Mixer")]))
        #expect(close(same, [0.5, 1, 6], 0.01), "\(same)")
        let levels = at(doc([fill(Self.light(0.5, 1, 6)), DocLayer(.adjustment(.levels(Levels())), name: "Levels")]))
        #expect(close(levels, [0.5, 1, 6], 0.01), "\(levels)")
        let hue = at(doc([fill(Self.light(0.5, 1, 6)), DocLayer(.adjustment(.hueSaturation(HueSaturation())), name: "Hue")]))
        #expect(close(hue, [0.5, 1, 6], 0.01), "\(hue)")
    }

    @Test func goingUpKeepsThePictureAndDropsWhatThirtyTwoBitsLack() throws {
        for space in [DocColorSpace.sRGB, .adobeRGB, .grayGamma22] {
            var d = PhotonDocument(canvas: DocCanvas(width: 8, height: 8, ppi: 72, colorSpace: space, bitDepth: 8), layers: [
                fill(space.isGray ? RGB(0.4, 0.4, 0.4) : RGB(0.7, 0.4, 0.2)), fill(RGB(0.5, 0.5, 0.5), .overlay, opacity: 0),
                DocLayer(.adjustment(.curves(Curves())), name: "Curves"), DocLayer(.adjustment(.levels(Levels())), name: "Levels")])
            let before = at(d)
            #expect(DocumentMode.adjustmentsNotInFloat(d).map(\.name) == ["Curves"])
            try DocumentMode.setBitDepth(&d, to: 32, package: package)
            #expect(d.canvas.isFloat && d.layers.map(\.name) == [BlendMode.normal.label, BlendMode.overlay.label, "Levels"])
            #expect(d.layers[1].blend == .normal)
            let after = at(d)
            #expect(close(after, before), "\(space): \(before) → \(after)")
        }
    }

    @Test func onlyRGBAndGrayscaleHaveThirtyTwoBits() throws {
        for space in [DocColorSpace.workingCMYK, .lab] {
            var d = PhotonDocument(canvas: DocCanvas(width: 4, height: 4, ppi: 72, colorSpace: space, bitDepth: 16), layers: [])
            #expect(throws: FloatDocumentError.self) { try DocumentMode.setBitDepth(&d, to: 32, package: package) }
            #expect(d.canvas.bitDepth == 16)
            var f = doc([fill(.white)])
            #expect(throws: FloatDocumentError.self) { try DocumentColorProfile.convert(&f, to: space, renderer: renderer) }
        }
        #expect(!SpecialMode.Kind.allCases.contains { SpecialModes.available($0, for: doc([]).canvas) })
    }

    @Test(arguments: [8, 16]) func goingDownWithoutTheLayersMergedEndsAtWhite(_ bits: Int) throws {
        var d = doc([])
        d.layers = [try bitmap(d.canvas, [4, 0.5, 0]), fill(Self.light(0, 9, 0.2), .linearDodge, opacity: 0)]
        try DocumentMode.setBitDepth(&d, to: bits, dither: false, package: package)
        #expect(d.canvas.bitDepth == bits && d.layers.count == 2 && d.canvas.floatPreview == nil)
        let got = at(d)
        #expect(close(got, [1, 0.5, 0, 1], 0.01), "\(got)")
        guard case .paint(let p) = d.layers[0].content, let id = p.bitmapAssetID, case .fill(let f) = d.layers[1].content, case .solid(let c) = f.kind else { Issue.record("layers"); return }
        #expect(package.bitmap(id)?.bitsPerComponent == bits)
        #expect(c.g <= 1.0001, "\(c)")
    }

    @Test func profilesConvertAndAssignLight() throws {
        var d = doc([])
        d.layers = [try bitmap(d.canvas, [3, 0.5, 0.1]), fill(Self.light(3, 0.5, 0.1), opacity: 0.5)]
        var c = d
        try DocumentColorProfile.convert(&c, to: .proPhotoRGB, renderer: renderer)
        let same = at(c)
        #expect(c.canvas.colorSpace == .proPhotoRGB && close(same, [3, 0.5, 0.1]), "\(same)")
        // the numbers read in Display P3: a redder red, the light still past white
        var a = d
        try DocumentColorProfile.assign(&a, to: .displayP3, package: package)
        renderer.invalidate()
        let p3 = try #require(CGColor(colorSpace: DocColorSpace.displayP3.lightSpace, components: [3, 0.5, 0.1, 1])?
            .converted(to: DocumentPixels.linearSRGB, intent: .relativeColorimetric, options: nil)?.components).map(Double.init)
        let got = at(a)
        #expect(close(got, Array(p3.prefix(3)), 0.01), "\(got) \(p3)")
    }

    // MARK: What these documents have

    /// Every filter on an even field four times white: the ones that blur or sharpen leave it, none brings it down to white.
    @Test(arguments: SmartFilterKind.allCases.filter(\.inFloat)) func filtersDontEndAtWhite(_ k: SmartFilterKind) throws {
        var d = doc([], w: 48, h: 48)
        var l = try bitmap(d.canvas, [4, 2, 0.5])
        l.filters = [SmartFilter(k)]
        d.layers = [l]
        let got = at(d, 24, 24)
        switch k {
        case .clouds, .differenceClouds, .emboss, .highPass: #expect(got.allSatisfy { $0.isFinite && $0 >= 0 }, "\(k): \(got)")
        case .lensFlare, .addNoise: #expect(got[0] > 3, "\(k): \(got)")
        default: #expect(close(got, [4, 2, 0.5], 0.02), "\(k): \(got)")
        }
    }

    @Test func sharpeningGoesPastWhite() throws {
        var d = doc([], w: 32, h: 32)
        var u = SmartFilter(.unsharpMask); u.values["amount"] = 200; u.values["radius"] = 4; u.values["threshold"] = 0
        let i = CIImage(color: CIColor(red: 3, green: 3, blue: 3, alpha: 1, colorSpace: DocumentPixels.linearSRGB)!).cropped(to: CGRect(x: 16, y: 0, width: 16, height: 32))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32)))
        let id = try package.addAsset(image: try #require(DocumentPixels.cgImage(i, d.canvas.pixelFormat)), format: d.canvas.pixelFormat)
        var l = DocumentLayerOps.bitmapLayer(asset: id, name: "Edge", canvas: d.canvas)
        l.filters = [u]
        d.layers = [l]
        #expect(at(d, 17, 16)[0] > 3.5)
        // a filter these documents don't have, put on before: it works on the picture as it looked, and ends at white
        l.filters = [SmartFilter(.median)]
        d.layers = [l]
        let m = at(d, 28, 16)
        #expect(m[0] > 0.9 && m[0].isFinite, "\(m)")
    }

    @Test func menusOfferWhatPhotoshopDoes() {
        let c = doc([]).canvas
        for id in ["image.levels", "image.hueSaturation", "image.hdrToning", "image.bits8", "image.bits16", "image.grayscale", "adjustmentLayer.exposure", "adjustmentLayer.channelMixer",
                   "filter.gaussianBlur", "filter.unsharpMask", "filter.convert", "layer.new", "view.floatPreview", "edit.convertProfile", "style.stroke"] {
            #expect(SpecialModes.allows(id, in: c), "\(id)")
        }
        for id in ["image.curves", "image.invert", "image.autoTone", "image.cmykColor", "image.indexed", "adjustmentLayer.curves", "adjustmentLayer.vibrance", "filter.median", "filter.liquify",
                   "filter.cameraRaw", "filter.oilPaint", "blurGallery.iris", "edit.generativeFill"] {
            #expect(!SpecialModes.allows(id, in: c), "\(id)")
        }
        #expect(BlendMode.allCases.filter { $0.available(in: c) }.count == 15)
        #expect(Adjustment.Kind.allCases.filter { $0.available(in: c) }.count == 5)
    }

    @Test func infoReadsLight() throws {
        for space in [DocColorSpace.sRGB, .proPhotoRGB] {
            let d = doc([fill(DocumentPixels.compositorColor(light: RGB(12, 0.5, 0.25), from: space))], space)
            let s = try #require(DocInfo.sample(d, renderer: renderer, at: CGPoint(x: 3, y: 3)))
            let l = try #require(s.light)
            #expect(close([l.r, l.g, l.b], [12, 0.5, 0.25], 0.02) && s.r == 1, "\(space): \(l) \(s)")
        }
    }

    // MARK: HDR Toning

    /// Eight patches from 1/16 to 64 times white.
    func ramp() -> CIImage {
        var i = CIImage.empty()
        for k in 0..<8 {
            let v = CGFloat(pow(2, Double(k) * 10 / 7 - 4))
            i = CIImage(color: CIColor(red: v, green: v * 0.8, blue: v * 0.5, alpha: 1, colorSpace: DocumentPixels.linearSRGB)!)
                .cropped(to: CGRect(x: k * 32, y: 0, width: 32, height: 64)).composited(over: i)
        }
        return i.cropped(to: CGRect(x: 0, y: 0, width: 256, height: 64))
    }
    func greens(_ i: CIImage) -> [Double] {
        (0..<8).map { k in
            var px = [Float](repeating: 0, count: 4)
            DocumentPixels.floatContext.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: k * 32 + 16, y: 32, width: 1, height: 1), format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
            return Double(px[1])
        }
    }

    @Test(arguments: HDRToning.Method.allCases) func toningKeepsTheOrderWithinBlackAndWhite(_ m: HDRToning.Method) {
        let out = greens(HDRToning(m).apply(to: ramp()))
        #expect(out.allSatisfy { $0 >= 0 && $0 <= 1.0001 }, "\(out)")
        #expect(zip(out, out.dropFirst()).allSatisfy { $0 <= $1 + 1e-4 }, "\(m): \(out)")
        // all but Exposure and Gamma keep the bright patches apart
        if m != .exposureAndGamma { #expect(out[7] - out[4] > 0.02 && out[0] > 0, "\(m): \(out)") }
    }

    @Test func toningsControls() {
        let i = ramp()
        var t = HDRToning(.exposureAndGamma)
        t.exposure = -3
        let down = greens(t.apply(to: i))
        #expect(abs(down[2] - 0.8 * pow(2, 2 * 10 / 7.0 - 7)) < 0.001, "\(down)")
        // a picture with nothing brighter than white stays as it is
        let dim = ToneKernels.exposure(i, stops: -6, gamma: 1), was = greens(dim), now = greens(HDRToning(.highlightCompression).apply(to: dim))
        #expect(zip(was, now).allSatisfy { abs($0 - $1) < 0.002 }, "\(was) \(now)")
        var l = HDRToning(.localAdaptation)
        let base = greens(l.apply(to: i))
        l.exposure = 1
        #expect(greens(l.apply(to: i))[3] > base[3])
        l.exposure = 0; l.shadow = 100
        #expect(greens(l.apply(to: i))[0] > base[0])
        l.shadow = 0; l.highlight = -100
        #expect(greens(l.apply(to: i))[6] < base[6])
        l.highlight = 0; l.curve = [CurvePoint(0, 0), CurvePoint(128, 190), CurvePoint(255, 255)]
        #expect(greens(l.apply(to: i))[3] > base[3])
    }

    @Test(arguments: [8, 16]) func toningTheDocumentMergesIt(_ bits: Int) throws {
        var d = doc([], w: 64, h: 32)
        d.layers = [try bitmap(d.canvas, [6, 3, 1]), fill(Self.light(0.5, 0.5, 0.5), .linearDodge)]
        d.canvas.floatPreview = FloatPreview(exposure: -1)
        try DocumentMode.tone(&d, HDRToning(.highlightCompression), to: bits, renderer: renderer)
        #expect(d.canvas.bitDepth == bits && d.layers.count == 1 && d.layers[0].isBackground && d.canvas.floatPreview == nil)
        let got = at(d)
        #expect(got[0] > 0.97 && got[1] < got[0] && got[2] < got[1], "\(got)")
    }

    @Test func thePreviewChangesOnlyTheScreen() {
        let i = ramp(), g = greens(i)
        let p = greens(FloatPreview(exposure: 1).shown(i, more: 1))
        #expect(zip(g, p).allSatisfy { abs($0 * 4 - $1) < 0.01 * max(1, $1) }, "\(p)")
        let h = greens(FloatPreview(method: .highlightCompression).shown(i))
        #expect(h.allSatisfy { $0 <= 1 } && h[7] > h[6], "\(h)")
        #expect(FloatPreview(exposure: 99, gamma: 0).exposure == 20 && FloatPreview(gamma: 0).gamma == 0.1)
    }
}
