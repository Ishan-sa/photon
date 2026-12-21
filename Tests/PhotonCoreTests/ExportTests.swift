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
    // white bar with transparent padding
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

@Test func watermarkCornersAndSize() throws {
    let d = TestImages.dir()
    var style = WatermarkStyle(imagePath: logoURL(in: d).path)
    style.size = 0.1; style.margin = 0.01
    let wm = try Watermark(style)
    #expect(abs(wm.aspect - 380.0 / 40) < 0.01)          // transparent padding trimmed
    let r = wm.rect(width: 6000, height: 4000)
    #expect(r.width == 600 && r.maxX == 5940 && r.maxY == 3940)
    style.corner = .topLeft
    #expect(try Watermark(style).rect(width: 6000, height: 4000).origin == CGPoint(x: 60, y: 60))
}

@Test func watermarkLandsWhereItSays() throws {
    let d = TestImages.dir()
    let wm = try Watermark(WatermarkStyle(imagePath: logoURL(in: d).path))
    let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 3000, height: 2000))
    let out = wm.place(on: black)
    let r = wm.rect(width: 3000, height: 2000)
    func px(_ x: CGFloat, _ yTop: CGFloat) -> UInt8 {
        let img = out.cropped(to: CGRect(x: x, y: 2000 - yTop - 1, width: 1, height: 1))
        return TestImages.srgb8(img.transformed(by: CGAffineTransform(translationX: -x, y: -(2000 - yTop - 1)))).p[0]
    }
    #expect(px(r.midX, r.midY) > 240)
    #expect(px(r.maxX + 2, r.midY) < 10 && px(r.minX - 2, r.midY) < 10 && px(r.midX, r.maxY + 2) < 10)
}

@Test func sizeCapRespected() async throws {
    let d = TestImages.dir()
    let url = noisyPNG(6000, 4000, in: d)
    var o = ExportOptions(); o.maxKB = 2000; o.quality = 90
    let out = d.appendingPathComponent("out")
    let res = await (try Exporter(options: o)).run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: out)
    #expect(res.count == 1 && res[0].error == nil, "\(res)")
    #expect(try Data(contentsOf: out.appendingPathComponent("noise.jpg")).count <= 2_000_000)
    #expect(res[0].quality >= ImageWriter.capQualityFloor && res[0].quality <= 90)
}

@Test func sizeCapFailureReported() async throws {
    let d = TestImages.dir()
    let big = noisyPNG(3000, 2000, in: d, name: "big.png")
    let small = d.appendingPathComponent("flat.png")
    TestImages.write(TestImages.cgImage(300, 200) { _, _ in (90, 90, 90) }, to: small)
    var o = ExportOptions(); o.maxKB = 20
    let res = await (try Exporter(options: o)).run([ExportJob(item: PhotoItem(master: big), settings: EditSettings()),
                                                   ExportJob(item: PhotoItem(master: small), settings: EditSettings())],
                                                  to: d.appendingPathComponent("out"))
    #expect(res[0].error != nil)
    #expect(res[1].error == nil && res[1].bytes > 0)
}

@Test func formatsAndResize() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("a.png")
    TestImages.write(TestImages.cgImage(400, 300) { x, _ in (UInt8(x % 256), 80, 160) }, to: url)
    for f in ExportOptions.Format.allCases {
        var o = ExportOptions(); o.format = f; o.resize = .longEdge; o.resizeValue = 200
        let out = d.appendingPathComponent("out-\(f.rawValue)")
        let res = await (try Exporter(options: o)).run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: out)
        #expect(res[0].error == nil, "\(f): \(res[0].error ?? "")")
        let file = out.appendingPathComponent("a.\(f.fileExtension)")
        let src = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 200 && p[kCGImagePropertyPixelHeight] as? Int == 150, "\(f)")
    }
    var never = ExportOptions(); never.resize = .width; never.resizeValue = 5000
    #expect(never.targetSize(for: CGSize(width: 400, height: 300)) == CGSize(width: 400, height: 300))
}

