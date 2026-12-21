import CoreGraphics
import CoreImage
import Foundation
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
        #expect(DocCanvas(width: 1, height: 1, bitDepth: 32).bitDepth == 16)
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
}
