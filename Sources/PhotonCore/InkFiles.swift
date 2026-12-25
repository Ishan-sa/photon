import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// CMYK in files other than PSD: a CMYK TIFF or JPEG opens with its inks as they are, and a CMYK
// document is written as a CMYK TIFF, JPEG or PDF with its profile.

public enum InkFiles {
    /// A CMYK picture file's inks and its profile (the working space when it has none); nil for any
    /// other file.
    static func read(_ url: URL) -> (bitmap: InkBitmap, profile: InkProfile, tagged: Bool, bits: Int, ppi: Double?)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return read(src)
    }

    static func read(_ src: CGImageSource) -> (bitmap: InkBitmap, profile: InkProfile, tagged: Bool, bits: Int, ppi: Double?)? {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        guard let cg = CGImageSourceCreateImageAtIndex(src, 0, nil), let cs = cg.colorSpace, cs.model == .cmyk else { return nil }
        let own = props?[kCGImagePropertyProfileName] != nil ? (cs.copyICCData() as Data?).flatMap(InkProfile.register) : nil
        let profile = own ?? .working
        let bits = cg.bitsPerComponent >= 16 ? 16 : 8
        guard let b = inks(cg, bits: bits).flatMap({ upright($0, (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, bits: bits) }) else { return nil }
        return (b, profile, own != nil, bits, (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue)
    }

    /// A CMYK image's numbers as they are.
    static func inks(_ cg: CGImage, bits: Int) -> InkBitmap? {
        let w = cg.width, h = cg.height
        guard let cs = cg.colorSpace, cs.model == .cmyk else { return nil }
        switch cg.alphaInfo {
        case .last, .premultipliedLast:
            // Core Graphics has no CMYK context with transparency: the bytes themselves (TIFF, 5 samples)
            let size = cg.bitsPerComponent / 8, row = cg.bytesPerRow
            guard size == 1 || size == 2, cg.bitsPerPixel == cg.bitsPerComponent * 5, cg.decode == nil, let d = cg.dataProvider?.data as Data?,
                  d.count >= row * (h - 1) + w * size * 5 else { return nil }
            let little = cg.bitmapInfo.contains(.byteOrder16Little), pre = cg.alphaInfo == .premultipliedLast
            return d.withUnsafeBytes { raw -> InkBitmap? in
                func sample(_ i: Int, _ c: Int) -> Int {
                    let o = (i / w) * row + ((i % w) * 5 + c) * size
                    if size == 1 { return Int(raw[o]) * 257 }
                    return little ? Int(raw[o]) | Int(raw[o + 1]) << 8 : Int(raw[o]) << 8 | Int(raw[o + 1])
                }
                return InkBitmap.make(w, h, bits: bits, ink: { i, c in
                    let v = sample(i, c)
                    guard pre else { return v }
                    let a = sample(i, 4)
                    return a == 0 ? 0 : min(65535, v * 65535 / a)
                }, alpha: { sample($0, 4) })
            }
        default:
            // drawn in its own space, which undoes a JPEG's inverted samples and changes nothing else
            var px = [UInt16](repeating: 0, count: w * h * 4)
            let ok = px.withUnsafeMutableBytes { b -> Bool in
                guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: cs,
                                        bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else { return false }
                c.setBlendMode(.copy); c.interpolationQuality = .none
                c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            return px.withUnsafeBufferPointer { p in InkBitmap.make(w, h, bits: bits, ink: { i, c in Int(p[i * 4 + c]) }) }
        }
    }

    /// File ▸ Open of a CMYK picture: a CMYK document whose Background is its pixels.
    static func document(_ url: URL, into package: DocumentPackage) throws -> PhotonDocument? {
        guard let f = read(url) else { return nil }
        let canvas = DocCanvas(width: f.bitmap.cmy.width, height: f.bitmap.cmy.height, ppi: f.ppi ?? 72, colorSpace: .cmyk(f.profile.id), bitDepth: f.bits)
        let id = try package.addAsset(ink: f.bitmap)
        var l = DocLayer(.paint(PaintContent(width: canvas.width, height: canvas.height, transform: .centred(in: canvas), bitmapAssetID: id)),
                         name: DocumentFactory.backgroundName)
        if f.bitmap.isOpaque { DocumentFactory.lockAsBackground(&l) } else { l.name = "Layer 0" }
        return PhotonDocument(canvas: canvas, layers: [l])
    }

    /// The flattened canvas in the document's inks: what TIFF, JPEG and PDF get. Without
    /// transparency (JPEG, PDF, or nothing transparent) it lies on white paper.
    static func flattened(_ doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat, bits: Int, alpha: Bool) -> CGImage? {
        guard let p = doc.canvas.colorSpace.ink, let b = renderer.ink(doc, scale: scale).wholePixels(doc.size, scale).bitmap(bits: bits) else { return nil }
        return b.file(p, bits: bits, alpha: alpha && !b.isOpaque)
    }

    /// The picture a file format gets of a CMYK document's render: its inks, in the formats that hold
    /// them. Nil for any other document or format.
    static func picture(_ doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat = 1, format: ExportOptions.Format) -> CGImage? {
        guard doc.canvas.isCMYK, format.holdsInk else { return nil }
        return flattened(doc, renderer: renderer, scale: scale, bits: 8, alpha: format == .tiff)
    }

    /// A one-page PDF of a picture, at `ppi`, in the picture's own colour space.
    public static func pdf(_ cg: CGImage, ppi: Double, jpegQuality: Int? = nil) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: Double(cg.width) * 72 / max(ppi, 1), height: Double(cg.height) * 72 / max(ppi, 1))
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let c = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextCreator: "Photon"] as CFDictionary) else { return Data() }
        c.beginPDFPage(nil)
        c.interpolationQuality = .none
        c.draw(cg, in: box)
        c.endPDFPage()
        c.closePDF()
        return out as Data
    }
}

extension InkBitmap {
    /// Nothing in it is transparent.
    public var isOpaque: Bool {
        switch cmy.alphaInfo { case .none, .noneSkipFirst, .noneSkipLast: return true; default: break }
        guard let v = Self.words(cmy) else { return false }
        return v.withUnsafeBufferPointer { p in
            var i = 3
            while i < p.count { if p[i] < 65535 { return false }; i &+= 4 }
            return true
        }
    }
}

extension ExportOptions.Format {
    /// What a document can be exported as: the photo formats, and PDF.
    public static let documentCases: [Self] = allCases + [.pdf]
    /// The ones that hold a CMYK document's inks.
    public var holdsInk: Bool { self == .jpeg || self == .tiff || self == .pdf }
}
