// Synthetic photos for docs/performance.md: `swiftc -O make-library.swift -o make-library && ./make-library <dir> 5000 1200 800`
// (varied shapes and colours, EXIF capture dates over 2018–2026, cameras, XMP ratings and labels).
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// usage: gen <outdir> <count> <width> <height>
let args = CommandLine.arguments
let out = URL(fileURLWithPath: args[1])
let count = Int(args[2])!, W = Int(args[3])!, H = Int(args[4])!
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let cameras = [("SONY", "ILCE-7M4"), ("Canon", "EOS R5"), ("NIKON CORPORATION", "NIKON Z 6_2"), ("FUJIFILM", "X-T5"), ("Apple", "iPhone 15 Pro")]
let words = ["beach", "city", "forest", "portrait", "wedding", "street", "mountain", "night", "food", "family"]
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }

DispatchQueue.concurrentPerform(iterations: count) { i in
    var r = RNG(s: UInt64(i &* 2654435761 &+ 12345))
    func f() -> CGFloat { CGFloat(Double(r.next() % 10000) / 10000) }
    let landscape = i % 7 != 0
    let w = landscape ? W : H, h = landscape ? H : W
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let g = CGGradient(colorsSpace: srgb, colors: [CGColor(red: f(), green: f(), blue: f(), alpha: 1),
                                                    CGColor(red: f(), green: f(), blue: f(), alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    for _ in 0..<(6 + Int(r.next() % 20)) {
        ctx.setFillColor(CGColor(red: f(), green: f(), blue: f(), alpha: 0.3 + f() * 0.7))
        let rect = CGRect(x: f() * CGFloat(w), y: f() * CGFloat(h), width: f() * CGFloat(w) / 2, height: f() * CGFloat(h) / 2)
        if r.next() % 2 == 0 { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
    }
    // a little texture so files aren't trivially small
    for _ in 0..<400 {
        ctx.setFillColor(CGColor(gray: f(), alpha: 0.25))
        ctx.fill(CGRect(x: f() * CGFloat(w), y: f() * CGFloat(h), width: 2 + f() * 6, height: 2 + f() * 6))
    }
    let img = ctx.makeImage()!
    let name = String(format: "IMG_%05d.jpg", i + 1)
    let url = out.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    // capture dates spread over 2018–2026, not in file-name order
    let t = Date(timeIntervalSince1970: 1_514_764_800 + Double(r.next() % 283_000_000))
    let df = DateFormatter(); df.dateFormat = "yyyy:MM:dd HH:mm:ss"; df.timeZone = TimeZone(identifier: "UTC")
    let cam = cameras[Int(r.next() % UInt64(cameras.count))]
    let meta = CGImageMetadataCreateMutable()
    let rating = Int(r.next() % 6)
    if rating > 0 { CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, "\(rating)" as CFString) }
    if r.next() % 5 == 0 { CGImageMetadataSetValueWithPath(meta, nil, "xmp:Label" as CFString, ["Red", "Yellow", "Green", "Blue", "Purple"][Int(r.next() % 5)] as CFString) }
    let props: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: 0.8,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: df.string(from: t),
                                         kCGImagePropertyExifISOSpeedRatings: [100 * (1 + Int(r.next() % 64))],
                                         kCGImagePropertyExifFNumber: 1.4 + Double(r.next() % 100) / 10,
                                         kCGImagePropertyExifUserComment: words[Int(r.next() % UInt64(words.count))]],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: cam.0, kCGImagePropertyTIFFModel: cam.1,
                                         kCGImagePropertyTIFFDateTime: df.string(from: t)],
    ]
    CGImageDestinationAddImageAndMetadata(dest, img, meta, props as CFDictionary)
    CGImageDestinationFinalize(dest)
}
print("wrote", count)
