import CoreGraphics
import Foundation
import ImageIO

// Animated files from a frame animation: GIF (Save for Web), animated PNG and HEICS. The frames come
// in as whole pictures; the writers put in the file only what changes from one to the next (Optimize
// Animation: Bounding Box, Redundant Pixel Removal), and what shows is the same either way.

/// The frames of an animation as pictures, and how they play.
public struct WebAnimation: Sendable {
    public struct Timing: Equatable, Sendable {
        /// Seconds.
        public var delay: Double, disposal: FrameAnimation.Disposal
        public init(delay: Double, disposal: FrameAnimation.Disposal = .automatic) { self.delay = delay; self.disposal = disposal }
    }
    public var frames: [CGImage]
    public var timing: [Timing]
    /// 0 = Forever.
    public var loops: Int
    public var boundingBox = true, redundantPixels = true

    public init(frames: [CGImage], timing: [Timing], loops: Int, boundingBox: Bool = true, redundantPixels: Bool = true) {
        self.frames = frames; self.timing = timing; self.loops = loops; self.boundingBox = boundingBox; self.redundantPixels = redundantPixels
    }

    /// The most pixels all the frames together may have (4 bytes each).
    public static let mostPixels = 250_000_000

    /// Every frame of the document drawn, at `percent` % (Image Size), or nil when it isn't animated.
    public static func of(_ doc: PhotonDocument, renderer: DocumentRenderer, colorSpace: DocColorSpace, percent: Double = 100, resample: WebResample = .bicubic,
                          progress: (Int, Int) -> Bool = { _, _ in true }) throws -> WebAnimation? {
        guard let a = doc.animation, a.frames.count > 1 else { return nil }
        let px = Double(doc.canvas.width) * Double(doc.canvas.height) * pow(percent / 100, 2)
        guard px * Double(a.frames.count) <= Double(mostPixels) else { throw WebError.tooLarge(a.frames.count) }
        let frames = try a.frames.enumerated().map { i, f in
            guard progress(i, a.frames.count) else { throw CancellationError() }
            return try autoreleasepool {
                guard let cg = renderer.cgImage(renderer.render(doc.showing(frame: f.id), scale: 1), colorSpace: colorSpace) else { throw WebError.encode("animation") }
                return WebOptimize.scaled(cg, percent: percent, resample: resample)
            }
        }
        return WebAnimation(frames: frames, timing: a.frames.map { Timing(delay: $0.delay, disposal: $0.disposal) }, loops: a.loops, boundingBox: a.boundingBox, redundantPixels: a.redundantPixels)
    }

    /// The part of every frame in `r` (a slice).
    func cropped(to r: CGRect) -> WebAnimation? {
        let f = frames.compactMap { $0.cropping(to: r) }
        guard f.count == frames.count else { return nil }
        var o = self; o.frames = f; return o
    }

    /// Which frames a viewer sees: with Do Not Dispose a frame stays under the ones after it.
    func shown(_ over: (_ below: [UInt8], _ top: [UInt8]) -> [UInt8], _ rgba: [[UInt8]]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        for (i, f) in rgba.enumerated() { out.append(i > 0 && timing[i - 1].disposal == .doNotDispose ? over(out[i - 1], f) : f) }
        return out
    }
}

/// A frame as the file has it: the part of the canvas it covers.
struct WebFrameBox: Equatable { var x: Int, y: Int, w: Int, h: Int }

extension WebOptimize {
    /// Whether these settings write an animation when there is one: a GIF always, a PNG-24 with Animated.
    public static func animates(_ s: WebSettings) -> Bool { s.format == .gif || (s.format == .png24 && s.animated) }

