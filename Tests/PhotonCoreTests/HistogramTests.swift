import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat patch of linear-light colour.
private func flat(_ r: Double, _ g: Double, _ b: Double, w: CGFloat = 64, h: CGFloat = 48) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
}

/// An image of 8-bit sRGB values from a per-pixel closure.
private func image(_ w: Int, _ h: Int, _ f: @escaping (Int, Int) -> (UInt8, UInt8, UInt8)) -> CIImage {
    CIImage(cgImage: TestImages.cgImage(w, h, f))
}

private func total(_ a: [Float]) -> Float { a.reduce(0, +) }

@Test func blackFillsTheFirstBinAndClipsShadows() {
    let h = Histogram.compute(flat(0, 0, 0), context: TestImages.ctx)
    for ch in [h.red, h.green, h.blue, h.luminance] {
        #expect(ch.count == Histogram.bins)
        #expect(ch[0] == total(ch) && total(ch) == 64 * 48)
    }
    #expect(h.shadowClipping == 1 && h.crushedShadows == 1)
    #expect(h.highlightClipping == 0)
}

@Test func whiteFillsTheLastBinAndClipsHighlights() {
    let h = Histogram.compute(flat(1, 1, 1), context: TestImages.ctx)
    for ch in [h.red, h.green, h.blue, h.luminance] { #expect(ch[Histogram.bins - 1] == total(ch)) }
    #expect(h.highlightClipping == 1)
    #expect(h.shadowClipping == 0)
}

@Test func overexposedValuesCountAsWhite() {
    let h = Histogram.compute(flat(4, 2, 1.5), context: TestImages.ctx)
    #expect(h.red[Histogram.bins - 1] == total(h.red))
    #expect(h.highlightClipping == 1)
}

@Test func midGreyLandsInTheMiddleInDisplayValues() {
    // sRGB 128 is linear 0.2158: the histogram counts display values, so it sits mid-scale
    let h = Histogram.compute(image(40, 30) { _, _ in (128, 128, 128) }, context: TestImages.ctx)
    for ch in [h.red, h.green, h.blue, h.luminance] { #expect(ch[64] == total(ch) && total(ch) == 1200) }
    #expect(h.shadowClipping == 0 && h.highlightClipping == 0)
}

@Test func halfRedSplitsTheChannels() {
    // left half pure red, right half black
    let h = Histogram.compute(image(32, 16) { x, _ in x < 16 ? (255, 0, 0) : (0, 0, 0) }, context: TestImages.ctx)
    let n: Float = 32 * 16
    #expect(h.red[127] == n / 2 && h.red[0] == n / 2)
    #expect(h.green[0] == n && h.blue[0] == n)
    #expect(h.highlightClipping == 0.5)
    #expect(h.shadowClipping == 1)          // red pixels have green and blue at 0
    #expect(h.crushedShadows == 0.5)        // but only the black half is crushed
    // luma of pure red is 0.2126 of white
    let peak = h.luminance.enumerated().filter { $0.offset > 0 }.max { $0.element < $1.element }!
    #expect(peak.element == n / 2 && abs(peak.offset - 27) <= 1)
}

@Test func crushedShadowsMatchTheOverlayThreshold() {
    // display 6 is linear 0.0018 (overlay paints it blue), 7 is 0.0021 (left alone)
    let h = Histogram.compute(image(20, 10) { x, _ in x < 10 ? (6, 6, 6) : (7, 7, 7) }, context: TestImages.ctx)
    #expect(h.crushedShadows == 0.5 && h.shadowClipping == 0)
}

@Test func largeImagesAreShrunkBeforeCounting() {
    let h = Histogram.compute(flat(0.2, 0.2, 0.2, w: 2048, h: 1024), context: TestImages.ctx)
    #expect(total(h.red) == 512 * 256)
}

@Test func emptyImageGivesAnEmptyHistogram() {
    let h = Histogram.compute(CIImage.empty(), context: TestImages.ctx)
    #expect(total(h.luminance) == 0 && h.shadowClipping == 0 && h.highlightClipping == 0)
}

@Test func transparentPixelsDontCount() {
    let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 20))
    let grey = flat(0.5, 0.5, 0.5, w: 10, h: 20)
    let h = Histogram.compute(grey.composited(over: clear), context: TestImages.ctx)
    #expect(total(h.red) == 200)
    #expect(h.shadowClipping == 0)
}

// MARK: Clipping overlay

private func firstPixel(_ img: CIImage) -> (Float, Float, Float, Float) {
    let p = TestImages.pixels(img).p
    return (p[0], p[1], p[2], p[3])
}

@Test func overlayPaintsBlownHighlightsRed() {
    for c in [(1.0, 1.0, 1.0), (1.4, 0.3, 0.2), (0.1, 0.2, 1.0)] {
        let out = ClippingOverlay.apply(flat(c.0, c.1, c.2, w: 8, h: 8))
        let p = firstPixel(out)
        #expect(abs(p.0 - 1) < 0.01 && p.1 < 0.01 && p.2 < 0.01 && abs(p.3 - 1) < 0.01)
    }
}

@Test func overlayPaintsCrushedShadowsBlue() {
    for c in [(0.0, 0.0, 0.0), (0.001, 0.0015, 0.0), (-0.05, 0.0, 0.0)] {
        let p = firstPixel(ClippingOverlay.apply(flat(c.0, c.1, c.2, w: 8, h: 8)))
        #expect(p.0 < 0.01 && p.1 < 0.01 && abs(p.2 - 1) < 0.01)
    }
}

@Test func overlayLeavesEverythingElseAlone() {
    for c in [(0.5, 0.2, 0.1), (0.98, 0.98, 0.98), (0.004, 0.003, 0.003), (0.0, 0.0, 0.01)] {
        let src = flat(c.0, c.1, c.2, w: 8, h: 8)
        let a = firstPixel(src), b = firstPixel(ClippingOverlay.apply(src))
        #expect(abs(a.0 - b.0) < 1e-3 && abs(a.1 - b.1) < 1e-3 && abs(a.2 - b.2) < 1e-3)
    }
}

@Test func overlayKeepsTheExtent() {
    let src = flat(1, 1, 1, w: 30, h: 20).transformed(by: CGAffineTransform(translationX: 5, y: 7))
    #expect(ClippingOverlay.apply(src).extent == src.extent)
}
