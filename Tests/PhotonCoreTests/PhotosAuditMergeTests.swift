import CoreImage
import Foundation
import ImageIO
import simd
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Photos-mode features meeting each other: merged and enhanced DNGs, stacks, XMP, Remove fills,
/// virtual copies (found by the 2026-12-21 audit).
@Suite(.serialized, .isolatedEngines) struct PhotosAuditMergeTests {
    static func dir() -> URL { EnhanceFixtures.tempDir() }

    /// A flat photo file.
    static func photo(_ dir: URL, _ name: String, w: Int = 240, h: Int = 160, _ c: (UInt8, UInt8, UInt8) = (120, 130, 140)) -> URL {
        let u = dir.appendingPathComponent(name)
        TestImages.write(TestImages.cgImage(w, h) { _, _ in c }, to: u, type: .jpeg)
        return u
    }

    static func xmp(rating: Int, label: String, extra: String = "") -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:Rating="\(rating)" xmp:Label="\(label)" \(extra)>
        <dc:subject><rdf:Bag><rdf:li>kitchen</rdf:li></rdf:Bag></dc:subject>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    /// Mean 8-bit sRGB of a render.
    static func mean(_ img: CIImage) -> [Double] {
        let (w, h, p) = TestImages.srgb8(img)
        var s = [0.0, 0, 0]
        for i in 0..<(w * h) { for c in 0..<3 { s[c] += Double(p[i * 4 + c]) } }
        return s.map { $0 / Double(w * h) }
    }

