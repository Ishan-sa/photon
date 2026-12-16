import Testing
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation
@testable import PhotonCore

private func noisyPNG(_ w: Int, _ h: Int, in dir: URL, name: String = "noise.png") -> URL {
    let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    let cg = CIContext().createCGImage(noise, from: noise.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    let url = dir.appendingPathComponent(name)
    TestImages.write(cg, to: url)
    return url
}

private func logoURL(in dir: URL) -> URL {
    // white bar with transparent padding, like the real logo (2239×291, visible 2212×209)
    let w = 400, h = 60
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 10, y: 10, width: 380, height: 40))
    let url = dir.appendingPathComponent("logo.png")
    TestImages.write(ctx.makeImage()!, to: url)
    return url
}

@Test func watermarkRectMatchesReference() {
    // Real logo visible box is 2212×209 → aspect ≈ 10.584
    let r = Watermark.rect(forImageWidth: 6000, imageHeight: 4000, logoAspect: 2212.0 / 209)
    #expect(r.width == 558)
    #expect(abs(r.maxX - 5956) < 0.001, "\(r)")
    #expect(4000 - r.maxY == 55)
    #expect(abs(r.minX - 5398) <= 1)
}

@Test func watermarkLandsBottomRight() throws {
    let d = TestImages.dir()
    let wm = try Watermark(logoURL: logoURL(in: d))
    #expect(abs(wm.logoAspect - 380.0 / 40) < 0.01)
    let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 6000, height: 4000))
    let out = wm.place(on: black)
    let r = Watermark.rect(forImageWidth: 6000, imageHeight: 4000, logoAspect: wm.logoAspect)
    // sample a pixel inside and outside the logo rect (convert top-left rect to CI y-up)
    func px(_ x: CGFloat, _ yTop: CGFloat) -> UInt8 {
        let img = out.cropped(to: CGRect(x: x, y: 4000 - yTop - 1, width: 1, height: 1))
        return TestImages.srgb8(img.transformed(by: CGAffineTransform(translationX: -x, y: -(4000 - yTop - 1)))).p[0]
    }
    #expect(px(r.midX, r.midY) > 240)
    // exact edges: inside at the rect's first/last pixels, outside one pixel beyond
    #expect(px(r.maxX - 1, r.midY) > 200 && px(r.maxX + 1, r.midY) < 10, "right edge")
    #expect(px(r.minX + 1, r.midY) > 200 && px(r.minX - 2, r.midY) < 10, "left edge")
    #expect(px(r.midX, r.maxY - 1) > 200 && px(r.midX, r.maxY + 1) < 10, "bottom edge")
    #expect(px(r.minX - 20, r.midY) < 10)
    #expect(px(r.midX, r.maxY + 10) < 10)
}

@Test func capRespected() async throws {
    let d = TestImages.dir()
    let url = noisyPNG(6000, 4000, in: d)
    let ex = try Exporter(preset: .mls, logoURL: logoURL(in: d), maxBytes: 2_000_000)
    let out = d.appendingPathComponent("out")
    let res = await ex.run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: out)
    #expect(res.count == 1 && res[0].error == nil, "\(res)")
    let bytes = try Data(contentsOf: out.appendingPathComponent("noise.jpg")).count
    #expect(bytes <= 2_000_000)
    #expect(res[0].quality >= 80)
    #expect(res[0].shrunk, "pure noise should need a smaller width")
}

@Test func capFailureReported() async throws {
    let d = TestImages.dir()
    let big = noisyPNG(3000, 2000, in: d, name: "big.png")
    let small = d.appendingPathComponent("flat.png")
    TestImages.write(TestImages.cgImage(300, 200) { _, _ in (90, 90, 90) }, to: small)
    let ex = try Exporter(preset: .mls, logoURL: logoURL(in: d), maxBytes: 50_000)
    let res = await ex.run([ExportJob(item: PhotoItem(master: big), settings: EditSettings()),
                            ExportJob(item: PhotoItem(master: small), settings: EditSettings())],
                           to: d.appendingPathComponent("out"))
    #expect(res[0].error != nil)
    #expect(res[1].error == nil && res[1].bytes > 0)
}

