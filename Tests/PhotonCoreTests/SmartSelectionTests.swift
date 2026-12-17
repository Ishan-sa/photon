import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

struct SmartSelectionTests {
    /// A `w × h` picture filled by `color(x, y)` (0…255 RGB, opaque).
    func picture(_ w: Int, _ h: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = color(x, y), i = (y * w + x) * 4
                px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2
            }
        }
        return RGBABitmap(width: w, height: h, pixels: px)
    }

    /// White with two red squares (10…29 and 60…79 across, 20…39 down) and one almost-red pixel.
    var twoSquares: RGBABitmap {
        picture(100, 60) { x, y in
            if (20..<40).contains(y), (10..<30).contains(x) || (60..<80).contains(x) { return (220, 20, 20) }
            if x == 30, y == 25 { return (230, 30, 25) }                  // touches the left square, within tolerance
            return (255, 255, 255)
        }
    }

    func rect(_ w: Int, _ h: Int, _ r: CGRect) -> SelectionBitmap {
        var s = SelectionBitmap(width: w, height: h)
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { s[x, y] = 1 } }
        return s
    }

    @Test func wandContiguousSelectsOnlyTheConnectedSquare() {
        let s = MagicWand.select(twoSquares, x: 15, y: 25, tolerance: 32, contiguous: true)
        #expect(s.bounds() == CGRect(x: 10, y: 20, width: 21, height: 20))  // the square plus the touching pixel
        #expect(s[65, 25] == 0)
        #expect(s[0, 0] == 0)
        #expect(s.selectedCount == 20 * 20 + 1)
    }

    @Test func wandGlobalSelectsEverySimilarPixel() {
        let s = MagicWand.select(twoSquares, x: 15, y: 25, tolerance: 32, contiguous: false)
        #expect(s[65, 25] == 1)
        #expect(s.selectedCount == 2 * 20 * 20 + 1)
        #expect(s.bounds() == CGRect(x: 10, y: 20, width: 70, height: 20))
    }

    @Test func wandToleranceDecidesWhatCounts() {
        let tight = MagicWand.select(twoSquares, x: 15, y: 25, tolerance: 5, contiguous: true)
        #expect(tight.selectedCount == 400)                               // the almost-red pixel is out
        let background = MagicWand.select(twoSquares, x: 0, y: 0, tolerance: 32, contiguous: true)
        #expect(background.selectedCount == 100 * 60 - 801)
    }

    @Test func expandGrowsBoundsByTheAmount() {
        let s = rect(200, 150, CGRect(x: 50, y: 40, width: 60, height: 30))
        let e = SelectionMorphology.expand(s, by: 10)
        #expect(e.bounds(threshold: 0.5) == CGRect(x: 40, y: 30, width: 80, height: 50))
        // round corners: the far corner of the grown box stays out
        #expect(e[40, 30] < 0.5)
        #expect(e[40, 55] == 1)
    }

    @Test func contractShrinksBoundsByTheAmount() {
        let s = rect(200, 150, CGRect(x: 50, y: 40, width: 60, height: 30))
        let c = SelectionMorphology.contract(s, by: 10)
        #expect(c.bounds(threshold: 0.5) == CGRect(x: 60, y: 50, width: 40, height: 10))
        // the canvas edge is not an edge of the selection
        let all = SelectionBitmap(width: 50, height: 40, fill: 1)
        #expect(SelectionMorphology.contract(all, by: 5) == all)
    }

    @Test func borderIsABandAlongTheEdge() {
        let s = rect(200, 150, CGRect(x: 50, y: 40, width: 60, height: 30))
        let b = SelectionMorphology.border(s, width: 10)
        #expect(b.bounds(threshold: 0.5) == CGRect(x: 45, y: 35, width: 70, height: 40))
        #expect(b[80, 55] == 0)                                             // the middle is gone
        #expect(b[50, 55] == 1)                                             // on the old edge
    }

    @Test func featherSoftensTheEdgeKeepingTheMiddle() {
        let s = rect(200, 150, CGRect(x: 50, y: 40, width: 80, height: 60))
        let f = SelectionMorphology.feather(s, radius: 5)
        #expect(f[90, 70] > 0.99)
        #expect(abs(f[50, 70] - 0.5) < 0.1)                                // half on the old edge
        #expect(f[42, 70] > 0.01 && f[42, 70] < 0.3)
        #expect(f[20, 70] < 0.001)
    }

    @Test func smoothRemovesSpecksAndKeepsTheBody() {
        var s = rect(100, 100, CGRect(x: 20, y: 20, width: 40, height: 40))
        s[80, 80] = 1                                                       // a stray pixel
        s[40, 40] = 0                                                       // a pinhole
        let m = SelectionMorphology.smooth(s, radius: 2)
        #expect(m[80, 80] == 0)
        #expect(m[40, 40] == 1)
        #expect(m[30, 30] == 1)
    }

    @Test func colorRangePicksTheSampledColour() {
        // red | green | blue thirds, with a lighter red strip in the red third
        let img = picture(90, 30) { x, _ in
            if x < 30 { return x < 5 ? (240, 90, 90) : (210, 30, 30) }
            return x < 60 ? (30, 180, 40) : (30, 40, 200)
        }
        let lab = LabImage(img)
        let red = LabImage.lab(RGB(210.0 / 255, 30.0 / 255, 30.0 / 255))
        let s = ColorRangeSelect.select(lab, mode: .sampled, add: [red], fuzziness: 40)
        #expect(s[15, 10] == 1)
        #expect(s[45, 10] == 0)
        #expect(s[75, 10] == 0)
        #expect(s[2, 10] > 0.2 && s[2, 10] < 0.6)                          // the lighter red is partly in
        // more fuzziness takes in the lighter red fully, never the other colours
        let wide = ColorRangeSelect.select(lab, mode: .sampled, add: [red], fuzziness: 120)
        #expect(wide[2, 10] == 1)
        #expect(wide[45, 10] == 0)
        // invert
        let inv = ColorRangeSelect.select(lab, mode: .sampled, add: [red], fuzziness: 40, invert: true)
        #expect(inv[15, 10] == 0 && inv[45, 10] == 1)
        // a subtract sample takes the lighter red back out
        let sub = ColorRangeSelect.select(lab, mode: .sampled, add: [red], subtract: [lab.at(2)], fuzziness: 40)
        #expect(sub[2, 10] == 0 && sub[15, 10] > 0.5)
    }

    @Test func colorRangePresetsFollowLuminance() {
        let img = picture(30, 10) { x, _ in x < 10 ? (20, 20, 20) : x < 20 ? (120, 120, 120) : (240, 240, 240) }
        let lab = LabImage(img)
        let hi = ColorRangeSelect.select(lab, mode: .highlights, add: [], fuzziness: 40)
        let mid = ColorRangeSelect.select(lab, mode: .midtones, add: [], fuzziness: 40)
        let sh = ColorRangeSelect.select(lab, mode: .shadows, add: [], fuzziness: 40)
        #expect(hi[25, 5] == 1 && hi[15, 5] == 0 && hi[5, 5] == 0)
        #expect(mid[15, 5] == 1 && mid[25, 5] == 0 && mid[5, 5] == 0)
        #expect(sh[5, 5] == 1 && sh[15, 5] == 0 && sh[25, 5] == 0)
        // skin: a typical skin tone in, a blue out
        let skin = LabImage(picture(2, 1) { x, _ in x == 0 ? (224, 172, 140) : (40, 80, 200) })
        let st = ColorRangeSelect.select(skin, mode: .skinTones, add: [], fuzziness: 40)
        #expect(st[0, 0] > 0.8 && st[1, 0] == 0)
    }

    @Test func quickSelectionGrowsToTheEdgeOfTheObject() {
        // a dark disc (radius 30, slightly noisy) on a light background with a soft gradient
        let img = picture(160, 120) { x, y in
            let dx = Double(x - 60), dy = Double(y - 60)
            if dx * dx + dy * dy < 900 { let n = UInt8((x * 7 + y * 13) % 9); return (40 + n, 50 + n, 70) }
            let g = UInt8(200 + x / 4)
            return (g, g, 230)
        }
        let q = QuickSelection(img)
        q.addDab(x: 60, y: 60, radius: 6)
        let s = q.finish()
        #expect(s[60, 60] == 1)
        #expect(s[60, 35] >= 0.99)                                          // near the disc's top edge
        #expect(s[60, 25] == 0)                                             // outside
        #expect(s[140, 100] == 0)
        let b = s.bounds(threshold: 0.5)!
        #expect(abs(b.minX - 30) <= 2 && abs(b.maxX - 90) <= 2)
        // a dab on the background selects the background around it (as far as its reach), not the disc
        q.reset()
        q.addDab(x: 110, y: 60, radius: 6)
        let bg = q.finish()
        #expect(bg[140, 60] == 1 && bg[100, 30] == 1)
        #expect(bg[60, 60] == 0 && bg[85, 60] == 0)
    }

    @Test func bitmapsRoundTripThroughCoreImageTopRowFirst() {
        // white in Core Image's upper half (y-up) is the bitmap's top rows
        let ci = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 20, width: 30, height: 20))
            .composited(over: CIImage(color: .black)).cropped(to: CGRect(x: 0, y: 0, width: 30, height: 40))
        let s = SelectionBitmap(ciImage: ci)
        #expect(s.width == 30 && s.height == 40)
        #expect(s[5, 5] == 1 && s[5, 35] == 0)
        let back = SelectionBitmap(ciImage: s.ciImage()!)
        #expect(back == s)
        // resizing keeps the halves
        let big = s.resized(width: 60, height: 80)
        #expect(big[10, 10] == 1 && big[10, 70] == 0)
    }
}