    @Test func anEnhancedDNGDevelopsLikeItsRAWNotAsAMergedHDR() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("A.dng")
        let tungsten = SIMD2(0.4476, 0.4074)
        var md = EnhanceDNGWriter.Metadata(make: "Test", model: "Camera", whiteXY: tungsten, software: "Photon tests")
        md.shadowBias = 3
        try EnhanceDNGWriter.write(EnhanceFixtures.scene(), metadata: md, to: raw)
        let src = try SourceImage(url: raw, isRAW: true)
        #expect(!src.isHDR)
        let wb = try #require(src.asShotWhiteBalance)
        #expect(wb.kelvin > 2600 && wb.kelvin < 3100, "as shot \(wb)")
        // Enhance on it: the new photo looks the same, with the same as-shot white balance
        let r = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true))
        let out = try SourceImage(url: r.output, isRAW: true)
        #expect(!out.isHDR)
        let wo = try #require(out.asShotWhiteBalance)
        #expect(abs(wo.kelvin - wb.kelvin) < 60 && abs(wo.tint - wb.tint) < 3)
        for e in [EditSettings(), { var e = EditSettings(); e.light.exposure = 1; e.light.whiteBalance = WhiteBalance(kelvin: 4000, tint: 10); return e }()] {
            let a = Self.mean(Pipeline.render(src, e, maxDimension: nil)), b = Self.mean(Pipeline.render(out, e, maxDimension: nil))
            for c in 0..<3 { #expect(abs(a[c] - b[c]) < 3, "\(a) vs \(b)") }
        }
    }

    @Test func createStackKeepsARatingThatCameFromXMP() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.dng"), b = dir.appendingPathComponent("b.dng"), top = dir.appendingPathComponent("a-HDR.dng")
        for u in [a, b, top] { try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(width: 256, height: 192), to: u) }
        try Self.xmp(rating: 4, label: "Red").write(to: dir.appendingPathComponent("a.xmp"), atomically: true, encoding: .utf8)
        try PhotoMerge.makeStack(top: top, members: [a, b])
        let m = try #require(Sidecar.metadata(for: a))
        #expect(m.rating == 4 && m.label == .red && m.keywords == ["kitchen"] && m.stack != nil)
    }

    @Test func enhanceFromTheCommandLineKeepsARatingThatCameFromXMP() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(width: 256, height: 192), to: a)
        try Self.xmp(rating: 4, label: "Red").write(to: dir.appendingPathComponent("a.xmp"), atomically: true, encoding: .utf8)
        let r = try Enhance.enhance(photo: a, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true, createStack: true))
        try Enhance.finish(r, original: a, settings: EditSettings())
        for u in [a, r.output] {
            let m = try #require(Sidecar.metadata(for: u))
            #expect(m.rating == 4 && m.label == .red && m.keywords == ["kitchen"] && m.stack != nil, "\(u.lastPathComponent)")
        }
    }

    @Test func anEnhancedPhotoKeepsItsRemoveFills() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("room.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(), to: raw)
        // a red patch laid by Remove over the middle
        let file = try FillStore.save(TestImages.cgImage(40, 40) { _, _ in (255, 0, 0) }, for: raw)
        var e = EditSettings()
        e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [FillPatch(file: file, x: 0.4, y: 0.4, w: 0.2, h: 0.2, engine: "test")])), name: "Remove")]
        try Sidecar.save(e, for: raw)
        let r = try Enhance.enhance(photo: raw, isRAW: true, settings: e, options: EnhanceOptions(denoise: false, rawDetails: true))
        try Enhance.finish(r, original: raw, settings: e)
        let s = try #require(try Sidecar.load(for: r.output))
        let img = Pipeline.render(try SourceImage(url: r.output, isRAW: true), s, maxDimension: nil)
        let (w, h, p) = TestImages.srgb8(img)
        let i = (h / 2 * w + w / 2) * 4
        #expect(p[i] > 240 && p[i + 1] < 15, "the fill is missing: \(p[i]), \(p[i + 1]), \(p[i + 2])")
        // and they're its own: the original's can go
        try FileManager.default.removeItem(at: FillStore.folder(for: raw))
        #expect(FileManager.default.fileExists(atPath: FillStore.folder(for: r.output).appendingPathComponent(file).path))
    }

    @Test func aMergeOrEnhanceNeverPicksUpALeftoverSidecar() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Self.photo(dir, "a.jpg"), b = Self.photo(dir, "b.jpg")
        // an earlier merge was deleted in Finder; its edits (and a virtual copy's) are still there
        var old = EditSettings(); old.light.exposure = -3
        try Sidecar.save(old, for: dir.appendingPathComponent("a-HDR.dng"))
        #expect(PhotoMergeNaming.outputURL(for: [a, b], kind: .hdr).lastPathComponent == "a-HDR-2.dng")
        try Sidecar.save(old, for: VirtualCopy.id(for: dir.appendingPathComponent("a-Enhanced-SR.tif"), index: 1))
        #expect(Enhance.outputURL(for: a, options: EnhanceOptions(superResolution: true), isRAW: false).lastPathComponent == "a-Enhanced-SR-2.tif")
    }

    @Test func enhancingAMergedHDRKeepsItsRange() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scene = try PhotoMergeTests.scene(dir)
        let set = try PhotoMergeSynth.bracket(from: scene, to: dir, name: "br", evs: [-2, 0, 2], maxEdge: 480, shift: false, movingObject: false)
        let m = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        let src = try SourceImage(url: m.url, isRAW: true)
        #expect(src.isHDR)
        let can = Enhance.availability(m.url, isRAW: true)
        #expect(can.denoise && can.superResolution && !can.rawDetails)
        let r = try Enhance.enhance(photo: m.url, isRAW: true, settings: m.settings, options: EnhanceOptions(denoise: true, amount: 100), denoiser: IdentityTileModel())
        let out = try SourceImage(url: r.output, isRAW: true)
        #expect(out.size == src.size && out.isHDR)
        #expect(Enhance.isEnhanced(r.output))
        for ev in [0.0, -3, 2] {
            var e = EditSettings(); e.light.exposure = ev
            let a = Self.mean(Pipeline.render(src, e, maxDimension: nil)), b = Self.mean(Pipeline.render(out, e, maxDimension: nil))
            for c in 0..<3 { #expect(abs(a[c] - b[c]) < 4, "EV \(ev): \(a) vs \(b)") }
        }
    }

    /// The same scene shot on Auto White Balance: each frame's numbers are for its own white.
    @Test func aBracketOnAutoWhiteBalanceMergesInOneColour() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = 320, h = 240, n = w * h
        var scene = PlanarImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v = 0.004 * pow(220, Float(x) / Float(w))                    // neutral, 8 stops left to right
            for c in 0..<3 { scene.data[c * n + y * w + x] = v * (y / 24 % 2 == 0 ? 1 : 0.7) }
        } }
        let whites = [SIMD2(0.31271, 0.32902), SIMD2(0.3457, 0.3585), SIMD2(0.38, 0.377)]
        var urls: [URL] = []
        for (i, ev) in [-2.0, 0, 2].enumerated() {
            let m = EnhanceDNGWriter.colorMatrix(white: whites[i]) * EnhanceDNGWriter.colorMatrix(white: whites[1]).inverse
            var img = PlanarImage(width: w, height: h)
            for k in 0..<n {
                let v = m * SIMD3(Double(scene.data[k]), Double(scene.data[n + k]), Double(scene.data[2 * n + k])) * exp2(ev)
                for c in 0..<3 { img.data[c * n + k] = Float(min(max(v[c], 0), 1)) }
            }
            let u = dir.appendingPathComponent("wb\(i).dng")
            let exif = EnhanceDNGWriter.EXIF(iso: 100, exposureTime: 0.01 * exp2(ev), fNumber: 8)
            try EnhanceDNGWriter.write(img, metadata: .init(make: "Test", model: "Camera", whiteXY: whites[i], exif: exif, software: "Photon tests"), to: u)
            urls.append(u)
        }
        var o = HDRMergeOptions(); o.autoAlign = false; o.autoSettings = false
        let r = try PhotoMerge.mergeHDR(urls, options: o)
        let p = MergePixels(try MergeSource(url: r.url).linear(maxDimension: nil))
        for x in stride(from: 30, to: w, by: 40) {
            let i = (12 * w + x) * 4
            let (a, b, c) = (p.px[i], p.px[i + 1], p.px[i + 2])
            #expect(max(a, b, c) / max(min(a, b, c), 1e-6) < 1.06, "tinted at \(x): \(a), \(b), \(c)")
        }
    }

    @Test func mergesFollowPhotosTurnedInTheLibrary() throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scene = try PhotoMergeTests.scene(dir)
        let set = try PhotoMergeSynth.bracket(from: scene, to: dir, name: "br", evs: [-2, 0, 2], maxEdge: 480, shift: false, movingObject: false)
        let plain = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        for u in set.urls { var e = EditSettings(); e.quarterTurns = 1; try Sidecar.save(e, for: u) }
        let turned = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        #expect(turned.width == plain.height && turned.height == plain.width)
        let pv = try PhotoMerge.previewHDR(set.urls, options: HDRMergeOptions(), edge: 300)
        #expect(pv.image.height > pv.image.width)
        // turned clockwise: what was at the bottom left is at the top left
        let a = TestImages.srgb8(Pipeline.render(try SourceImage(url: plain.url, isRAW: true), plain.settings, maxDimension: nil))
        let b = TestImages.srgb8(Pipeline.render(try SourceImage(url: turned.url, isRAW: true), plain.settings, maxDimension: nil))
        for (x, y) in [(40, 60), (200, 100), (400, 250)] {
            let i = (y * a.w + x) * 4, j = (x * b.w + (b.w - 1 - y)) * 4
            for c in 0..<3 { #expect(abs(Int(a.p[i + c]) - Int(b.p[j + c])) < 12, "(\(x), \(y)): \(a.p[i..<i + 3]) vs \(b.p[j..<j + 3])") }
        }
    }

    @Test func exportingADNGPhotonMadeDoesntPutItsNotesInTheCaption() async throws {
        let dir = Self.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("room.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(), to: raw)
        let r = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true))
        let out = dir.appendingPathComponent("out")
        let res = await (try Exporter(options: ExportOptions())).run([ExportJob(item: PhotoItem(master: r.output), settings: EditSettings())], to: out)
        #expect(res[0].error == nil)
        let src = try #require(CGImageSourceCreateWithURL(out.appendingPathComponent(res[0].name) as CFURL, nil))
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let iptc = p[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFImageDescription] == nil && iptc[kCGImagePropertyIPTCCaptionAbstract] == nil, "\(tiff) \(iptc)")
    }
}

