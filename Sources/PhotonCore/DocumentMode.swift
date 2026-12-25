import CoreGraphics
import Foundation

// Image ▸ Mode ▸ 8, 16 and 32 Bits/Channel (Grayscale and RGB Color: DocumentGrayscale.swift).
// To 32 bits and back: Float32/FloatDocument.swift.
//
// - 8 → 16: the document's depth becomes 16. Pixels already stored keep their values (Photoshop
//   converts each 8-bit value to its 16-bit equal, which adds nothing), and everything made from
//   now on (merges, strokes, filters on pixels) is worked and stored at 16 bits.
// - 16 → 8: every 16-bit bitmap a pixel layer holds (its pixels, its Blur/Smudge/History Brush
//   stroke sources) is rewritten at 8 bits in the document's profile with dither, as Photoshop
//   does by default (Color Settings ▸ Conversion Options ▸ Use Dither), so smooth gradients don't
//   band. Image layers (smart objects) keep their own files, as Photoshop's smart objects keep
//   their own depth.

public enum DocumentMode {
    /// Converts the document to `bits` per channel (8, 16 or 32). Down from 32, each layer ends at white: `tone` is the way that keeps
    /// what is brighter. `dither` (default on, Photoshop's
    /// default) adds noise below one 8-bit step when going down to 8 bits.
    public static func setBitDepth(_ doc: inout PhotonDocument, to bits: Int, dither: Bool = true, package: DocumentPackage) throws {
        let b = DocCanvas.validDepth(bits)
        guard b != doc.canvas.bitDepth else { return }
        if let s = doc.canvas.special { throw SpecialModeError.option("\(s.kind.command) documents have 8 bits a channel in Photon.") }
        if b == 32 { try toFloat(&doc) }
        let wasFloat = doc.canvas.isFloat
        if b < doc.canvas.bitDepth {
            let format = DocPixelFormat(space: doc.canvas.colorSpace, bits: b)
            var done: [String: String] = [:]
            func rewrite(_ id: String) throws -> String {
                if let hit = done[id] { return hit }
                if let b = package.inkBitmap(id) {
                    guard b.cmy.bitsPerComponent > 8, let eight = b.eightBit(dither: dither) else { done[id] = id; return id }
                    let new = try package.addAsset(ink: eight)
                    done[id] = new
                    return new
                }
                if wasFloat, let cg = package.bitmap(id) {
                    guard let less = DocumentColorProfile.convertedBitmap(DocumentPixels.light(cg), format, dither: dither, gray: format.space.isGray) else { return id }
                    let new = try package.addAsset(image: less, format: format)
                    done[id] = new
                    return new
                }
                guard let cg = package.bitmap(id), cg.bitsPerComponent > 8,
                      let eight = DocumentPixels.eightBit(cg, space: format.space, dither: dither) else { done[id] = id; return id }
                let new = try package.addAsset(image: eight, format: format)
                done[id] = new
                return new
            }
            // colours brighter than white end there too
            let colour: (RGB) -> RGB = { DocumentPixels.compositorColor(DocumentPixels.documentNumbers($0, in: format.space), from: format.space) }
            func fix(_ l: inout DocLayer) throws {
                try l.generative?.rewriteAssets(rewrite)
                if wasFloat {
                    if !l.styles.isEmpty { l.styles = try DocumentColorProfile.recolour(l.styles, colour) }
                    switch l.content {
                    case .fill, .text, .shape: l.content = try DocumentColorProfile.recolour(l.content, colour)
                    case .paint(var p): p.items = try DocumentColorProfile.recolour(p.items, colour); l.content = .paint(p)
                    default: break
                    }
                }
                switch l.content {
                case .paint(var p):
                    if let a = p.bitmapAssetID { p.bitmapAssetID = try rewrite(a) }
                    for k in p.items.indices {
                        if let a = p.items[k].sourceAssetID { p.items[k].sourceAssetID = try rewrite(a) }
                    }
                    l.content = .paint(p)
                case .text(var t) where t.psd != nil:
                    try t.changingPSDPixels(rewrite) { _ in }
                    l.content = .text(t)
                case .shape(var s) where s.psd != nil:
                    try s.changingPSDPixels(rewrite) { _ in }
                    l.content = .shape(s)
                case .group(var g):
                    for k in g.children.indices { try fix(&g.children[k]) }
                    l.content = .group(g)
                default:
                    break
                }
            }
            for k in doc.layers.indices { try fix(&doc.layers[k]) }
        }
        doc.canvas.bitDepth = b
        if wasFloat { doc.canvas.floatPreview = nil }
        package.deepMasks = doc.canvas.deepMasks
    }
}

extension DocumentPixels {
    /// A 16-bit bitmap as 8 bits in `space` (premultiplied). With `dither`, each value is rounded
    /// up or down at a threshold that varies from pixel to pixel (a fixed pattern, so the result
    /// doesn't change between runs), instead of always to the nearest step.
    /// `gray`: the picture is grey, so its channels dither as one and it stays grey.
    public static func eightBit(_ image: CGImage, space: DocColorSpace, dither: Bool, gray: Bool = false) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let wide = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: 0, space: space.cgSpace,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
              let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space.cgSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let src = wide.data, let dst = out.data else { return nil }
        wide.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sr = wide.bytesPerRow, dr = out.bytesPerRow, gray = gray || space.isGray
        for y in 0..<h {
            let s = (src + y * sr).assumingMemoryBound(to: UInt16.self), d = (dst + y * dr).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w {
                let a = Int((Double(s[x * 4 + 3]) / 257).rounded())
                d[x * 4 + 3] = UInt8(a)
                for c in 0..<3 {
                    let v = Double(s[x * 4 + (gray ? 0 : c)]) / 257
                    let t = dither ? threshold(x, y, gray ? 0 : c) : 0.5
                    d[x * 4 + c] = UInt8(min(Double(a), max(0, (v + t - 0.5).rounded())))
                }
            }
        }
        return out.makeImage()
    }

    /// 0…1, evenly spread, fixed per pixel and channel.
    @inline(__always) static func threshold(_ x: Int, _ y: Int, _ c: Int) -> Double {
        var k = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663 ^ (c + 1) &* 83_492_791)
        k ^= k >> 16; k = k &* 0x7feb_352d; k ^= k >> 15; k = k &* 0x846c_a68b; k ^= k >> 16
        return Double(k) / Double(UInt32.max)
    }
}
