import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// HDR editing: the limit, the SDR look, the histogram, files written and read back. The numbers are
/// linear, 1 = SDR white.
@Suite struct HDRTests {
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    static func dir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hdr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The picture's middle row as floats (RGBA).
    static func row(_ img: CIImage) -> [SIMD4<Float>] {
        let w = Int(img.extent.width)
        var px = [Float](repeating: 0, count: w * 4)
        context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: img.extent.minX, y: img.extent.midY.rounded(), width: CGFloat(w), height: 1), format: .RGBAf, colorSpace: linear)
        return (0..<w).map { SIMD4(px[$0 * 4], px[$0 * 4 + 1], px[$0 * 4 + 2], px[$0 * 4 + 3]) }
    }

    /// A photo is drawn on the canvas: nothing of it may show beside it.
    static func besideIsUntouched(_ img: CIImage) -> Bool {
        let s = 1.171, m = 40.0, ground: Float = 0.25
        let big = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY).concatenating(CGAffineTransform(scaleX: s, y: s)).concatenating(CGAffineTransform(translationX: m, y: m)))
        let all = CGRect(x: 0, y: 0, width: (img.extent.width * s + 2 * m).rounded(), height: (img.extent.height * s + 2 * m).rounded())
        let g = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1, colorSpace: linear)!).cropped(to: all)
        let w = Int(all.width), h = Int(all.height)
        var px = [Float](repeating: 0, count: w * h * 4)
        context.render(big.composited(over: g).cropped(to: all), toBitmap: &px, rowBytes: w * 16, bounds: all, format: .RGBAf, colorSpace: linear)
        for y in 0..<h { for x in 0..<w where x < 38 || y < 38 || x >= w - 38 || y >= h - 38 {
            for c in 0..<3 where abs(px[(y * w + x) * 4 + c] - ground) > 0.002 { return false }
        } }
        return true
    }

    @Test func clippingAndVisualizeStayOnThePhoto() {
        #expect(Self.besideIsUntouched(HDR.clipping(Self.ramp(), limit: 2)))
        #expect(Self.besideIsUntouched(HDR.visualize(Self.ramp())))
    }

    @Test func scalingLeavesNoDarkRingBesideALamp() throws {
        let img = CIImage(color: CIColor(red: 8, green: 7, blue: 5, alpha: 1, colorSpace: Self.linear)!).cropped(to: CGRect(x: 100, y: 0, width: 156, height: 64))
            .composited(over: CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1, colorSpace: Self.linear)!).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 64)))
        let r = Self.row(HDR.scaled(img, to: CGRect(x: 0, y: 0, width: 80, height: 20)))
        #expect(r.map(\.x).min()! > 0.24)                    // Lanczos alone goes below 0 here
        #expect(abs(r[60].x - 8) < 0.02 && abs(r[5].x - 0.3) < 0.002)
        // an SDR picture is scaled as Lanczos does it
        let flat = Self.ramp().applyingFilter("CIExposureAdjust", parameters: ["inputEV": -3.5]), size = CGRect(x: 0, y: 0, width: 80, height: 20)
        let a = Self.row(HDR.scaled(flat, to: size)), b = Self.row(flat.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": 20.0 / 64, "inputAspectRatio": 1]).cropped(to: size))
        #expect(zip(a, b).allSatisfy { abs($0.x - $1.x) < 0.002 })
    }

    /// The largest part of a colour in Rec. 2020, which is what the limit and white are measured by.
    static func top(_ c: SIMD4<Float>) -> Float {
        max(0.627404 * c.x + 0.329283 * c.y + 0.043313 * c.z, 0.069097 * c.x + 0.919540 * c.y + 0.011362 * c.z, 0.016391 * c.x + 0.088013 * c.y + 0.895595 * c.z)
    }

    /// Light at column `x` of the ramp files: 0 … 8 (three stops above white), a little warm.
    static func light(_ x: Int, _ w: Int) -> Float { let v = Float(x) / Float(w - 1); return v * v * 8 }
    static func ramp(_ w: Int = 256, _ h: Int = 64) -> CIImage {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let l = light(x, w), i = (y * w + x) * 4; px[i] = l; px[i + 1] = l * 0.9; px[i + 2] = l * 0.8 } }
        return CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: linear)
    }

    /// An HDR photo as a phone or another program makes one: floating-point TIFF or PQ PNG.
    static func file(_ d: URL, _ name: String = "ramp.png") throws -> URL {
        let url = d.appendingPathComponent(name), png = name.hasSuffix("png"), img = ramp()
        let cg = try #require(context.createCGImage(img, from: img.extent, format: png ? .RGBA16 : .RGBAf, colorSpace: CGColorSpace(name: png ? CGColorSpace.displayP3_PQ : CGColorSpace.extendedLinearDisplayP3)!))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, (png ? UTType.png : .tiff).identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    static func hdr(_ set: (inout EditSettings) -> Void = { _ in }) -> EditSettings { var e = EditSettings(); e.hdr.enabled = true; set(&e); return e }

    @Test func offChangesNothing() {
        let img = Self.ramp()
        #expect(HDR.finish(img, HDRParams(), .hdr) === img && HDR.finish(img, HDRParams(), .sdr) === img)
        var limited = HDRParams(); limited.limit = 1; limited.sdr.brightness = 50          // settings kept while the button is off
        #expect(HDR.finish(img, limited, .sdr) === img)
    }

    @Test func theLimitCutsByStopsAndKeepsTheColour() {
        for stops in [0.0, 1, 2.5] {
            var p = HDRParams(); p.enabled = true; p.limit = stops
            let r = Self.row(HDR.finish(Self.ramp(), p, .hdr)), peak = Float(pow(2, stops))
            #expect(abs(Self.top(r[255]) - peak) < peak * 0.003, "\(stops): \(r[255])")
            #expect(abs(r[255].y / r[255].x - 0.9) < 0.01)                                  // not clipped channel by channel
            let below = (0..<256).last { Self.light($0, 256) < peak * 0.9 }!
            #expect(abs(r[below].x - Self.light(below, 256)) < 0.01 * peak)
        }
    }

    @Test func theSDRLookEndsAtWhiteAndLeavesTheDarkHalfAlone() {
        var p = HDRParams(); p.enabled = true
        let r = Self.row(HDR.finish(Self.ramp(), p, .sdr))
        for x in 0..<256 {
            #expect(Self.top(r[x]) <= 1.001, "\(x)")
            if Self.light(x, 256) < 0.48 { #expect(abs(r[x].x - Self.light(x, 256)) < 0.004) }
            if x > 0 { #expect(r[x].x >= r[x - 1].x - 0.001) }                               // never turns back
        }
        #expect(r[255].x > r[150].x + 0.05)                                                   // there's still something in the highlights
        // each of the settings does what it's called
        func y(_ set: (inout SDRRendition) -> Void) -> [SIMD4<Float>] { var q = p; set(&q.sdr); return Self.row(HDR.finish(Self.ramp(), q, .sdr)) }
        #expect(y { $0.brightness = 50 }[60].x > r[60].x * 1.2)
        #expect(y { $0.midtones = 50 }[60].x > r[60].x * 1.1)
        #expect(y { $0.shadows = 80 }[30].x > r[30].x * 1.1)
        #expect(y { $0.highlights = -80 }[90].x < r[90].x - 0.03)
        #expect(y { $0.whites = -80 }[240].x < r[240].x - 0.02)
        let c = y { $0.contrast = 60 }
        #expect(c[30].x < r[30].x && c[80].x > r[80].x)
        let s = y { $0.saturation = -100 }[60]
        #expect(abs(s.x - s.z) < 0.02 && r[60].x - r[60].z > 0.05)
    }

    @Test func hdrFilesKeepTheirLightOnlyInHDR() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        for name in ["ramp.png", "ramp.tif"] {
            let src = try SourceImage(url: Self.file(d, name), isRAW: false)
            #expect(src.hasHDR && src.hdrKind == (name.hasSuffix("png") ? .hdrSpace : .floatingPoint))
            for edge in [nil, 128 as CGFloat?] {
                let r = Self.row(Pipeline.render(src, Self.hdr(), maxDimension: edge, hdr: .hdr)), n = r.count
                #expect(n == (edge == nil ? 256 : 128))
                #expect(abs(r[n * 3 / 4].x - 4.5) < 0.25, "\(name) \(r[n * 3 / 4])")
                #expect(Self.row(Pipeline.render(src, Self.hdr(), maxDimension: edge)).allSatisfy { Self.top($0) <= 1.0021 })
            }
            // Exposure moves the light above white too
            let up = Self.row(Pipeline.render(src, Self.hdr { $0.light.exposure = -1 }, maxDimension: nil, hdr: .hdr))
            #expect(abs(up[192].x - 2.27) < 0.3, "\(up[192])")
        }
    }

    @Test func aPlainPhotoHasNoneButCanBePushedThere() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("plain.jpg"), img = Self.ramp().applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.1, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0.1, w: 0)])
        try Self.context.writeJPEGRepresentation(of: img, to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let src = try SourceImage(url: url, isRAW: false)
        #expect(!src.hasHDR)
        let r = Self.row(Pipeline.render(src, Self.hdr { $0.light.exposure = 2 }, maxDimension: nil, hdr: .hdr))
        #expect(r[255].x > 2.4 && r[255].x < 4.1, "\(r[255])")
    }

    @Test func histogramSplitsAtWhiteAndCountsStops() {
        var p = HDRParams(); p.enabled = true
        let h = HDRHistogram.compute(HDR.finish(Self.ramp(), p, .hdr), limit: 4, context: Self.context)
        // light = 8 v²: above 1 from v = 0.354 on
        #expect(abs(h.aboveSDR - 0.646) < 0.03 && h.clipped == 0)
        #expect(abs(h.topStops - 2.95) < 0.12)
        let right = h.red[HDRHistogram.sdrBins...], third = HDRHistogram.sdrBins + 3 * HDRHistogram.stopBins
        #expect(right.reduce(0, +) > 0 && h.red[third...].reduce(0, +) == 0)                 // nothing in the fourth stop
        #expect(h.red.reduce(0, +) == h.blue.reduce(0, +))
        p.limit = 1
        let c = HDRHistogram.compute(HDR.finish(Self.ramp(), p, .hdr), limit: 1, context: Self.context)
        #expect(c.clipped > 0.45 && abs(c.topStops - 1) < 0.02)
        #expect(HDRHistogram.bin(0) == 0 && HDRHistogram.bin(1) == HDRHistogram.sdrBins - 1 && HDRHistogram.bin(1.01) == HDRHistogram.sdrBins && HDRHistogram.bin(100) == HDRHistogram.bins - 1)
    }

    @Test func visualizeHasAColourForEachStop() {
        let r = Self.row(HDR.visualize(Self.ramp()))
        func at(_ l: Float) -> SIMD4<Float> { r[(0..<256).first { Self.light($0, 256) >= l }!] }
        let grey = at(0.5), one = at(1.5), two = at(3), three = at(6)
        #expect(abs(grey.x - grey.z) < 0.01)
        #expect(one.y > 0.6 && one.z > 0.7 && one.x < 0.1)
        #expect(two.z > 0.8 && two.y < 0.2 && two.x < 0.1)
        #expect(three.x > 0.2 && three.z > 0.6 && three.y < 0.1)
    }

    // MARK: Export

    private func export(_ src: URL, _ e: EditSettings, _ d: URL, _ set: (inout ExportOptions) -> Void) async throws -> URL {
        var o = ExportOptions()
        o.hdr = HDRExport()
        set(&o)
        let item = PhotoItem(master: src)
        let name = "out-\(UUID().uuidString).\(o.format.fileExtension)"
        let x = try Exporter(options: o, keywords: KeywordList(), privacy: SavedLocationStore(folder: d).privacy())
        let r = await Exporter.onItsOwnThread { x.export(ExportJob(item: item, settings: e), name: name, to: d) }
        #expect(r.error == nil, "\(r.error ?? "")")
        return d.appendingPathComponent(name)
    }

    @Test func exportsReadBackAsHDR() async throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let src = try Self.file(d)
        let out = d.appendingPathComponent("Exports"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let sdr = Self.row(Pipeline.render(try SourceImage(url: src, isRAW: false), Self.hdr(), maxDimension: nil))
        for (f, compatible, kind) in [(ExportOptions.Format.jpeg, true, HDRFiles.Kind.gainMap), (.jpeg, false, .gainMap), (.heic, true, .gainMap), (.avif, true, .gainMap),
                                      (.heic, false, .hdrSpace), (.avif, false, .hdrSpace), (.png, true, .hdrSpace), (.tiff, true, .floatingPoint)] {
            for profile in [ExportOptions.ColorProfile.sRGB, .displayP3] {
                let u = try await export(src, Self.hdr(), out) { $0.format = f; $0.hdr = HDRExport(maximizeCompatibility: compatible); $0.colorProfile = profile; $0.quality = 95 }
                #expect(HDRFiles.kind(u) == kind, "\(f) \(compatible)")
                let r = Self.row(try #require(HDRFiles.read(u)))
                #expect(r.count == 256)
                for x in [60, 120, 190, 240] {
                    let want = Self.light(x, 256)
                    #expect(abs(r[x].x - want) < max(0.03, want * 0.06), "\(f) \(compatible) \(profile) at \(x): \(r[x].x) for \(want)")
                }
                if kind == .gainMap {         // and what an SDR program shows is the SDR look
                    let plain = Self.row(try #require(CIImage(contentsOf: u)))
                    for x in [60, 120, 190, 240] { #expect(abs(plain[x].x - sdr[x].x) < 0.03, "\(f) \(x): \(plain[x].x) \(sdr[x].x)") }
                }
                // it opens in Photon as an HDR photo
                #expect(try SourceImage(url: u, isRAW: false).hasHDR)
            }
        }
    }

    @Test func exportWithoutHDRIsAsItWas() async throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let src = try Self.file(d)
        let out = d.appendingPathComponent("Exports"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // HDR Output on a photo not edited in HDR, and HDR editing without HDR Output: SDR files
        let plain = try await export(src, EditSettings(), out) { _ in }, sdr = try await export(src, Self.hdr(), out) { $0.hdr = nil }
        #expect(HDRFiles.kind(plain) == nil)
        #expect(HDRFiles.kind(sdr) == nil)
        let off = try await export(src, EditSettings(), out) { $0.hdr = nil }
        let a = try Data(contentsOf: plain), b = try Data(contentsOf: off)
        #expect(a == b)
        // and the dialog's saved settings don't mention it
        let j = String(decoding: try JSONEncoder().encode(ExportOptions()), as: UTF8.self)
        #expect(!j.contains("hdr"))
        var o = ExportOptions(); o.hdr = HDRExport(maximizeCompatibility: false)
        #expect(try JSONDecoder().decode(ExportOptions.self, from: JSONEncoder().encode(o)) == o)
    }

    @Test func gainMapsLastThroughMetadataAndSizeCaps() async throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let src = try Self.file(d)
        var m = LibraryMetadata(); m.rating = 4; m.label = .red
        let capped = d.appendingPathComponent("capped", isDirectory: true); try FileManager.default.createDirectory(at: capped, withIntermediateDirectories: true)
        for f in [ExportOptions.Format.jpeg, .heic, .avif] {
            let img = Self.ramp(), cs = CGColorSpace(name: CGColorSpace.sRGB)!
            var p = HDRParams(); p.enabled = true
            let sdr = HDR.finish(img, p, .sdr), cg = try #require(Self.context.createCGImage(sdr, from: sdr.extent, format: .RGBA8, colorSpace: cs))
            let gain = try #require(HDRFiles.gainMap(sdr: sdr, hdr: img, colorSpace: cs, context: Self.context))
            let data = ImageWriter.encode(cg, format: f, quality: 90, metadata: ImageWriter.mark(ImageWriter.exportMetadata(from: [:], size: sdr.extent.size), m, keywords: KeywordList(), keepsKeywords: false), gainMap: gain)
            let u = d.appendingPathComponent("marked.\(f.fileExtension)"); try data.write(to: u)
            #expect(HDRFiles.kind(u) == .gainMap, "\(f)")
            #expect(abs(Self.row(try #require(HDRFiles.read(u)))[240].x - Self.light(240, 256)) < 0.5, "\(f)")
            #expect(LibraryMetadataXMP.embedded(u)?.label == .red, "\(f)")
            // under a size: still HDR
            let small = try await export(src, Self.hdr(), capped) { $0.format = f; $0.maxKB = 60 }
            #expect(HDRFiles.kind(small) == .gainMap, "\(f)")
        }
    }

    /// The system can't add XMP to an AVIF that's written, so Photon writes it with the picture: nothing may be lost for it.
    @Test func anAVIFHasTheMetadataAHEICHas() throws {
        var props = ImageWriter.exportMetadata(from: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Cam 1", kCGImagePropertyTIFFArtist: "Someone"] as [CFString: Any],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 49.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 123.25, kCGImagePropertyGPSLongitudeRef: "W"] as [CFString: Any],
        ], size: CGSize(width: 256, height: 64))
        var m = LibraryMetadata(); m.rating = 4; m.label = .red; m.keywords = ["one", "plage été"]
        props = ImageWriter.mark(props, m, keywords: KeywordList(), keepsKeywords: false)
        let cg = try #require(Self.context.createCGImage(Self.ramp(), from: CGRect(x: 0, y: 0, width: 256, height: 64)))
        props[ImageWriter.facesKey] = [FaceRegionsXMP.Region(rect: CGRect(x: 0.25, y: 0.2, width: 0.25, height: 0.5), name: "Sam")]
        func read(_ f: ExportOptions.Format) throws -> [CFString: Any] {
            let s = try #require(CGImageSourceCreateWithData(ImageWriter.encode(cg, format: f, quality: 80, metadata: props) as CFData, nil))
            let x = try #require(CGImageSourceCopyMetadataAtIndex(s, 0, nil))
            #expect(FaceRegionsXMP.read(x).map(\.name) == ["Sam"], "\(f)")
            #expect(CGImageMetadataCopyStringValueWithPath(x, nil, "xmp:Label" as CFString) as String? == "Red", "\(f)")
            return CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as! [CFString: Any]
        }
        let a = try read(.avif), h = try read(.heic)
        for (d, keys) in [(kCGImagePropertyTIFFDictionary, [kCGImagePropertyTIFFModel, kCGImagePropertyTIFFArtist]),
                          (kCGImagePropertyExifDictionary, [kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifFNumber, kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifPixelXDimension]),
                          (kCGImagePropertyGPSDictionary, [kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLongitudeRef]),
                          (kCGImagePropertyIPTCDictionary, [kCGImagePropertyIPTCKeywords, kCGImagePropertyIPTCStarRating])] {
            for k in keys {
                let x = (a[d] as? [CFString: Any])?[k], y = (h[d] as? [CFString: Any])?[k]
                #expect(x != nil && "\(x!)" == "\(y ?? "")", "\(k): \(String(describing: x)), HEIC \(String(describing: y))")
            }
        }
    }

    // MARK: Settings

    @Test func settingsAreOnlyWrittenWhenUsed() throws {
        let plain = String(decoding: try JSONEncoder().encode(EditSettings()), as: UTF8.self)
        #expect(!plain.contains("\"hdr\"") && !plain.contains("lensBlur"))
        let e = Self.hdr { $0.hdr.limit = 2; $0.hdr.sdr.whites = -20 }
        #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e)) == e && !e.isDefault)
        let odd = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"hdr": {"enabled": true, "limit": 99, "sdr": {"contrast": -400, "whites": "x"}}}"#.utf8)).hdr
        #expect(odd.enabled && odd.limit == 4 && odd.sdr.contrast == -100 && odd.sdr.whites == 0)
    }

    @Test func copyPresetAndHistory() throws {
        let e = Self.hdr { $0.hdr.limit = 2 }
        #expect(e.pasting(onto: EditSettings()).hdr == e.hdr)
        let p = Preset(name: "Bright", from: e, groups: [.hdr])
        #expect(p.apply(to: EditSettings()).hdr == e.hdr)
        #expect(HistoryLabel.describe(from: EditSettings(), to: Self.hdr()).contains("HDR"))
    }

    // MARK: XMP

    @Test func xmpBothWays() throws {
        var e = Self.hdr { $0.hdr.limit = 2.5; $0.hdr.sdr.brightness = 12; $0.hdr.sdr.saturation = -30 }
        e.lensBlur.active = true; e.lensBlur.amount = 62; e.lensBlur.boost = 20; e.lensBlur.range = FocalRange(nearEdge: -20, near: 10, far: 40, farEdge: 90)
        for s in BokehShape.allCases {
            e.lensBlur.shape = s
            let d = try #require(XMPLensBlurHDR.packet(e, into: nil))
            let back = try #require(XMPDevelop.settings(xmp: d, isRAW: true))
            #expect(back.lensBlur == e.lensBlur, "\(s)")
            #expect(back.hdr == e.hdr)
        }
        // Subject Focus stays Subject Focus
        e.lensBlur.range = nil
        #expect(XMPDevelop.settings(xmp: try #require(XMPLensBlurHDR.packet(e, into: nil)), isRAW: true)?.lensBlur.range == nil)
    }

    @Test func xmpAsLightroomWritesItIsRead() throws {
        let x = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:Rating="3"
         crs:Exposure2012="+0.50" crs:HDREditMode="1" crs:HDRMaxValue="+3.00" crs:SDRBrightness="+10" crs:SDRBlend="0">
        <crs:LensBlur crs:Version="1" crs:Active="True" crs:FocalRange="-46 0 24 70" crs:FocalRangeSource="2" crs:BlurAmount="70" crs:BokehShape="0" crs:BokehShapeDetail="0"
         crs:HighlightsThreshold="50" crs:HighlightsBoost="35" crs:CatEyeAmount="0" crs:CatEyeScale="100" crs:SphericalAberration="80"/>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let e = try #require(XMPDevelop.settings(xmp: Data(x.utf8), isRAW: true))
        #expect(e.light.exposure == 0.5 && e.hdr.enabled && e.hdr.limit == 3 && e.hdr.sdr.brightness == 10)
        #expect(e.lensBlur.active && e.lensBlur.amount == 70 && e.lensBlur.boost == 35 && e.lensBlur.shape == .bubble)
        #expect(e.lensBlur.range == FocalRange(nearEdge: -46, near: 0, far: 24, farEdge: 70))
        // written into it: the rest stays
        var changed = e; changed.lensBlur.amount = 30; changed.hdr = HDRParams()
        let d = try #require(XMPLensBlurHDR.packet(changed, into: Data(x.utf8)))
        let back = try #require(XMPDevelop.settings(xmp: d, isRAW: true))
        #expect(back.lensBlur.amount == 30 && back.hdr == HDRParams() && back.light.exposure == 0.5)
        #expect(LibraryMetadataXMP.parse(xmp: d)?.rating == 3)
    }

    @Test func xmpIsSavedBesideThePhotoWhenAsked() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let photo = try Self.file(d, "IMG_1.tif"), before = try Data(contentsOf: photo)
        let u = try XMPLensBlurHDR.save(Self.hdr(), besides: photo)
        #expect(u.lastPathComponent == "IMG_1.xmp" && XMPDevelop.settings(for: photo)?.hdr.enabled == true)
        #expect(try Data(contentsOf: photo) == before)
    }
}