/// The photographer's name, copyright and position, from a camera file through the DNGs Photon makes.
@Suite(.serialized, .isolatedEngines) struct PhotosAuditOwnerTests {
    static func props(_ u: URL) -> [CFString: Any] {
        CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }
    static func check(_ u: URL, _ what: String) {
        let o = DNGOwner(properties: props(u))
        #expect(o.artist == "Ishan S" && o.copyright == "© 2026 Ishan", "\(what): \(o)")
        #expect(abs((o.latitude ?? 0) - -33.856784) < 1e-5 && abs((o.longitude ?? 0) - 151.215297) < 1e-5 && abs((o.altitude ?? 0) - 12.5) < 0.01, "\(what): \(o)")
    }

    @Test func mergesEnhancesAndExportsKeepTheCopyrightAndPosition() async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scene = try PhotoMergeTests.scene(dir)
        let set = try PhotoMergeSynth.bracket(from: scene, to: dir, name: "br", evs: [-2, 0, 2], maxEdge: 480, shift: false, movingObject: false)
        for u in set.urls {
            var p = Self.props(u)
            var t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            t[kCGImagePropertyTIFFArtist] = "Ishan S"; t[kCGImagePropertyTIFFCopyright] = "© 2026 Ishan"
            p[kCGImagePropertyTIFFDictionary] = t
            p[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 33.856784, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 151.215297,
                                                kCGImagePropertyGPSLongitudeRef: "E", kCGImagePropertyGPSAltitude: 12.5, kCGImagePropertyGPSAltitudeRef: 0] as [CFString: Any]
            let cg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(u as CFURL, nil)!, 0, nil)!
            TestImages.write(cg, to: u, type: .jpeg, props: p)
        }
        let m = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        Self.check(m.url, "HDR")
        let r = try Enhance.enhance(photo: m.url, isRAW: true, settings: m.settings, options: EnhanceOptions(denoise: true), denoiser: IdentityTileModel())
        Self.check(r.output, "enhanced HDR")
        // a RAW through Enhance, and out as a JPEG
        let raw = dir.appendingPathComponent("x.dng")
        var md = EnhanceDNGWriter.Metadata(make: "Test", model: "Camera", software: "Photon tests")
        md.owner = DNGOwner(properties: Self.props(set.urls[0]))
        try EnhanceDNGWriter.write(EnhanceFixtures.scene(), metadata: md, to: raw)
        Self.check(raw, "RAW")
        let e = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true))
        Self.check(e.output, "enhanced RAW")
        _ = try SourceImage(url: e.output, isRAW: true)
        let out = dir.appendingPathComponent("out")
        let res = await (try Exporter(options: ExportOptions())).run([m.url, e.output].map { ExportJob(item: PhotoItem(master: $0), settings: EditSettings()) }, to: out)
        for x in res { #expect(x.error == nil); Self.check(out.appendingPathComponent(x.name), "exported \(x.name)") }
    }
}

