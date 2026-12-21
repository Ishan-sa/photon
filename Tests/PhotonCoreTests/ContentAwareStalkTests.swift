import Foundation
import Testing
@testable import PhotonCore

/// The stalks Content-Aware Fill leaves out of its sources at the finer levels (`CAPatchMatch.stalks`).
/// (On a photo: a car removed from a forest road no longer comes back with stalks in the road.)
struct ContentAwareStalkTests {
    /// A 300×240 light, finely grained "road"; `stalk` draws a dark upright 3 px wide, 60 px tall
    /// at the given column (rows 150…210).
    static func road(stalks: [Int], color: Float = 0.25, width: Int = 3) -> CAImage {
        let w = 300, h = 240
        var img = CAImage(width: w, height: h)
        var rng = SplitMix(seed: 7)
        for i in 0..<(w * h) {
            let v: Float = 0.62 + Float(rng.int(1000)) / 1000 * 0.03
            img.rgb[i * 3] = v; img.rgb[i * 3 + 1] = v; img.rgb[i * 3 + 2] = v * 0.97
        }
        for x0 in stalks { for y in 150..<210 { for x in x0..<(x0 + width) {
            let i = y * w + x
            img.rgb[i * 3] = color; img.rgb[i * 3 + 1] = color * 1.2; img.rgb[i * 3 + 2] = color * 0.8
        } } }
        return img
    }

    static func hole(_ w: Int, _ h: Int) -> [Bool] {
        (0..<(w * h)).map { i in let x = i % w, y = i / w; return x >= 110 && x < 190 && y >= 90 && y < 200 }
    }

    static func found(_ img: CAImage) -> [Bool] {
        let px = CAPatchMatch.Buf<CAPatchMatch.Px>(img.count, .zero)
        for i in 0..<img.count { px[i] = CAPatchMatch.Px(img.rgb[i * 3], img.rgb[i * 3 + 1], img.rgb[i * 3 + 2], 0) }
        return CAPatchMatch.stalks(px, hole: hole(img.width, img.height), w: img.width, h: img.height)
    }

    @Test func loneDarkUprightsAreFoundAndPatternsAndLightOnesAreNot() {
        let st = Self.found(Self.road(stalks: [40, 250]))
        #expect(st[180 * 300 + 41] && st[180 * 300 + 251], "two lone stalks")
        #expect(!st[180 * 300 + 150] && !st[120 * 300 + 41], "nothing else")
        // a row of them every 12 px is a pattern (a fence, brick joints)
        let fence = Self.found(Self.road(stalks: Array(stride(from: 6, to: 294, by: 12))))
        #expect(!fence.contains(true), "a pattern isn't stalks")
        // light uprights (reflections, highlights) aren't
        #expect(!Self.found(Self.road(stalks: [40, 250], color: 0.95)).contains(true))
        // nor short marks
        var short = Self.road(stalks: [])
        for y in 180..<186 { for x in 40..<43 { for c in 0..<3 { short.rgb[(y * 300 + x) * 3 + c] = 0.2 } } }
        #expect(!Self.found(short).contains(true))
    }
}