@Test func unchangedExportPixelClose() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("grad.jpg")
    TestImages.write(TestImages.cgImage(600, 400) { x, y in (UInt8(x * 255 / 600), UInt8(y * 255 / 400), 120) }, to: url,
                     type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.95])
    let ex = try Exporter(preset: .fullRes, logoURL: nil)
    let outDir = d.appendingPathComponent("out")
    _ = await ex.run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: outDir)
    let a = TestImages.srgb8(CIImage(contentsOf: url)!).p
    let b = TestImages.srgb8(CIImage(contentsOf: outDir.appendingPathComponent("grad.jpg"))!).p
    #expect(a.count == b.count)
    let mean = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    #expect(mean < 1.5, "mean diff \(mean)")
}

@Test func metadataKept() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("meta.jpg")
    TestImages.write(TestImages.cgImage(300, 200) { _, _ in (10, 200, 30) }, to: url, type: .jpeg,
                     props: [kCGImagePropertyOrientation: 6,
                             kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "FE 16-35mm"]])
    let ex = try Exporter(preset: .fullRes, logoURL: nil)
    let outDir = d.appendingPathComponent("out")
    _ = await ex.run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: outDir)
    let src = CGImageSourceCreateWithURL(outDir.appendingPathComponent("meta.jpg") as CFURL, nil)!
    let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
    #expect(p[kCGImagePropertyOrientation] as? Int == 1)
    #expect(p[kCGImagePropertyDPIWidth] as? Int == 300)
    #expect(p[kCGImagePropertyProfileName] != nil)
    #expect(JPEGWriter.hasICC(try Data(contentsOf: outDir.appendingPathComponent("meta.jpg"))))
    #expect(p[kCGImagePropertyPixelWidth] as? Int == 200)   // rotated by orientation 6
    #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String == "FE 16-35mm")
}

@Test func qualityScaleMapping() {
    #expect(abs(JPEGWriter.appleQuality(forLibjpeg: 80) - 0.52) < 1e-9)
    #expect(abs(JPEGWriter.appleQuality(forLibjpeg: 95) - 0.82) < 1e-9)
    #expect(JPEGWriter.appleQuality(forLibjpeg: 82) > 0.52 && JPEGWriter.appleQuality(forLibjpeg: 82) < 0.58)
}

@Test func refusesToExportIntoSourceFolder() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("a.png")
    TestImages.write(TestImages.cgImage(50, 40) { _, _ in (1, 2, 3) }, to: url)
    let before = try Data(contentsOf: url)
    let res = await (try Exporter(preset: .fullRes, logoURL: nil)).run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: d)
    #expect(res[0].error != nil)
    #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("a.jpg").path))
    #expect(try Data(contentsOf: url) == before)
}

@Test func shrunkEdgesStayClean() throws {
    let d = TestImages.dir()
    let wm = try Watermark(logoURL: logoURL(in: d))
    _ = wm
    let flat = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 6000, height: 4000))
    let ex = try Exporter(preset: .fullRes, logoURL: nil)
    let cg = try #require(ex.renderMLS(flat, width: 3600, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
    #expect(cg.width == 3600 && cg.height == 2400)
    let img = CIImage(cgImage: cg)
    let p = TestImages.srgb8(img.cropped(to: CGRect(x: 0, y: 1200, width: 4, height: 1)).transformed(by: CGAffineTransform(translationX: 0, y: -1200))).p
    let mid = TestImages.srgb8(img.cropped(to: CGRect(x: 1800, y: 1200, width: 1, height: 1)).transformed(by: CGAffineTransform(translationX: -1800, y: -1200))).p[0]
    #expect(abs(Int(p[0]) - Int(mid)) <= 1, "edge \(p[0]) vs middle \(mid)")
}