/// Settings that must survive copying, resetting and exporting.
@Suite(.serialized) struct PhotosAuditSettingsTests {
    @Test func pastingKeepsThePhotosOwnRemoveFills() {
        let patch = FillPatch(file: "x.png", x: 0, y: 0, w: 0.1, h: 0.1, engine: "test")
        var target = EditSettings()
        target.layers = [Layer(.retouch(Retouch(strokes: [], fills: [patch])), name: "Remove")]
        var clip = EditSettings()
        clip.light.exposure = 1
        clip.layers = [Layer(.invert)]
        let once = clip.pasting(onto: target)
        func fills(_ e: EditSettings) -> [FillPatch] { e.layers.flatMap { l -> [FillPatch] in if case .retouch(let r) = l.adjustment { return r.fills }; return [] } }
        #expect(once.light.exposure == 1)
        #expect(fills(once) == [patch])
        #expect(once.layers.count == 2)
        // again: nothing piles up
        let twice = clip.pasting(onto: once)
        #expect(twice.layers.count == 2 && fills(twice) == [patch])
    }

    @Test func resettingAPhotoWithLightroomSettingsStaysReset() throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("a.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(width: 256, height: 192), to: raw)
        try PhotosAuditMergeTests.xmp(rating: 0, label: "", extra: "crs:Exposure2012=\"+1.50\"").write(to: dir.appendingPathComponent("a.xmp"), atomically: true, encoding: .utf8)
        #expect(try Sidecar.loadOrXMP(for: raw)?.light.exposure == 1.5)
        try Sidecar.save(EditSettings(), for: raw)            // Reset All
        #expect((try Sidecar.loadOrXMP(for: raw) ?? EditSettings()).isDefault)
    }

