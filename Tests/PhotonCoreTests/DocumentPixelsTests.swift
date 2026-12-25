import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Pixel layers at the document's colour space and bit depth (DocumentPixels.swift).
struct DocumentPixelsTests {
    let package: DocumentPackage

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Pixels16.photon", isDirectory: true))
        try package.ensureFolders()
    }

    /// ProPhoto RGB's pure green: far outside sRGB.
    static let proGreen = RGB(0.1, 0.9, 0.1)

    /// The composite's numbers in the document's profile at (x, y), 16-bit precision (0…1).
    func numbers(_ d: PhotonDocument, renderer: DocumentRenderer, _ x: Int, _ y: Int, space: DocColorSpace? = nil) -> (Double, Double, Double, Double) {
        let img = renderer.render(d, scale: 1)
        var px = [UInt16](repeating: 0, count: 4)
        let r = CGRect(x: x, y: d.canvas.height - 1 - y, width: 1, height: 1)
        DocumentRenderer.context.render(img.cropped(to: r), toBitmap: &px, rowBytes: 8, bounds: r, format: .RGBA16,
                                        colorSpace: (space ?? d.canvas.colorSpace).cgSpace)
        let a = Double(px[3]) / 65535
        return (Double(px[0]) / 65535 / max(a, 1e-9), Double(px[1]) / 65535 / max(a, 1e-9), Double(px[2]) / 65535 / max(a, 1e-9), a)
    }

    func filled(_ c: RGB, space: DocColorSpace, bits: Int, w: Int = 16, h: Int = 16) -> PhotonDocument {
        let canvas = DocCanvas(width: w, height: h, ppi: 72, colorSpace: space, bitDepth: bits)
        var p = PaintContent(width: w, height: h, transform: .centred(in: canvas))
        p.items = [.fill(PaintFill(color: c, area: Mask(base: 1)))]
        return PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(p), name: "Layer 1")])
    }

    @Test func oldDocumentsAre8BitAndTheDepthIsSaved() throws {
        let json = #"{"width":10,"height":10,"colorSpace":"proPhotoRGB"}"#.data(using: .utf8)!
        let c = try JSONDecoder().decode(DocCanvas.self, from: json)
        #expect(c.bitDepth == 8 && c.pixelFormat == DocPixelFormat(space: .proPhotoRGB, bits: 8))
        #expect(DocCanvas(width: 1, height: 1).pixelFormat.isLegacy)
        let sixteen = DocCanvas(width: 4, height: 4, colorSpace: .proPhotoRGB, bitDepth: 16)
        #expect(try JSONDecoder().decode(DocCanvas.self, from: JSONEncoder().encode(sixteen)).bitDepth == 16)
        #expect(sixteen.modeLabel == "RGB/16" && sixteen.profileStatusLabel == "ProPhoto RGB (16bpc)")
        #expect(DocCanvas(width: 1, height: 1, bitDepth: 24).bitDepth == 16)
    }

    @Test func coloursConvertBetweenDocumentNumbersAndTheCompositors() {
        let c = DocumentPixels.compositorColor(Self.proGreen, from: .proPhotoRGB)
        #expect(c.r < -0.1 && c.g > 1, "ProPhoto green is outside sRGB: \(c)")
        let back = DocumentPixels.documentNumbers(c, in: .proPhotoRGB)
        #expect(abs(back.r - 0.1) < 1e-3 && abs(back.g - 0.9) < 1e-3 && abs(back.b - 0.1) < 1e-3)
        #expect(DocumentPixels.compositorColor(RGB(0.2, 0.4, 0.6), from: .sRGB) == RGB(0.2, 0.4, 0.6))
    }

    @Test func aWideColourPaintsMergesSavesAndReopensWithoutClipping() throws {
        let c = DocumentPixels.compositorColor(Self.proGreen, from: .proPhotoRGB)
        var d = filled(c, space: .proPhotoRGB, bits: 16)
        let renderer = DocumentRenderer(package: package)
        let painted = numbers(d, renderer: renderer, 4, 4)
        #expect(abs(painted.0 - 0.1) < 0.01 && abs(painted.1 - 0.9) < 0.01 && abs(painted.2 - 0.1) < 0.01, "\(painted)")
        // merged into a bitmap: a 16-bit ProPhoto PNG
        _ = try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        guard case .paint(let p) = d.layers[0].content, let asset = p.bitmapAssetID, let cg = package.bitmap(asset) else {
            Issue.record("flatten made no bitmap"); return
        }
        #expect(cg.bitsPerComponent == 16)
        #expect(DocColorSpace.matching(cg.colorSpace) == .proPhotoRGB)
        // save, reopen with a fresh renderer: the same colour
        try package.write(d)
        let reopened = try package.read()
        #expect(reopened.canvas.bitDepth == 16)
        let after = numbers(reopened, renderer: DocumentRenderer(package: package), 4, 4)
        #expect(abs(after.0 - 0.1) < 0.01 && abs(after.1 - 0.9) < 0.01 && abs(after.2 - 0.1) < 0.01, "\(after)")
    }

    @Test func the8BitSRGBDocumentKeepsItsOldPixels() throws {
        var d = filled(RGB(0.5, 0.25, 0.75), space: .sRGB, bits: 8)
        let renderer = DocumentRenderer(package: package)
        _ = try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        guard case .paint(let p) = d.layers[0].content, let asset = p.bitmapAssetID, let cg = package.bitmap(asset) else {
            Issue.record("flatten made no bitmap"); return
        }
        #expect(cg.bitsPerComponent == 8)
        #expect(DocColorSpace.matching(cg.colorSpace) == .sRGB)
        let n = numbers(d, renderer: renderer, 2, 2)
        #expect(Int((n.0 * 255).rounded()) == 128 && Int((n.1 * 255).rounded()) == 64 && Int((n.2 * 255).rounded()) == 191)
    }

    /// Distinct 16-bit values along a dark gradient's row once it's merged into a bitmap.
    func gradientSteps(bits: Int) throws -> Int {
        let w = 1024
        let canvas = DocCanvas(width: w, height: 4, ppi: 72, colorSpace: .proPhotoRGB, bitDepth: bits)
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(0, 0, 0)), GradientStop(1, RGB(0.12, 0.12, 0.12))]
        var p = PaintContent(width: w, height: 4, transform: .centred(in: canvas))
        p.items = [.gradient(PaintGradient(gradient: g, from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 1, y: 0.5)))]
        var d = PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(p), name: "Gradient")])
        let renderer = DocumentRenderer(package: package)
        _ = try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        let img = DocumentRenderer(package: package).render(d, scale: 1)
        var row = [UInt16](repeating: 0, count: w * 4)
        let r = CGRect(x: 0, y: 1, width: w, height: 1)
        DocumentRenderer.context.render(img.cropped(to: r), toBitmap: &row, rowBytes: w * 8, bounds: r, format: .RGBA16,
                                        colorSpace: DocColorSpace.proPhotoRGB.cgSpace)
        return Set(stride(from: 0, to: w * 4, by: 4).map { row[$0 + 1] }).count
    }

    @Test func aSmoothGradientHasNo8BitStepsIn16Bits() throws {
        let eight = try gradientSteps(bits: 8), sixteen = try gradientSteps(bits: 16)
        #expect(eight <= 40, "8 bits: \(eight) steps")
        #expect(sixteen > 200, "16 bits: \(sixteen) steps")
    }

    @Test func storedBitmapsAreInTheDocumentsProfileAndDepth() throws {
        let src = TestImages.cgImage(4, 4) { _, _ in (255, 0, 0) }
        let id = try package.addAsset(image: src, format: DocPixelFormat(space: .displayP3, bits: 16))
        let cg = try #require(package.bitmap(id))
        #expect(cg.bitsPerComponent == 16 && DocColorSpace.matching(cg.colorSpace) == .displayP3)
        // as given: untouched
        let same = try package.addAsset(image: src, format: .asGiven)
        #expect(package.bitmap(same)?.bitsPerComponent == 8)
    }

    // MARK: Image ▸ Mode

    @Test func sixteenToEightDithersAndEightToSixteenKeepsThePixels() throws {
        let w = 512
        let canvas = DocCanvas(width: w, height: 8, ppi: 72, colorSpace: .proPhotoRGB, bitDepth: 16)
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(0.2, 0.2, 0.2)), GradientStop(1, RGB(0.23, 0.23, 0.23))]
        var p = PaintContent(width: w, height: 8, transform: .centred(in: canvas))
        p.items = [.gradient(PaintGradient(gradient: g, from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 1, y: 0.5)))]
        var d = PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(p), name: "Gradient")])
        _ = try DocumentLayerOps.flatten(in: &d, renderer: DocumentRenderer(package: package))
        var plain = d
        try DocumentMode.setBitDepth(&d, to: 8, package: package)
        try DocumentMode.setBitDepth(&plain, to: 8, dither: false, package: package)
        #expect(d.canvas.bitDepth == 8 && d.canvas.modeLabel == "RGB/8")
        func bitmap(_ doc: PhotonDocument) -> CGImage? {
            guard case .paint(let p) = doc.layers[0].content, let a = p.bitmapAssetID else { return nil }
            return package.bitmap(a)
        }
        let dithered = try #require(bitmap(d)), rounded = try #require(bitmap(plain))
        #expect(dithered.bitsPerComponent == 8 && DocColorSpace.matching(dithered.colorSpace) == .proPhotoRGB)
        // dithered: neighbouring columns of one row mix two levels; rounded: long flat runs
        func runs(_ cg: CGImage) -> Int {
            let data = cg.dataProvider!.data! as Data
            var n = 0, last = -1
            for x in 0..<cg.width { let v = Int(data[cg.bytesPerRow * 3 + x * 4 + 1]); if v != last { n += 1; last = v } }
            return n
        }
        #expect(runs(dithered) > runs(rounded) * 4, "\(runs(dithered)) vs \(runs(rounded))")
        // back up to 16: nothing rewritten
        let before = d.layers
        try DocumentMode.setBitDepth(&d, to: 16, package: package)
        #expect(d.canvas.bitDepth == 16 && d.layers == before)
    }

    // MARK: Rendering intents

    func whiteDoc(_ space: DocColorSpace) -> PhotonDocument {
        let canvas = DocCanvas(width: 4, height: 4, ppi: 72, colorSpace: space, bitDepth: 16)
        return PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White")])
    }

    @Test func absoluteColorimetricKeepsTheSourceWhite() throws {
        let renderer = DocumentRenderer(package: package)
        // Relative (and Perceptual, Saturation: matrix profiles): white stays white
        for intent in [RenderingIntent.relativeColorimetric, .perceptual, .saturation] {
            var d = whiteDoc(.sRGB)
            try DocumentColorProfile.convert(&d, to: .proPhotoRGB, intent: intent, renderer: renderer)
            let n = numbers(d, renderer: renderer, 1, 1)
            #expect(n.0 > 0.99 && n.1 > 0.99 && n.2 > 0.99, "\(intent): \(n)")
        }
        // Absolute: sRGB's D65 white shown in D50 ProPhoto is blue
        var d = whiteDoc(.sRGB)
        try DocumentColorProfile.convert(&d, to: .proPhotoRGB, intent: .absoluteColorimetric, renderer: renderer)
        let blue = numbers(d, renderer: renderer, 1, 1)
        // D65 in ProPhoto is about (0.97, 1.01, 1.32) linear: red drops to ≈ 0.98, green and blue clip
        #expect(blue.2 > 0.99 && blue.0 < 0.99 && blue.0 < blue.2, "\(blue)")
        // ProPhoto's D50 white shown in D65 sRGB is yellow
        var e = whiteDoc(.proPhotoRGB)
        try DocumentColorProfile.convert(&e, to: .sRGB, intent: .absoluteColorimetric, renderer: renderer)
        let yellow = numbers(e, renderer: renderer, 1, 1)
        #expect(yellow.0 > 0.99 && yellow.2 < 0.9, "\(yellow)")
        // Display P3 records D50 (ICC v4): Absolute gives the Relative result from ProPhoto
        var f = whiteDoc(.proPhotoRGB)
        try DocumentColorProfile.convert(&f, to: .displayP3, intent: .absoluteColorimetric, renderer: renderer)
        let same = numbers(f, renderer: renderer, 1, 1)
        #expect(same.0 > 0.99 && same.1 > 0.99 && same.2 > 0.99, "\(same)")
        #expect(DocumentColorProfile.whiteShift(from: .sRGB, to: .adobeRGB) == nil)
    }

    @Test func convertingToASmallerGamutClipsPixelLayersForGood() throws {
        let c = DocumentPixels.compositorColor(Self.proGreen, from: .proPhotoRGB)
        var d = filled(c, space: .proPhotoRGB, bits: 16)
        let renderer = DocumentRenderer(package: package)
        _ = try DocumentLayerOps.flatten(in: &d, renderer: renderer)
        try DocumentColorProfile.convert(&d, to: .sRGB, renderer: renderer)
        guard case .paint(let p) = d.layers[0].content, let a = p.bitmapAssetID, let cg = package.bitmap(a) else { Issue.record("paint"); return }
        #expect(DocColorSpace.matching(cg.colorSpace) == .sRGB && cg.bitsPerComponent == 16)
        try DocumentColorProfile.convert(&d, to: .proPhotoRGB, renderer: renderer)
        let back = numbers(d, renderer: renderer, 4, 4)
        #expect(back.0 > 0.4 && back.2 > 0.2, "the green stayed clipped to sRGB: \(back)")
    }

    // MARK: PSD at 16 bits

    @Test func aWideColourRoundTripsThroughA16BitPSD() throws {
        let c = DocumentPixels.compositorColor(Self.proGreen, from: .proPhotoRGB)
        var d = filled(c, space: .proPhotoRGB, bits: 16)
        d.layers[0].isBackground = false
        // a second, half-transparent pixel layer over it, and a Solid Color fill below
        var fill = DocLayer(.fill(FillContent(.solid(DocumentPixels.compositorColor(RGB(0.2, 0.3, 0.9), from: .proPhotoRGB)))), name: "Blue")
        fill.opacity = 1
        d.layers.insert(fill, at: 0)
        let renderer = DocumentRenderer(package: package)
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        // header: depth 16 (bytes 22–23), RGB
        #expect(data[22] == 0 && data[23] == 16)
        let other = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Psd16In.photon", isDirectory: true))
        try other.ensureFolders()
        let r = try PSDImport.read(data: data, into: other)
        #expect(r.document.canvas.bitDepth == 16 && r.document.canvas.colorSpace == .proPhotoRGB)
        let n = numbers(r.document, renderer: DocumentRenderer(package: other), 4, 4)
        #expect(abs(n.0 - 0.1) < 0.005 && abs(n.1 - 0.9) < 0.005 && abs(n.2 - 0.1) < 0.005, "\(n)")
        // the pixel layer came back as a 16-bit bitmap
        let px = try #require(r.document.layers.first { $0.name == "Layer 1" })
        guard case .paint(let p) = px.content, let a = p.bitmapAssetID else { Issue.record("pixels"); return }
        #expect(other.bitmap(a)?.bitsPerComponent == 16)
        // the Solid Color fill's numbers are the document's
        let blue = try #require(r.document.layers.first { $0.name == "Blue" })
        if case .fill(let f) = blue.content, case .solid(let col) = f.kind {
            let back = DocumentPixels.documentNumbers(col, in: .proPhotoRGB)
            #expect(abs(back.r - 0.2) < 0.01 && abs(back.g - 0.3) < 0.01 && abs(back.b - 0.9) < 0.01, "\(back)")
        } else { Issue.record("fill") }
        // and ImageIO reads the 16-bit merged image
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(src, 0, nil)?.bitsPerComponent == 16)
    }

    @Test func a16BitPSDGradientKeepsItsSteps() throws {
        let w = 1024
        let canvas = DocCanvas(width: w, height: 4, ppi: 72, colorSpace: .proPhotoRGB, bitDepth: 16)
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(0, 0, 0)), GradientStop(1, RGB(0.12, 0.12, 0.12))]
        var p = PaintContent(width: w, height: 4, transform: .centred(in: canvas))
        p.items = [.gradient(PaintGradient(gradient: g, from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 1, y: 0.5)))]
        let d = PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(p), name: "Gradient")])
        let (data, _) = try PSDExport.data(d, renderer: DocumentRenderer(package: package))
        let other = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Psd16Grad.photon", isDirectory: true))
        try other.ensureFolders()
        let r = try PSDImport.read(data: data, into: other)
        let img = DocumentRenderer(package: other).render(r.document, scale: 1)
        var row = [UInt16](repeating: 0, count: w * 4)
        let rr = CGRect(x: 0, y: 1, width: w, height: 1)
        DocumentRenderer.context.render(img.cropped(to: rr), toBitmap: &row, rowBytes: w * 8, bounds: rr, format: .RGBA16,
                                        colorSpace: DocColorSpace.proPhotoRGB.cgSpace)
        let steps = Set(stride(from: 0, to: w * 4, by: 4).map { row[$0 + 1] }).count
        #expect(steps > 200, "\(steps) steps")
    }
}
