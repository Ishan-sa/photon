import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The Grid's pictures of edited photos: the same look as Develop, the crop and turns, and the cache on disk.
@Suite struct DevelopedThumbnailTests {
    static func folder() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("thumbs-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// The mean and 95th-percentile colour difference (ΔE, CIE 1976) of two pictures of one size.
    static func deltaE(_ a: CGImage, _ b: CGImage) -> (mean: Double, p95: Double) {
        let w = min(a.width, b.width), h = min(a.height, b.height)
        func lab(_ i: CGImage) -> [Float] {
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            var out = [Float](repeating: 0, count: w * h * 3)
            func lin(_ v: UInt8) -> Float { let c = Float(v) / 255; return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
            func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : 7.787 * t + 16 / 116 }
            for k in 0..<(w * h) {
                let r = lin(px[k * 4]), g = lin(px[k * 4 + 1]), b = lin(px[k * 4 + 2])
                let x = f((0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.9505), y = f(0.2126 * r + 0.7152 * g + 0.0722 * b), z = f((0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.089)
                out[k * 3] = 116 * y - 16; out[k * 3 + 1] = 500 * (x - y); out[k * 3 + 2] = 200 * (y - z)
            }
            return out
        }
        let x = lab(a), y = lab(b)
        var d = (0..<(w * h)).map { k in Double(hypotf(hypotf(x[k * 3] - y[k * 3], x[k * 3 + 1] - y[k * 3 + 1]), x[k * 3 + 2] - y[k * 3 + 2])) }
        d.sort()
        return (d.reduce(0, +) / Double(d.count), d[Int(Double(d.count - 1) * 0.95)])
    }

    static var strong: EditSettings {
        var e = EditSettings()
        e.light.exposure = 0.6; e.light.contrast = 25; e.light.highlights = -70; e.light.shadows = 60; e.light.temperature = 15; e.light.vibrance = 30
        e.light.clarity = 45; e.light.texture = 40; e.light.dehaze = 20
        e.detail.sharpenAmount = 80; e.detail.noiseLuminance = 30
        e.hsl.saturation[5] = -40; e.effects.vignetteAmount = -30; e.lens.distortion = 10
        return e
    }

    private func photo(_ dir: URL, _ name: String = "room.jpg") -> URL {
        var room = SyntheticRoom(pitch: 4, roll: 1, yaw: 8)
        room.seed = 3
        let u = dir.appendingPathComponent(name)
        UprightAutoTests.write(room, u)
        return u
    }

    @Test func looksLikeDevelop() throws {
        let dir = Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = photo(dir)
        var cropped = Self.strong; cropped.crop = CropRect(x: 0.3, y: 0.2, w: 0.3, h: 0.4)
        var turned = Self.strong; turned.quarterTurns = 1
        for (what, e) in [("strong edits", Self.strong), ("a tight crop", cropped), ("turned", turned)] {
            let t = try #require(DevelopedThumbnail.render(u, isRAW: false, e))
            // as Develop draws it: from its own proxy, scaled down
            let d = try #require(DevelopedThumbnail.render(u, isRAW: false, e, proxy: DevelopedThumbnail.developProxy))
            #expect(t.width == d.width && t.height == d.height && max(t.width, t.height) == 320)
            let diff = Self.deltaE(t, d)
            #expect(diff.mean < 1.2 && diff.p95 < 4, "\(what): ΔE \(diff)")
        }
        let c = try #require(DevelopedThumbnail.render(u, isRAW: false, cropped))
        #expect(abs(Double(c.width) / Double(c.height) - 0.3 * 1400 / (0.4 * 933)) < 0.02, "the crop's shape")
        let r = try #require(DevelopedThumbnail.render(u, isRAW: false, turned))
        #expect(r.height == 320 && r.width < r.height)
    }

    /// The tone and colour of a photo with no edits to speak of are the file's own.
    @Test func noColourShift() throws {
        let dir = Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = photo(dir)
        var e = EditSettings(); e.crop = CropRect(x: 0, y: 0, w: 1, h: 0.999)
        let t = try #require(DevelopedThumbnail.render(u, isRAW: false, e))
        let own = try #require(SourceImage.thumbnail(u, maxPixel: 320))
        let file = try #require(CIContext().createCGImage(own, from: own.extent))
        #expect(Self.deltaE(t, file).mean < 1.5)
        let kept = try #require(ThumbnailCache.encode(t).flatMap(ThumbnailCache.decode))
        #expect(Self.deltaE(t, kept).mean < 1, "nor from being kept as a JPEG")
    }

    @Test func theKeyFollowsWhatsDrawn() throws {
        let dir = Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = photo(dir), v = photo(dir, "other.jpg")
        let e = Self.strong
        let k = try #require(DevelopedThumbnail.key(u, e))
        #expect(DevelopedThumbnail.key(u, e) == k)
        var g = e; g.guides = [Guide(x1: 0, y1: 0, x2: 1, y2: 9)]
        #expect(DevelopedThumbnail.key(u, g) == k, "guides aren't drawn")
        var x = e; x.light.exposure += 0.01
        #expect(DevelopedThumbnail.key(u, x) != k)
        #expect(DevelopedThumbnail.key(v, e) != k)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: u.path)
        #expect(DevelopedThumbnail.key(u, e) != k, "another file by that name")
        #expect(DevelopedThumbnail.key(dir.appendingPathComponent("gone.jpg"), e) == nil)
    }

    @Test func theCacheKeepsThemAndStaysWithinItsLimit() throws {
        let dir = Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = photo(dir)
        let img = try #require(DevelopedThumbnail.render(u, isRAW: false, Self.strong))
        let size = try #require(ThumbnailCache.encode(img)).count
        let c = ThumbnailCache(folder: dir.appendingPathComponent("cache"), limit: size * 10)
        #expect(c.image("ab") == nil)
        for i in 0..<14 {
            let k = String(format: "%02x-%d", i, i)
            c.store(img, k)
            let at = Date(timeIntervalSinceNow: Double(i) * 60 - 5000)
            try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: c.file(k).path)
        }
        #expect(c.image("0d-13")?.width == img.width)
        c.trim()
        let left = (0..<14).filter { FileManager.default.fileExists(atPath: c.file(String(format: "%02x-%d", $0, $0)).path) }
        #expect(left == Array(6..<14), "the ones used longest ago went: \(left)")
        // something else's file in its place, or half a file
        try Data("nonsense".utf8).write(to: c.file("0d-13"))
        #expect(c.image("0d-13") == nil)
    }

    @Test func stopsWhenAsked() {
        let dir = Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(DevelopedThumbnail.render(photo(dir), isRAW: false, Self.strong, cancelled: { true }) == nil)
        #expect(DevelopedThumbnail.render(dir.appendingPathComponent("gone.jpg"), isRAW: false, Self.strong) == nil)
    }

    /// Prints how far each proxy size is from Develop, and what it takes, on photos of your own:
    /// PHOTON_TEST_THUMBS=<folder of copies> swift test --filter proxySizes
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTON_TEST_THUMBS"] != nil)) func proxySizes() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PHOTON_TEST_THUMBS"]!)
        let items = try PhotoScanner.scan(dir)
        var tone = EditSettings(); tone.light.exposure = 0.6; tone.light.highlights = -60; tone.light.shadows = 40; tone.light.temperature = 12
        var crop = Self.strong; crop.crop = CropRect(x: 0.4, y: 0.4, w: 0.25, h: 0.25)
        var grain = Self.strong; grain.effects.grainAmount = 60; grain.light.clarity = 100; grain.light.texture = 100
        for raw in [false, true] {
            let list = items.filter { $0.isRAW == raw }.prefix(8)
            guard !list.isEmpty else { continue }
            for (what, e) in [("tone", tone), ("strong", Self.strong), ("crop 25%", crop), ("extreme", grain)] {
                for p in [320.0, 480, 640, 960, 1280] as [CGFloat] {
                    var m: [Double] = [], q: [Double] = [], t = 0.0
                    for it in list {
                        let ref = try #require(DevelopedThumbnail.render(it.master, isRAW: raw, e, proxy: 2560))
                        let t0 = Date()
                        let img = try #require(DevelopedThumbnail.render(it.master, isRAW: raw, e, proxy: p))
                        t += Date().timeIntervalSince(t0)
                        let d = Self.deltaE(img, ref)
                        m.append(d.mean); q.append(d.p95)
                    }
                    print(String(format: "proxy %@ %@ %4.0f: mean dE %.2f (worst %.2f), p95 %.2f (worst %.2f), %.0f ms", raw ? "RAW" : "JPEG", what, Double(p),
                                 m.reduce(0, +) / Double(m.count), m.max()!, q.reduce(0, +) / Double(q.count), q.max()!, t / Double(list.count) * 1000))
                }
            }
        }
    }
}