    /// The animation as a GIF or an animated PNG.
    public static func encode(_ a: WebAnimation, _ settings: WebSettings, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!, gray: Bool = false) throws -> WebOutput {
        let s = settings.normalized
        guard let first = a.frames.first else { throw WebError.encode("animation") }
        guard a.frames.count > 1, animates(s) else { return try encode(first, s, space: space, gray: gray) }
        guard a.frames.allSatisfy({ $0.width == first.width && $0.height == first.height }) else { throw WebError.encode("animation") }
        return s.format == .gif ? gif(a, s, space: space, gray: gray) : png(a, s, space: space, gray: gray)
    }

    // MARK: What's in a file's frame

    /// The box of the pixels `test` is true for, or nil.
    static func box(_ w: Int, _ h: Int, _ test: (Int) -> Bool) -> WebFrameBox? {
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            let row = y * w
            guard let l = (0..<w).first(where: { test(row + $0) }) else { continue }
            var r = w - 1
            while !test(row + r) { r -= 1 }
            x0 = min(x0, l); x1 = max(x1, r); y0 = min(y0, y); y1 = y
        }
        return x1 < 0 ? nil : WebFrameBox(x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1)
    }

    // MARK: GIF

    private static func gif(_ a: WebAnimation, _ s: WebSettings, space: CGColorSpace, gray: Bool) -> WebOutput {
        let w = a.frames[0].width, h = a.frames[0].height, n = w * h
        let matteColor: RGB? = gray ? s.matte.map { GrayProfile.gamma22.color(GrayProfile.gamma22.numbers($0)) } : s.matte
        let matte = matteColor.map { (Int(($0.r * 255).rounded()), Int(($0.g * 255).rounded()), Int(($0.b * 255).rounded())) }
        let parts = a.frames.map { indexedPixels(rgba($0, space: space).bytes, w, h, s, matte: matte) }
        // one colour table for all of them, from evenly spread pixels when there are many
        let total = n * parts.count, step = max(1, total / 4_000_000)
        var rgb: [UInt8] = [], opaque: [Bool] = []
        rgb.reserveCapacity(total / step * 3); opaque.reserveCapacity(total / step)
        var k = 0
        for p in parts {
            while k < n { for c in 0..<3 { rgb.append(p.rgb[k * 3 + c]) }; opaque.append(p.opaque[k]); k += step }
            k -= n
        }
        let clear = parts.contains { $0.opaque.contains(false) }, needs = clear || a.redundantPixels
        let room = max(1, min(256, s.colors) - (needs ? 1 : 0))
        var table = WebPalette.build(WebPixels(width: opaque.count, height: 1, rgb: rgb, opaque: opaque), reduction: s.reduction, count: s.reduction == .grayscale ? s.colors : room)
        table = WebPalette.webSnap(table, percent: s.webSnap)
        if needs && table.count > 255 { table = Array(table.prefix(255)) }
        if table.isEmpty { table = [PaletteColor(255, 255, 255)] }
        let none = 256                                                       // a transparent pixel
        // what's seen in each frame
        var seen: [[Int]] = []
        for (i, p) in parts.enumerated() {
            let idx = lossy(WebPalette.map(p, table: table, dither: s.dither, amount: s.ditherAmount), p, table, s)
            var now = [Int](repeating: none, count: n)
            let under = i > 0 && a.timing[i - 1].disposal == .doNotDispose ? seen[i - 1] : nil
            for q in 0..<n { now[q] = p.opaque[q] ? Int(idx[q]) : under?[q] ?? none }
            seen.append(now)
        }
        // only the entries used, most used first
        var used = [Int](repeating: 0, count: table.count)
        for f in seen { for v in f where v != none { used[v] += 1 } }
        let keep = table.indices.filter { used[$0] > 0 }.sorted { used[$0] > used[$1] }
        var remap = [UInt8](repeating: 0, count: table.count)
        for (new, old) in keep.enumerated() { remap[old] = UInt8(new) }
        var final = keep.map { table[$0] }
        if final.isEmpty { final = [PaletteColor(255, 255, 255)] }
        let t = needs ? final.count : nil

        var frames: [WebEncoders.GIFFrame] = []
        var canvas = [Int](repeating: none, count: n)                       // what the viewer has before each frame
        for i in seen.indices {
            let now = seen[i], next = i + 1 < seen.count ? seen[i + 1] : nil
            let whole = WebFrameBox(x: 0, y: 0, w: w, h: h)
            // pixels that have to go before the next frame: it can only be drawn over
            let going = next.flatMap { nx in box(w, h) { now[$0] != none && nx[$0] == none } }
            var b = i == 0 || !a.boundingBox ? whole : box(w, h) { now[$0] != canvas[$0] } ?? WebFrameBox(x: 0, y: 0, w: 1, h: 1)
            let drop = a.timing[i].disposal == .dispose || (a.timing[i].disposal == .automatic && going != nil)
            if drop, a.boundingBox, i > 0 {                                    // Dispose clears the frame's own box, so it covers what has to go
                if a.timing[i].disposal == .dispose { b = whole } else if let g = going {
                    let x = min(b.x, g.x), y = min(b.y, g.y)
                    b = WebFrameBox(x: x, y: y, w: max(b.x + b.w, g.x + g.w) - x, h: max(b.y + b.h, g.y + g.h) - y)
                }
            }
            var px = [UInt8](repeating: 0, count: b.w * b.h)
            for y in 0..<b.h { for x in 0..<b.w {
                let q = (b.y + y) * w + b.x + x, v = now[q]
                px[y * b.w + x] = v == none || (a.redundantPixels && i > 0 && v == canvas[q]) ? UInt8(t ?? 0) : remap[v]
            } }
            frames.append(.init(x: b.x, y: b.y, width: b.w, height: b.h, indices: px, delay: Int((a.timing[i].delay * 100).rounded()), disposal: drop ? 2 : 1))
            canvas = now
            if drop { for y in b.y..<(b.y + b.h) { for x in b.x..<(b.x + b.w) { canvas[y * w + x] = none } } }
        }
        var plus = final
        if needs { plus.append(matte.map { PaletteColor(UInt8($0.0), UInt8($0.1), UInt8($0.2)) } ?? PaletteColor(255, 255, 255)) }
        let data = WebEncoders.gif(width: w, height: h, frames: frames, palette: plus, transparent: t, loops: a.loops, interlaced: s.interlaced)
        return WebOutput(data: data, settings: s, width: w, height: h, palette: final, hasTransparentIndex: needs, frames: a.frames.count)
    }

    // MARK: Animated PNG

    private static func png(_ a: WebAnimation, _ s: WebSettings, space: CGColorSpace, gray: Bool) -> WebOutput {
        let w = a.frames[0].width, h = a.frames[0].height
        var px = a.frames.map { rgba($0, space: space).bytes }
        if !s.transparency {
            let m = s.matte ?? RGB(1, 1, 1), fill = [m.r, m.g, m.b].map { Int(($0 * 255).rounded()) }
            for i in px.indices { for q in stride(from: 0, to: px[i].count, by: 4) where px[i][q + 3] < 255 {
                let al = Int(px[i][q + 3])
                for c in 0..<3 { px[i][q + c] = UInt8((Int(px[i][q + c]) * al + fill[c] * (255 - al) + 127) / 255) }
                px[i][q + 3] = 255
            } }
        }
        // colour under nothing can't be seen: made the same, so it counts as unchanged
        for i in px.indices { for q in stride(from: 0, to: px[i].count, by: 4) where px[i][q + 3] == 0 { px[i][q] = 0; px[i][q + 1] = 0; px[i][q + 2] = 0 } }
        let seen = a.shown(over, px)
        var frames: [WebEncoders.APNGFrame] = []
        for i in seen.indices {
            var b = WebFrameBox(x: 0, y: 0, w: w, h: h)
            if i > 0, a.boundingBox {
                b = seen[i].withUnsafeBufferPointer { now in seen[i - 1].withUnsafeBufferPointer { was in
                    box(w, h) { q in now[q * 4] != was[q * 4] || now[q * 4 + 1] != was[q * 4 + 1] || now[q * 4 + 2] != was[q * 4 + 2] || now[q * 4 + 3] != was[q * 4 + 3] }
                } } ?? WebFrameBox(x: 0, y: 0, w: 1, h: 1)
            }
            var part = [UInt8](); part.reserveCapacity(b.w * b.h * 4)
            for y in b.y..<(b.y + b.h) { part += seen[i][((y * w + b.x) * 4)..<((y * w + b.x + b.w) * 4)] }
            // each replaces its box, transparent pixels and all, so nothing has to be cleared first
            frames.append(.init(x: b.x, y: b.y, width: b.w, height: b.h, rgba: part, delay: a.timing[i].delay))
        }
        return WebOutput(data: WebEncoders.apng(width: w, height: h, frames: frames, loops: a.loops), settings: s, width: w, height: h, frames: a.frames.count)
    }

    /// Straight RGBA over straight RGBA.
    static func over(_ below: [UInt8], _ top: [UInt8]) -> [UInt8] {
        var o = top
        for q in stride(from: 0, to: top.count, by: 4) {
            let t = Int(top[q + 3])
            guard t < 255 else { continue }
            let u = Int(below[q + 3]) * (255 - t) / 255, al = t + u
            guard al > 0 else { continue }
            for c in 0..<3 { o[q + c] = UInt8((Int(top[q + c]) * t + Int(below[q + c]) * u + al / 2) / al) }
            o[q + 3] = UInt8(min(255, al))
        }
        return o
    }

    // MARK: HEICS

    /// The animation as an HEIC sequence, which macOS writes. Do Not Dispose is drawn into the frames.
    /// macOS doesn't keep Looping in it, and gives the last frame the time of the one before: when it
    /// should have another, the last goes in twice with half of it each.
    public static func heics(_ a: WebAnimation, quality: Double, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) throws -> Data {
        var a = a
        for i in a.timing.indices { a.timing[i].delay = max(0.02, a.timing[i].delay) }
        if let f = a.frames.last, let t = a.timing.last, a.timing.count > 1, a.timing[a.timing.count - 2].delay != t.delay {
            a.timing[a.timing.count - 1].delay = t.delay / 2
            a.frames.append(f); a.timing.append(.init(delay: t.delay / 2, disposal: t.disposal))
        }
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, "public.heics" as CFString, a.frames.count, nil) else { throw WebError.encode("HEICS") }
        var last: CGImage?
        for (i, f) in a.frames.enumerated() {
            var img = f
            if i > 0, a.timing[i - 1].disposal == .doNotDispose, let last,
               let c = CGContext(data: nil, width: f.width, height: f.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                let r = CGRect(x: 0, y: 0, width: f.width, height: f.height)
                c.draw(last, in: r); c.draw(f, in: r)
                img = c.makeImage() ?? f
            }
            last = img
            CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: quality,
                                                kCGImagePropertyHEICSDictionary: [kCGImagePropertyHEICSDelayTime: a.timing[i].delay]] as CFDictionary)
        }
        guard StackRoom.offWorkers({ CGImageDestinationFinalize(d) }) else { throw WebError.encode("HEICS") }
        return data as Data
    }

    /// One frame of an animated file as it shows.
    static func frame(_ data: Data, _ i: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(src, min(i, CGImageSourceGetCount(src) - 1), nil)
    }

    /// Every frame of an animated file as it shows, with its delay (the dialog's preview, checks).
    public static func decodeFrames(_ data: Data) -> [(image: CGImage, delay: Double)] {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        return (0..<CGImageSourceGetCount(src)).compactMap { i in
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { return nil }
            let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
            func seconds(_ d: CFString, _ k: CFString) -> Double? { ((p[d] as? [CFString: Any])?[k] as? NSNumber)?.doubleValue }
            let t = seconds(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime) ?? seconds(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime)
                ?? seconds(kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime) ?? 0
            return (img, t)
        }
    }
}

