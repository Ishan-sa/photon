import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// 32 Bits/Channel documents in files: PSD and PSB, OpenEXR, Radiance, PFM and floating-point TIFF.
@Suite struct FloatFilesTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("float-files-\(UUID().uuidString)")
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        package = DocumentPackage(directory: dir.appendingPathComponent("a.photon"))
        try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
        renderer = DocumentRenderer(package: package)
    }

    /// Light (linear, the profile's numbers) at canvas px.
    func at(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) -> [Double] {
        guard let s = DocInfo.sample(d, renderer: r, at: CGPoint(x: x, y: y)), let l = s.light else { return [] }
        return [l.r, l.g, l.b, s.alpha]
    }
    func close(_ a: [Double], _ b: [Double], _ e: Double = 0.01) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= e * max(1, abs($1)) } }

    func fill(_ l: RGB, _ s: DocColorSpace, _ name: String) -> DocLayer { DocLayer(.fill(FillContent(.solid(DocumentPixels.compositorColor(light: l, from: s)))), name: name) }

    /// A Background six times white, a pixel layer with a soft edge, a masked fill, an adjustment.
    func picture(_ s: DocColorSpace = .sRGB) throws -> PhotonDocument {
        let c = DocCanvas(width: 40, height: 30, ppi: 240, colorSpace: s, bitDepth: 32)
        var d = PhotonDocument(canvas: c, layers: [])
        let grey = s.isGray
        let bright = CIImage(color: CIColor(red: 6, green: grey ? 6 : 1.5, blue: grey ? 6 : 0.2, alpha: 1, colorSpace: s.lightSpace)!).cropped(to: d.canvasRect)
        var back = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(image: try #require(DocumentPixels.cgImage(bright, c.pixelFormat)), format: c.pixelFormat), name: "Background", canvas: c)
        DocumentFactory.lockAsBackground(&back)
        let soft = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.5, colorSpace: s.lightSpace)!).cropped(to: CGRect(x: 0, y: 20, width: 10, height: 10))
            .composited(over: CIImage(color: .clear).cropped(to: d.canvasRect))
        let half = DocumentLayerOps.bitmapLayer(asset: try package.addAsset(image: try #require(DocumentPixels.cgImage(soft, c.pixelFormat)), format: c.pixelFormat), name: "Half", canvas: c)
        var sun = fill(RGB(20, grey ? 20 : 18, grey ? 20 : 12), s, "Sun")
        sun.mask = LayerMask(DocumentSelection.rect(CGRect(x: 20, y: 0, width: 20, height: 30), canvas: d.size))
        sun.blend = .lighten
        d.layers = [back, half, sun]
        return d
    }

    @Test(arguments: [DocColorSpace.sRGB, .displayP3, .adobeRGB, .proPhotoRGB, .workingGray], [false, true]) func photoshopFiles(_ s: DocColorSpace, _ large: Bool) throws {
        var d = try picture(s)
        d.canvas.floatPreview = { var p = FloatPreview(); p.exposure = -2; return p }()
        let want = [(5, 5), (15, 15), (30, 15)].map { at(d, renderer, $0.0, $0.1) }
        #expect(want[1][0] > 5.9 && want[2][0] > 19.8, "\(want)")
        let (data, report) = try PSDExport.data(d, renderer: renderer, large: large)
        #expect(report.layers == 3)
        #expect(Array(data[22..<24]) == [0, 32] && Array(data[4..<6]) == [0, large ? 2 : 1])
        #expect(data.range(of: Data("Lr32".utf8)) != nil)
        let to = DocumentPackage(directory: dir.appendingPathComponent("b-\(UUID().uuidString).photon"))
        try FileManager.default.createDirectory(at: to.assetsDirectory, withIntermediateDirectories: true)
        let back = try PSDImport.read(data: data, into: to).document, r = DocumentRenderer(package: to)
        #expect(back.canvas.bitDepth == 32 && back.canvas.colorSpace == s && back.canvas.ppi == 240)
        #expect(back.canvas.floatPreview == d.canvas.floatPreview)
        #expect(back.layers.map(\.name) == ["Background", "Half", "Sun"] && back.layers[2].blend == .lighten && back.layers[2].mask != nil)
        for (i, p) in [(5, 5), (15, 15), (30, 15)].enumerated() {
            let got = at(back, r, p.0, p.1)
            #expect(close(got, want[i], 0.004), "\(s) \(p): \(got) not \(want[i])")
        }
        // the merged image says the same, for programs that only read that
        let f = try PSDFile.parse(data), merged = try #require(try f.decodeCompositeFloat()), i = 15 * 40 + 30
        #expect(abs(Double(merged[0][i]) - want[2][0]) < 0.1, "\(merged[0][i])")
        #expect(f.channels == (s.isGray ? 1 : 3))
    }

    @Test func systemReadsThePSD() throws {
        let (data, _) = try PSDExport.data(try picture(), renderer: renderer)
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil)), i = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(i.width == 40 && i.height == 30)
    }

    @Test func alphaChannelsAndTransparency() throws {
        var d = try picture()
        d.layers.removeFirst()                                                       // nothing behind: transparent
        d.savedSelections = [NamedSelection(name: "Left", mask: DocumentSelection.rect(CGRect(x: 0, y: 0, width: 10, height: 30), canvas: d.size))]
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let to = DocumentPackage(directory: dir.appendingPathComponent("t.photon"))
        try FileManager.default.createDirectory(at: to.assetsDirectory, withIntermediateDirectories: true)
        let back = try PSDImport.read(data: data, into: to).document
        #expect(back.savedSelections.map(\.name) == ["Left"])
        let v = DocumentChannels.values(back.savedSelections[0], in: back, package: to)
        #expect(v.pixels[5 * 40 + 5] == 255 && v.pixels[5 * 40 + 25] == 0)
        #expect(close(at(back, DocumentRenderer(package: to), 5, 5), [1, 1, 1, 0.5]), "\(at(back, DocumentRenderer(package: to), 5, 5))")
    }

    @Test(arguments: [ExportOptions.Format.exr, .hdr, .pfm, .tiff], [DocColorSpace.sRGB, .proPhotoRGB, .workingGray]) func pictures(_ f: ExportOptions.Format, _ s: DocColorSpace) throws {
        let d = try picture(s)
        var o = ExportOptions(); o.format = f; o.colorProfile = s == .proPhotoRGB ? .proPhotoRGB : .sRGB
        let url = dir.appendingPathComponent("p-\(s).\(f.fileExtension)")
        #expect(try DocExporter.write(d, renderer: renderer, options: o, to: url) == CGSize(width: 40, height: 30))
        let to = DocumentPackage(directory: dir.appendingPathComponent("c-\(f)-\(s).photon"))
        try FileManager.default.createDirectory(at: to.assetsDirectory, withIntermediateDirectories: true)
        let back = try DocumentFactory.fromPhoto(url, settings: EditSettings(), into: to, opened: true)
        #expect(back.canvas.bitDepth == 32 && back.canvas.width == 40 && back.canvas.height == 30 && back.layers.count == 1 && back.layers[0].isBackground)
        if f == .tiff { #expect(back.canvas.colorSpace == s && back.canvas.ppi == 240) }
        if s == .workingGray, f != .hdr { #expect(back.canvas.isGray, "\(f): \(back.canvas.colorSpace)") }
        // the same light whatever the profile it is given in; RGBE has 8 bits, and nothing below black
        for p in [(5, 5), (15, 15), (30, 15)] {
            let a = LinearProbe.at(d, renderer, p.0, p.1), b = LinearProbe.at(back, DocumentRenderer(package: to), p.0, p.1)
            if f == .hdr {
                let step = (a.max() ?? 1) / 128                                      // the brightest channel's exponent is all three's
                #expect(zip(a, b).allSatisfy { abs(max($0, 0) - $1) <= step }, "\(s) \(p): \(b) not \(a)")
            } else { #expect(close(b, a, 0.002), "\(f) \(s) \(p): \(b) not \(a)") }
        }
    }

    @Test func exrKeepsTransparencyAndOddSizes() throws {
        for (w, h) in [(1, 1), (7, 17), (33, 16), (300, 50)] {
            var px = [Float](repeating: 0, count: w * h * 4)
            for i in 0..<(w * h) { let a = Float(i % 5) / 4; px[i * 4] = Float(i) * a; px[i * 4 + 1] = 0.1 * a; px[i * 4 + 2] = -0.5 * a; px[i * 4 + 3] = a }
            let data = px.withUnsafeBufferPointer { FloatFiles.exr($0.baseAddress!, w, h, alpha: true, grey: false, ppi: 72) }
            let src = try #require(CGImageSourceCreateWithData(data as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            var out = [Float](repeating: 0, count: w * h * 4)
            DocumentPixels.floatContext.render(CIImage(cgImage: cg).unpremultiplyingAlpha(), toBitmap: &out, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
            let worst = zip(px, out).map { abs($0 - $1) / max(1, abs($0)) }.max() ?? 9
            #expect(worst < 0.001, "\(w)×\(h): \(worst)")
        }
    }

    /// A document with see-through parts comes back from OpenEXR as it was, and the file's colours are multiplied by their alpha.
    @Test func exrTransparencyRoundTrip() throws {
        var d = try picture()
        d.layers.removeFirst()
        var o = ExportOptions(); o.format = .exr
        let url = dir.appendingPathComponent("clear.exr")
        _ = try DocExporter.write(d, renderer: renderer, options: o, to: url)
        let to = DocumentPackage(directory: dir.appendingPathComponent("clear.photon"))
        try FileManager.default.createDirectory(at: to.assetsDirectory, withIntermediateDirectories: true)
        let back = try #require(try FloatFiles.document(url, into: to))
        #expect(!back.layers[0].isBackground)
        for p in [(5, 5), (15, 15), (30, 15)] {
            let a = LinearProbe.at(d, renderer, p.0, p.1), b = LinearProbe.at(back, DocumentRenderer(package: to), p.0, p.1)
            #expect(close(b, a, 0.002), "\(p): \(b) not \(a)")
        }
    }

    @Test func numbersThatArentOnes() throws {
        var pfm = Data("PF\n4 1\n-1.0\n".utf8)
        for v: Float in [.nan, 1, 1, .infinity, 2, 2, 1e20, 3, 3, -.infinity, 4, 4] { withUnsafeBytes(of: v) { pfm.append(contentsOf: $0) } }
        let url = dir.appendingPathComponent("bad.pfm")
        try pfm.write(to: url)
        let d = try #require(try FloatFiles.document(url, into: package))
        for x in 0..<4 { let v = at(d, renderer, x, 0); #expect(v.count == 4 && v.allSatisfy { $0.isFinite }, "\(x): \(v)") }
        #expect(close(at(d, renderer, 1, 0), [65504, 2, 2, 1], 0.01))
        try Data("not a picture".utf8).write(to: dir.appendingPathComponent("x.exr"))
        #expect(throws: DocumentError.self) { try FloatFiles.document(dir.appendingPathComponent("x.exr"), into: package) }
    }

    @Test func whatOnlyTheseDocumentsAreSavedAs() throws {
        var d = try picture()
        #expect(ExportOptions.Format.cases(for: d.canvas).contains(.exr))
        // 8-bit files show it as the screen does
        var o = ExportOptions(); o.format = .png
        #expect(try DocExporter.encoded(d, renderer: renderer, options: o).data.count > 0)
        try DocumentMode.setBitDepth(&d, to: 16, package: package)
        #expect(!ExportOptions.Format.cases(for: d.canvas).contains(.exr))
        for f in ExportOptions.Format.floatCases {
            o.format = f
            #expect(throws: DocExporter.Failure.self) { try DocExporter.encoded(d, renderer: renderer, options: o) }
        }
        o.format = .tiff; o.bitDepth = 32
        #expect(throws: DocExporter.Failure.self) { try DocExporter.encoded(d, renderer: renderer, options: o) }
    }
}

/// The composite's light in linear sRGB, whatever the document's profile.
enum LinearProbe {
    static func at(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) -> [Double] {
        var p = [Float](repeating: 0, count: 4)
        DocumentPixels.floatContext.render(r.render(d, scale: 1), toBitmap: &p, rowBytes: 16, bounds: CGRect(x: x, y: d.canvas.height - 1 - y, width: 1, height: 1), format: .RGBAf, colorSpace: DocumentPixels.linearSRGB)
        return p.map(Double.init)
    }
}
