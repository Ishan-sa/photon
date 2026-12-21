import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Save for Web's optimizer: GIF / PNG-8 colour tables, dithers, transparency and matte; PNG-24;
/// JPEG options; presets, annotations, per-slice settings. Files are decoded with ImageIO.
struct WebOptimizeTests {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Straight RGBA image from a pixel function.
    func rgba(_ w: Int, _ h: Int, _ f: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var b = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let p = f(x, y), i = (y * w + x) * 4
            let a = Int(p.3)
            b[i] = UInt8(Int(p.0) * a / 255); b[i + 1] = UInt8(Int(p.1) * a / 255); b[i + 2] = UInt8(Int(p.2) * a / 255); b[i + 3] = p.3
        } }
        let ctx = CGContext(data: &b, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    func decoded(_ d: Data) throws -> (w: Int, h: Int, p: [UInt8]) {
        let src = try #require(CGImageSourceCreateWithData(d as CFData, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let r = WebOptimize.rgba(img, space: srgb)
        return (r.width, r.height, r.bytes)
    }

    func props(_ d: Data) -> [CFString: Any] {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
    }

    /// Four flat quadrants: red, green, blue, white.
    var quads: CGImage {
        rgba(40, 30) { x, y in x < 20 ? (y < 15 ? (255, 0, 0, 255) : (0, 0, 255, 255)) : (y < 15 ? (0, 255, 0, 255) : (255, 255, 255, 255)) }
    }

    // MARK: GIF / PNG-8

    @Test func fewColoursAreKeptExactly() throws {
        for format in [WebFormat.gif, .png8] {
            var s = WebSettings(format: format); s.colors = 32
            let out = try WebOptimize.encode(quads, s)
            #expect(out.palette.count == 4)
            #expect(out.colorsUsed == 4)
            let d = try decoded(out.data)
            #expect(d.w == 40 && d.h == 30)
            #expect(Array(d.p[0..<4]) == [255, 0, 0, 255])
            let i = (29 * 40 + 39) * 4
            #expect(Array(d.p[i..<(i + 4)]) == [255, 255, 255, 255])
        }
    }

    @Test func lzwSurvivesTableResets() throws {
        // 200 distinct colours, scattered: many LZW codes, several clears
        var colours: [(UInt8, UInt8, UInt8)] = []
        for i in 0..<200 { colours.append((UInt8(i), UInt8((i * 37) % 256), UInt8((i * 91) % 256))) }
        let img = rgba(160, 120) { x, y in let c = colours[(x * 7 + y * 13 + (x * y) % 11) % 200]; return (c.0, c.1, c.2, 255) }
        var s = WebSettings(format: .gif); s.colors = 256; s.dither = .none
        for interlaced in [false, true] {
            s.interlaced = interlaced
            let out = try WebOptimize.encode(img, s)
            let d = try decoded(out.data)
            let src = WebOptimize.rgba(img, space: srgb).bytes
            #expect(d.p == src)
        }
    }

    @Test func colourCountLimitsTheTable() throws {
        let ramp = rgba(256, 16) { x, y in (UInt8(x), UInt8(255 - x), UInt8((x * 3) % 256), 255) }
        for r in [WebReduction.perceptual, .selective, .adaptive] {
            var s = WebSettings(format: .gif); s.reduction = r; s.colors = 16
            let out = try WebOptimize.encode(ramp, s)
            #expect(out.palette.count <= 16 && out.palette.count >= 8, "\(r) \(out.palette.count)")
            #expect(try decoded(out.data).w == 256)
        }
    }

    @Test func fixedPalettes() throws {
        let ramp = rgba(64, 8) { x, _ in (UInt8(x * 4), UInt8(x * 2), 200, 255) }
        var s = WebSettings(format: .gif); s.reduction = .restrictive; s.dither = .none
        let web = try WebOptimize.encode(ramp, s)
        #expect(web.palette.allSatisfy { [0, 51, 102, 153, 204, 255].contains($0.r) && [0, 51, 102, 153, 204, 255].contains($0.g) && [0, 51, 102, 153, 204, 255].contains($0.b) })
        s.reduction = .blackWhite
        #expect(try WebOptimize.encode(ramp, s).palette.allSatisfy { ($0.r == 0 || $0.r == 255) && $0.r == $0.g && $0.g == $0.b })
        s.reduction = .grayscale; s.colors = 8
        let g = try WebOptimize.encode(ramp, s)
        #expect(g.palette.allSatisfy { $0.r == $0.g && $0.g == $0.b } && g.palette.count <= 8)
        #expect(WebPalette.macOS.count == 256 && WebPalette.macOS.first == PaletteColor(255, 255, 255) && WebPalette.macOS.last == PaletteColor(0, 0, 0))
        #expect(WebPalette.windows.count == 228 && Set(WebPalette.windows.map(\.key)).count == 228)
    }

    @Test func dithersMixColours() throws {
        // a mid grey on a black-white table: no dither is one colour, diffusion / pattern / noise mix both
        let grey = rgba(32, 32) { _, _ in (128, 128, 128, 255) }
        var s = WebSettings(format: .png8); s.reduction = .blackWhite
        for (d, mixed) in [(WebDither.none, false), (.diffusion, true), (.pattern, true), (.noise, true)] {
            s.dither = d; s.ditherAmount = 100
            let p = try decoded(WebOptimize.encode(grey, s).data).p
            let whites = stride(from: 0, to: p.count, by: 4).filter { p[$0] == 255 }.count
            if mixed { #expect(whites > 200 && whites < 824, "\(d) \(whites)") } else { #expect(whites == 0 || whites == 1024, "\(d)") }
        }
        // the amount: 0 % diffusion is no dither
        s.dither = .diffusion; s.ditherAmount = 0
        let p = try decoded(WebOptimize.encode(grey, s).data).p
        #expect(Set(stride(from: 0, to: p.count, by: 4).map { p[$0] }).count == 1)
    }

    @Test func transparencyAndMatte() throws {
        // left half transparent, a 40 % red column, the rest opaque blue
        let img = rgba(20, 4) { x, _ in x < 10 ? (0, 0, 0, 0) : x == 10 ? (255, 0, 0, 102) : (0, 0, 255, 255) }
        var s = WebSettings(format: .gif)
        var out = try WebOptimize.encode(img, s)
        #expect(out.hasTransparentIndex)
        var d = try decoded(out.data)
        #expect(d.p[3] == 0)                                   // transparent kept
        #expect(d.p[10 * 4 + 3] == 0)                           // 40 % is under half: transparent
        #expect(Array(d.p[(15 * 4)..<(15 * 4 + 4)]) == [0, 0, 255, 255])
        // Transparency off: everything opaque, on the matte (white when None)
        s.transparency = false
        out = try WebOptimize.encode(img, s)
        d = try decoded(out.data)
        #expect(!out.hasTransparentIndex && d.p[3] == 255 && Array(d.p[0..<3]) == [255, 255, 255])
        s.matte = RGB(0, 0, 0)
        d = try decoded(WebOptimize.encode(img, s).data)
        #expect(Array(d.p[0..<3]) == [0, 0, 0])
        // PNG-8 transparency is a tRNS entry
        var p8 = WebSettings(format: .png8); p8.transparencyDither = .diffusion
        d = try decoded(WebOptimize.encode(img, p8).data)
        #expect(d.p[3] == 0 && d.p[15 * 4 + 3] == 255)
    }

    @Test func pngBitDepthsAndInterlace() throws {
        let two = rgba(13, 7) { x, y in (x + y) % 2 == 0 ? (0, 0, 0, 255) : (255, 255, 255, 255) }
        var s = WebSettings(format: .png8)
        for interlaced in [false, true] {
            s.interlaced = interlaced
            let out = try WebOptimize.encode(two, s)
            #expect(try decoded(out.data).p == WebOptimize.rgba(two, space: srgb).bytes)
            if interlaced { #expect((props(out.data)[kCGImagePropertyPNGDictionary] as? [CFString: Any])?[kCGImagePropertyPNGInterlaceType] as? Int == 1) }
        }
        // PNG-24 with alpha, interlaced
        let soft = rgba(9, 9) { x, y in (UInt8(x * 28), UInt8(y * 28), 100, UInt8(x * 31)) }
        var p24 = WebSettings(format: .png24); p24.interlaced = true
        let d = try decoded(WebOptimize.encode(soft, p24).data)
        let src = WebOptimize.rgba(soft, space: srgb).bytes
        #expect(zip(d.p, src).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        // Transparency off flattens onto the matte
        p24.transparency = false; p24.matte = RGB(1, 0, 0)
        let flat = try decoded(WebOptimize.encode(soft, p24).data)
        #expect(flat.p[3] == 255 && flat.p[0] == 255)
    }

    // MARK: PNG-24 / JPEG

    @Test func jpegOptions() throws {
        let photo = rgba(64, 64) { x, y in (UInt8((x * 4) % 256), UInt8((y * 4) % 256), UInt8((x * y) % 256), 255) }
        var s = WebSettings(format: .jpeg)
        s.quality = 10
        let low = try WebOptimize.encode(photo, s)
        s.quality = 100
        let max = try WebOptimize.encode(photo, s)
        #expect(low.bytes < max.bytes)
        let icc = Data("ICC_PROFILE".utf8)
        #expect(max.data.range(of: icc) == nil)                               // Embed Color Profile off
        s.embedProfile = true
        let tagged = try WebOptimize.encode(photo, s)
        #expect(tagged.data.range(of: icc) != nil)
        #expect(props(tagged.data)[kCGImagePropertyProfileName] as? String == "sRGB IEC61966-2.1")
        #expect(try decoded(tagged.data).w == 64)
        s.progressive = true
        let prog = try WebOptimize.encode(photo, s)
        #expect((props(prog.data)[kCGImagePropertyJFIFDictionary] as? [CFString: Any])?[kCGImagePropertyJFIFIsProgressive] as? Bool == true)
        // matte under transparency (white when None)
        let clear = rgba(8, 8) { _, _ in (0, 0, 0, 0) }
        #expect(try decoded(WebOptimize.encode(clear, WebSettings(format: .jpeg)).data).p[0] > 245)
    }

    // MARK: Settings

    @Test func presets() {
        #expect(WebSettings.presets.map(\.name) == ["GIF 128 Dithered", "GIF 128 No Dither", "GIF 32 Dithered", "GIF 32 No Dither",
                                                    "GIF 64 Dithered", "GIF 64 No Dither", "GIF Restrictive", "JPEG High", "JPEG Low",
                                                    "JPEG Medium", "PNG-24", "PNG-8 128 Dithered"])
        #expect(WebSettings.preset("JPEG High")?.quality == 60 && WebSettings.preset("jpeg low")?.quality == 10)
        let g = WebSettings.preset("GIF 64 Dithered")!
        #expect(g.format == .gif && g.colors == 64 && g.dither == .diffusion && g.ditherAmount == 88 && g.reduction == .selective)
        var s = g
        #expect(s.presetName == "GIF 64 Dithered")
        s.quality = 12          // not a GIF setting: still the preset
        #expect(s.presetName == "GIF 64 Dithered")
        s.colors = 65
        #expect(s.presetName == "[Unnamed]")
        #expect(WebSettings.qualityName(62) == "High" && WebSettings.qualityName(90) == "Very High")
        #expect(g.annotation(colorsUsed: 40) == ["88% dither", "Selective palette", "40 colors"])
        #expect(WebSettings.preset("JPEG Medium")!.annotation(colorsUsed: nil) == ["30 quality"])
        #expect(WebFormat.parse("png-8") == .png8 && WebReduction.parse("Black - White") == .blackWhite && WebDither.parse("No Dither") == WebDither.none)
    }

    @Test func annotations() {
        #expect(WebSize.label(900) == "900 bytes")
        #expect(WebSize.label(46_285) == "45.2K")
        #expect(WebSize.label(2_400_000) == "2.29M")
        #expect(WebSpeed.standard.short == "56.6 Kbps")
        #expect(WebSpeed.standard.annotation(10_240) == "2 sec @ 56.6 Kbps")
        #expect(WebSpeed.standard.annotation(10) == "1 sec @ 56.6 Kbps")
        #expect(WebSpeed.named("2 Mbps")?.seconds(1_000_000) == 4)
        #expect(WebSpeed.standard.annotation(1_000_000).hasPrefix("2 min 22 sec"))
    }

    // MARK: Slices

    @Test func perSliceSettingsAndScale() throws {
        var doc = PhotonDocument(canvas: DocCanvas(width: 40, height: 30))
        var a = DocSlice(rect: CGRect(x: 0, y: 0, width: 20, height: 15), name: "logo")
        a.web = WebSettings.preset("PNG-8 128 Dithered")
        var hidden = DocSlice(rect: CGRect(x: 20, y: 15, width: 20, height: 15)); hidden.kind = .noImage
        doc.slices = [a, hidden]
        let all = SliceOps.numbered(doc)
        let files = try WebExport.optimize(all, of: quads, doc: doc, documentName: "Doc", base: WebSettings.preset("JPEG High")!)
        #expect(files.count == all.count - 1)                                  // No Image left out
        #expect(files.first { $0.name == "logo" }?.fileName == "logo.png")
        #expect(files.filter { $0.output.settings.format == .jpeg }.count == all.count - 2)
        let half = try WebExport.optimize(all, of: quads, doc: doc, documentName: "Doc", base: WebSettings(format: .png24), percent: 50)
        #expect(half.first { $0.name == "logo" }.map { ($0.output.width, $0.output.height) } ?? (0, 0) == (10, 8))
        let urls = try WebExport.write(files, to: TestImages.dir().appendingPathComponent("web-slices"))
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        // the settings ride along in .photon
        let data = try JSONEncoder().encode(doc)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: data)
        #expect(back.slices.first?.web == a.web)
        #expect(back.slices.last?.web == nil)
    }
}