extension WebEncoders {
    struct GIFFrame { var x: Int, y: Int, width: Int, height: Int, indices: [UInt8], delay: Int, disposal: Int }

    /// An animated GIF89a with one colour table. Looping goes in the NETSCAPE2.0 block, whose number is
    /// how many times it plays again: none for Once, 0 for Forever.
    static func gif(width w: Int, height h: Int, frames: [GIFFrame], palette: [PaletteColor], transparent: Int?, loops: Int, interlaced: Bool) -> Data {
        var bits = 1
        while (1 << bits) < max(2, palette.count) { bits += 1 }
        var d = Data("GIF89a".utf8)
        func u16(_ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        u16(w); u16(h)
        d.append(0x80 | UInt8((bits - 1) << 4) | UInt8(bits - 1)); d.append(UInt8(transparent ?? 0)); d.append(0)
        for i in 0..<(1 << bits) { let c = i < palette.count ? palette[i] : PaletteColor(0, 0, 0); d.append(contentsOf: [c.r, c.g, c.b]) }
        if loops != 1 {
            d.append(contentsOf: [0x21, 0xFF, 0x0B]); d.append(contentsOf: Array("NETSCAPE2.0".utf8)); d.append(contentsOf: [0x03, 0x01])
            u16(loops == 0 ? 0 : loops - 1); d.append(0)
        }
        for f in frames {
            d.append(contentsOf: [0x21, 0xF9, 0x04, UInt8(f.disposal << 2) | (transparent == nil ? 0 : 1)])
            u16(min(f.delay, 65535)); d.append(UInt8(transparent ?? 0)); d.append(0)
            image(&d, x: f.x, y: f.y, width: f.width, height: f.height, indices: f.indices, bits: bits, interlaced: interlaced)
        }
        d.append(0x3B)
        return d
    }

    struct APNGFrame { var x: Int, y: Int, width: Int, height: Int, rgba: [UInt8], delay: Double }

    /// An animated PNG (true colour with alpha): the first frame is also what a viewer without
    /// animation shows. Every frame replaces its box and stays.
    static func apng(width w: Int, height h: Int, frames: [APNGFrame], loops: Int) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data(); ihdr.be32(w); ihdr.be32(h); ihdr.append(contentsOf: [8, 6, 0, 0, 0])
        chunk(&d, "IHDR", ihdr)
        var actl = Data(); actl.be32(frames.count); actl.be32(loops)
        chunk(&d, "acTL", actl)
        var seq = 0
        for (i, f) in frames.enumerated() {
            var c = Data(); c.be32(seq); seq += 1
            c.be32(f.width); c.be32(f.height); c.be32(f.x); c.be32(f.y)
            let ms = min(65535, Int((f.delay * 100).rounded()))
            c.append(contentsOf: [UInt8(ms >> 8), UInt8(ms & 0xFF), 0, 100, 0, 0])     // delay /100 s, dispose: none, blend: source
            chunk(&d, "fcTL", c)
            let z = zlib(scanlines(f.rgba, width: f.width, height: f.height, samples: 4))
            if i == 0 { chunk(&d, "IDAT", z) } else { var b = Data(); b.be32(seq); seq += 1; b.append(z); chunk(&d, "fdAT", b) }
        }
        chunk(&d, "IEND", Data())
        return d
    }

    private static func scanlines(_ raw: [UInt8], width w: Int, height h: Int, samples: Int) -> [UInt8] {
        let n = w * samples
        var out = [UInt8](), prev = [UInt8](repeating: 0, count: n)
        out.reserveCapacity((n + 1) * h)
        for y in 0..<h {
            let row = Array(raw[(y * n)..<(y * n + n)]), (f, filtered) = bestFilter(row, prev, bpp: samples)
            out.append(f); out += filtered
            prev = row
        }
        return out
    }
}