    @Test func exportsAreExactlyTheSizeAsked() async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (w, h) in [(400, 600), (600, 400), (401, 599), (533, 800), (700, 301), (300, 1700)] {
            let u = PhotosAuditMergeTests.photo(dir, "p\(w)x\(h).jpg", w: w, h: h)
            for edge in [100, 133, 200, 250, 299] {
                var o = ExportOptions(); o.resize = .longEdge; o.resizeValue = edge
                let r = try Exporter(options: o).export(ExportJob(item: PhotoItem(master: u), settings: EditSettings()), name: "o\(w)-\(edge).jpg", to: dir)
                #expect(r.error == nil)
                #expect(max(r.size.width, r.size.height) == CGFloat(edge), "\(w)×\(h) at \(edge): \(r.size)")
                o.resize = .height
                let r2 = try Exporter(options: o).export(ExportJob(item: PhotoItem(master: u), settings: EditSettings()), name: "h\(w)-\(edge).jpg", to: dir)
                #expect(r2.size.height == CGFloat(edge), "\(w)×\(h) height \(edge): \(r2.size)")
            }
        }
    }
}

/// Merged and enhanced photos in the rest of the app: Edit in Compose, presets, export, white balance.
@Suite(.serialized, .isolatedEngines) struct PhotosAuditOutputTests {
    static func compare(_ a: CIImage, _ b: CIImage, _ what: String, within: Int = 6) {
        #expect(abs(a.extent.width - b.extent.width) <= 1 && abs(a.extent.height - b.extent.height) <= 1, "\(what): \(a.extent.size) vs \(b.extent.size)")
        let p = TestImages.srgb8(a), q = TestImages.srgb8(b)
        var sum = 0, n = 0
        for y in stride(from: 4, to: min(p.h, q.h) - 4, by: 7) { for x in stride(from: 4, to: min(p.w, q.w) - 4, by: 7) {
            for c in 0..<3 { sum += abs(Int(p.p[(y * p.w + x) * 4 + c]) - Int(q.p[(y * q.w + x) * 4 + c])); n += 1 }
        } }
        #expect(Double(sum) / Double(max(n, 1)) < Double(within), "\(what): mean difference \(Double(sum) / Double(max(n, 1)))")
    }

