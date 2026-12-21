// A 12288 × 8192 (100 MP) photo for docs/performance.md, from any photo, scaled up with fine grain:
// `swiftc -O make-100mp.swift -o make-100mp && ./make-100mp <photo> <dir>` writes a 16-bit TIFF and a JPEG.
import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
let src = CIImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!
let W: CGFloat = 12288, H: CGFloat = 8192
let s = max(W / src.extent.width, H / src.extent.height)
var img = src.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
img = img.cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
// fine grain so the file has real detail at 100%
let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: img.extent)
    .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.04, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.04, y: 0, z: 0, w: 0),
                                                   "inputBVector": CIVector(x: 0.04, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: -0.02, y: -0.02, z: -0.02, w: 0)])
img = noise.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: img.extent)
let ctx = CIContext(options: [.workingFormat: CIFormat.RGBAh])
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA16, colorSpace: cs)!
func write(_ url: URL, _ type: UTType, _ props: [CFString: Any], _ image: CGImage) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, props as CFDictionary)
    CGImageDestinationFinalize(d)
}
// 16-bit RGB TIFF (no alpha), LZW off: plain 16-bit
let rgb16 = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 16, bytesPerRow: 0, space: cs,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)!
rgb16.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
write(out.appendingPathComponent("big100mp-16bit.tif"), .tiff, [:], rgb16.makeImage()!)
write(out.appendingPathComponent("big100mp.jpg"), .jpeg, [kCGImageDestinationLossyCompressionQuality: 0.9], cg)
print("ok")
