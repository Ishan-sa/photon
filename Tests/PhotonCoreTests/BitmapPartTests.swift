import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// A rectangle cut out of a bitmap that's being painted on.
@Suite struct BitmapPartTests {
    /// A bitmap whose memory ends where the page does, with one nobody may read behind it.
    private func atTheEdge(_ w: Int, _ h: Int, bytes: Int, space: CGColorSpace, info: UInt32, _ body: (CGContext) throws -> Void) throws {
        let page = Int(getpagesize()), n = w * h * bytes, pages = (n + page - 1) / page
        let base = try #require(mmap(nil, (pages + 1) * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0))
        try #require(base != MAP_FAILED)
        defer { munmap(base, (pages + 1) * page) }
        try #require(mprotect(base + pages * page, page, PROT_NONE) == 0)
        let data = base + (pages * page - n)
        for i in 0..<n { data.storeBytes(of: UInt8(truncatingIfNeeded: i / bytes % w + i / bytes / w * 3), toByteOffset: i, as: UInt8.self) }
        try body(try #require(CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * bytes, space: space, bitmapInfo: info)))
    }

    /// The part at the bottom right used to be read past the end of the bitmap: now and then a crash while painting there.
    @Test func thePartAtTheBottomIsReadNoFurther() throws {
        for (bytes, space, info) in [(1, LayerRaster.gray, CGImageAlphaInfo.none.rawValue), (4, CGColorSpace(name: CGColorSpace.sRGB)!, CGImageAlphaInfo.noneSkipLast.rawValue)] {
            try atTheEdge(512, 256, bytes: bytes, space: space, info: info) { c in
                for box in [CGRect(x: 300, y: 200, width: 212, height: 56), CGRect(x: 511, y: 255, width: 1, height: 1), CGRect(x: 0, y: 0, width: 512, height: 256), CGRect(x: 7, y: 3, width: 33, height: 20)] {
                    let part = try #require(c.part(box)), d = try #require(part.dataProvider?.data as Data?)
                    #expect(part.width == Int(box.width) && part.height == Int(box.height))
                    var same = true
                    for y in 0..<part.height { for x in 0..<part.width where d[y * part.bytesPerRow + x * bytes] != UInt8(truncatingIfNeeded: x + Int(box.minX) + (y + Int(box.minY)) * 3) { same = false } }
                    #expect(same, "\(bytes) bytes, \(box)")
                }
                #expect(c.part(CGRect(x: 500, y: 0, width: 13, height: 4)) == nil && c.part(CGRect(x: 0, y: 250, width: 4, height: 7)) == nil && c.part(CGRect(x: -1, y: 0, width: 4, height: 4)) == nil)
            }
        }
    }
}