    @Test func mergedAndEnhancedPhotosLookTheSameInComposeAndExported() async throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scene = try PhotoMergeTests.scene(dir)
        let set = try PhotoMergeSynth.bracket(from: scene, to: dir, name: "br", evs: [-2, 0, 2], maxEdge: 480, shift: false, movingObject: false)
        let hdr = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        var po = PanoMergeOptions(); po.autoCrop = false
        let frames = try PhotoMergeSynth.panorama(from: scene, to: dir, name: "pn", frames: 3, totalFOV: 60, frameFOV: 32, frameSize: CGSize(width: 300, height: 380))
        let pano = try PhotoMerge.mergePano(frames.urls, options: po)
        let raw = dir.appendingPathComponent("raw.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(), to: raw)
        let nr = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true))
        for (name, url, base) in [("HDR", hdr.url, hdr.settings), ("panorama", pano.url, pano.settings), ("enhanced", nr.output, EditSettings())] {
            for k in 0..<3 {
                var e = base
                if k > 0 {
                    e.light.exposure -= 1.5; e.light.highlights = -60; e.light.whiteBalance = WhiteBalance(kelvin: 4500, tint: 8)
                    e.effects.vignetteAmount = -30
                    var l = Layer(.exposure(ExposureAdjust())); l.mask = Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.3, ry: 0.3, feather: 0.4))])
                    e.layers = [Layer(.invert), l]
                }
                if k == 2 { e.quarterTurns = 1; e.transform.rotate = 3; e.crop = CropRect(x: 0.05, y: 0.1, w: 0.8, h: 0.75) }
                let src = try SourceImage(url: url, isRAW: true)
                let shown = Pipeline.render(src, e, maxDimension: nil)
                let small = Pipeline.render(src, e, maxDimension: 200)
                let kx = small.extent.width / shown.extent.width
                Self.compare(small, shown.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: kx]).cropped(to: small.extent), "\(name) \(k): preview", within: 10)
                let pkg = DocumentPackage(directory: dir.appendingPathComponent("\(name)\(k).photon"))
                let doc = try DocumentFactory.fromPhoto(url, settings: e, into: pkg)
                Self.compare(DocumentRenderer(package: pkg).render(doc, scale: 1), shown, "\(name) \(k): Edit in Compose")
                var o = ExportOptions(); o.format = .png
                let r = try Exporter(options: o).export(ExportJob(item: PhotoItem(master: url), settings: e), name: "\(name)\(k).png", to: dir)
                #expect(r.error == nil)
                Self.compare(Pipeline.render(try SourceImage(url: dir.appendingPathComponent(r.name), isRAW: false), EditSettings(), maxDimension: nil), shown, "\(name) \(k): exported")
            }
        }
    }

    /// A sidecar can come from anywhere: a fill "file" in it that's really a path stays in its folder.
    @Test func copyingFillsNeverLeavesThePhotosFolder() throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sub = dir.appendingPathComponent("shoot")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = PhotosAuditMergeTests.photo(sub, "a.jpg")
        _ = try FillStore.save(TestImages.cgImage(8, 8) { _, _ in (255, 0, 0) }, for: a)
        try Data("secret".utf8).write(to: dir.appendingPathComponent("secret.png"))
        let other = dir.appendingPathComponent("else/deep/b.jpg")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        var e = EditSettings()
        e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [FillPatch(file: "../../secret.png", x: 0, y: 0, w: 1, h: 1, engine: "t")])))]
        try FillStore.copyFills(of: e, from: a, to: other)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("else/secret.png").path))
    }

    /// A virtual copy of a photo with Remove fills, a Before state and snapshots with others: opening
    /// the photo again cleans up only fills nothing uses.
    @Test func fillsInUseAnywhereAreKept() throws {
        let dir = PhotosAuditMergeTests.dir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = PhotosAuditMergeTests.photo(dir, "a.jpg")
        func fill() throws -> (String, EditSettings) {
            let f = try FillStore.save(TestImages.cgImage(8, 8) { _, _ in (255, 0, 0) }, for: a)
            var e = EditSettings()
            e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [FillPatch(file: f, x: 0, y: 0, w: 0.1, h: 0.1, engine: "t")])))]
            return (f, e)
        }
        let (now, e1) = try fill(), (snap, e2) = try fill(), (before, e3) = try fill(), (copy, e4) = try fill(), (unused, _) = try fill()
        try Sidecar.save(e1, snapshots: [Snapshot(name: "s", settings: e2)], for: a)
        try Sidecar.saveBefore(e3, for: a)
        try Sidecar.save(e4, snapshots: [], for: VirtualCopy.id(for: a, index: 1))
        let used = try #require(Sidecar.fillsInUse(for: a))
        FillStore.collectGarbage(for: a, keeping: used)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: FillStore.folder(for: a).path))
        #expect(left == [now, snap, before, copy], "\(left) without \(unused)")
    }
}