@Test func namesNeverCollide() {
    let a = PhotoItem(master: URL(fileURLWithPath: "/x/IMG_1.ARW"))
    let b = PhotoItem(master: URL(fileURLWithPath: "/x/IMG_1.png"))
    let c = PhotoItem(master: URL(fileURLWithPath: "/x/beach.heic"))
    var o = ExportOptions(); o.suffix = "-edit"
    #expect(ExportNaming.names(for: [a, b, c], options: o) == ["IMG_1-edit.jpg", "IMG_1-edit 2.jpg", "beach-edit.jpg"])
    #expect(ExportNaming.defaultFolder(for: URL(fileURLWithPath: "/a/Trip")).path == "/a/Trip/Exports")
}

@Test func locationCanBeStripped() {
    let props: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 49.2]]
    #expect(ImageWriter.exportMetadata(from: props, size: .zero)[kCGImagePropertyGPSDictionary] != nil)
    #expect(ImageWriter.exportMetadata(from: props, size: .zero, stripLocation: true)[kCGImagePropertyGPSDictionary] == nil)
}

@Test func unchangedExportPixelClose() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("grad.jpg")
    TestImages.write(TestImages.cgImage(600, 400) { x, y in (UInt8(x * 255 / 600), UInt8(y * 255 / 400), 120) }, to: url,
                     type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.95])
    var o95 = ExportOptions(); o95.quality = 95
    let ex = try Exporter(options: o95)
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
    var o95 = ExportOptions(); o95.quality = 95
    let ex = try Exporter(options: o95)
    let outDir = d.appendingPathComponent("out")
    _ = await ex.run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: outDir)
    let src = CGImageSourceCreateWithURL(outDir.appendingPathComponent("meta.jpg") as CFURL, nil)!
    let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
    #expect(p[kCGImagePropertyOrientation] as? Int == 1)
    #expect(p[kCGImagePropertyDPIWidth] as? Int == 300)
    #expect(p[kCGImagePropertyProfileName] != nil)
    #expect(ImageWriter.hasICC(try Data(contentsOf: outDir.appendingPathComponent("meta.jpg"))))
    #expect(p[kCGImagePropertyPixelWidth] as? Int == 200)   // rotated by orientation 6
    #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String == "FE 16-35mm")
}

@Test func qualityScaleMapping() {
    #expect(abs(ImageWriter.appleQuality(forLibjpeg: 80) - 0.52) < 1e-9)
    #expect(abs(ImageWriter.appleQuality(forLibjpeg: 95) - 0.82) < 1e-9)
    #expect(ImageWriter.appleQuality(forLibjpeg: 82) > 0.52 && ImageWriter.appleQuality(forLibjpeg: 82) < 0.58)
}

@Test func refusesToExportIntoSourceFolder() async throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("a.png")
    TestImages.write(TestImages.cgImage(50, 40) { _, _ in (1, 2, 3) }, to: url)
    let before = try Data(contentsOf: url)
    let res = await (try Exporter(options: ExportOptions())).run([ExportJob(item: PhotoItem(master: url), settings: EditSettings())], to: d)
    #expect(res[0].error != nil)
    #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("a.jpg").path))
    #expect(try Data(contentsOf: url) == before)
}

@Test func shrunkEdgesStayClean() throws {
    let d = TestImages.dir()
    let flat = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 6000, height: 4000))
    var o95 = ExportOptions(); o95.quality = 95
    let ex = try Exporter(options: ExportOptions())
    let cg = try #require(ex.finish(flat, width: 3600, height: 2400, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
    #expect(cg.width == 3600 && cg.height == 2400)
    let img = CIImage(cgImage: cg)
    let p = TestImages.srgb8(img.cropped(to: CGRect(x: 0, y: 1200, width: 4, height: 1)).transformed(by: CGAffineTransform(translationX: 0, y: -1200))).p
    let mid = TestImages.srgb8(img.cropped(to: CGRect(x: 1800, y: 1200, width: 1, height: 1)).transformed(by: CGAffineTransform(translationX: -1800, y: -1200))).p[0]
    #expect(abs(Int(p[0]) - Int(mid)) <= 1, "edge \(p[0]) vs middle \(mid)")
}
