import CoreGraphics
import Foundation

extension CGContext {
    /// A copy of a rectangle of this bitmap, `box` in its px from the top left; nil when it isn't all inside.
    ///
    /// Its rows are copied one by one. A context made over the rectangle's first px with this one's row length and then
    /// `makeImage` reads whole rows from there: past the end of the memory, for a rectangle at the bottom.
    public func part(_ box: CGRect, space: CGColorSpace? = nil) -> CGImage? {
        guard box.minX >= 0, box.minY >= 0, box.maxX <= CGFloat(width), box.maxY <= CGFloat(height), box.width >= 1, box.height >= 1, let data else { return nil }
        let w = Int(box.width), h = Int(box.height), px = bitsPerPixel / 8
        guard let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: bitsPerComponent, bytesPerRow: 0, space: space ?? colorSpace ?? LayerRaster.gray, bitmapInfo: bitmapInfo.rawValue),
              let to = out.data else { return nil }
        let from = data + Int(box.minY) * bytesPerRow + Int(box.minX) * px
        for y in 0..<h { memcpy(to + y * out.bytesPerRow, from + y * bytesPerRow, w * px) }
        return out.makeImage()
    }
}
