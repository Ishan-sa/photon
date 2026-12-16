import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat patch whose gamma-2.2 value is (r, g, b).
private func patch(_ r: Double, _ g: Double, _ b: Double, size: CGFloat = 16) -> CIImage {
    CIImage(color: CIColor(red: pow(r, 2.2), green: pow(g, 2.2), blue: pow(b, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// Gamma-2.2 RGB of every pixel, top-left origin.
private func values(_ img: CIImage) -> [(Double, Double, Double)] {
    let px = TestImages.pixels(img)
    func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
    return (0..<(px.w * px.h)).map { i in (e(px.p[i * 4]), e(px.p[i * 4 + 1]), e(px.p[i * 4 + 2])) }
}

private func value(_ img: CIImage) -> (Double, Double, Double) { values(img)[0] }

/// A 32×32 image from a per-pixel closure of gamma-2.2 values.
private func image(_ f: (Int, Int) -> (Double, Double, Double)) -> CIImage {
    let cg = TestImages.cgImage(32, 32) { x, y in
        let (r, g, b) = f(x, y)
        func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return (q(r), q(g), q(b))
    }
    return CIImage(cgImage: cg)
}

/// Deterministic noise in −1…1.
private func noise(_ x: Int, _ y: Int, _ c: Int = 0) -> Double {
    var h = UInt64(x &* 73856093 ^ y &* 19349663 ^ c &* 83492791) &* 0x9E3779B97F4A7C15
    h ^= h >> 29
    return Double(h % 2001) / 1000 - 1
}

private func stddev(_ a: [Double]) -> Double {
    let m = a.reduce(0, +) / Double(a.count)
    return (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
}

@Test func hslMixerChangesOnlyTheChosenBand() {
    var p = HSLParams()
    p.saturation[ColorBand.red.rawValue] = -100
    let red = value(Detail.hsl(patch(0.8, 0.1, 0.1), p))
    #expect(abs(red.0 - red.1) < 0.05 && abs(red.1 - red.2) < 0.05)      // red went grey
    let blue = value(Detail.hsl(patch(0.1, 0.2, 0.8), p))
    #expect(abs(blue.0 - 0.1) < 0.01 && abs(blue.2 - 0.8) < 0.01)       // blue untouched
    let grey = value(Detail.hsl(patch(0.5, 0.5, 0.5), p))
    #expect(abs(grey.0 - 0.5) < 0.01)

    var h = HSLParams()
    h.hue[ColorBand.red.rawValue] = 100                                  // red towards orange
    let shifted = value(Detail.hsl(patch(0.8, 0.1, 0.1), h))
    #expect(shifted.1 > 0.25 && shifted.0 > 0.7)

    var l = HSLParams()
    l.luminance[ColorBand.blue.rawValue] = -100
    let darker = value(Detail.hsl(patch(0.1, 0.2, 0.8), l))
    #expect(darker.2 < 0.65)
    let p0 = patch(0.3, 0.6, 0.2)
    #expect(HSLParams().isDefault && Detail.hsl(p0, HSLParams()) === p0)
}

@Test func hslNeighbouringHuesBlendSmoothly() {
    // a hue sweep from red to yellow must stay monotonic in green after a red/orange change
    var p = HSLParams()
    p.saturation[ColorBand.orange.rawValue] = -60
    var last = -1.0
    for i in 0...12 {
        let g = 0.1 + 0.7 * Double(i) / 12
        let v = value(Detail.hsl(patch(0.8, g, 0.1), p))
        #expect(v.1 >= last - 0.02)
        last = v.1
    }
}

@Test func luminanceNoiseReductionSmoothsGrain() {
    let noisy = image { x, y in let n = 0.5 + 0.08 * noise(x, y); return (n, n, n) }
    var d = DetailParams()
    d.noiseLuminance = 100
    let before = values(noisy)[(8 * 32)..<(24 * 32)].map(\.0)
    let after = values(Detail.denoise(noisy, d, scale: 1))[(8 * 32)..<(24 * 32)].map(\.0)
    #expect(stddev(after) < stddev(before) * 0.6)
    d.noiseLuminance = 40
    let mild = values(Detail.denoise(noisy, d, scale: 1))[(8 * 32)..<(24 * 32)].map(\.0)
    #expect(stddev(mild) < stddev(before) * 0.95 && stddev(mild) > stddev(after))
    #expect(abs(after.reduce(0, +) / Double(after.count) - 0.5) < 0.03)   // brightness kept
}

@Test func luminanceNoiseReductionKeepsEdges() {
    let edge = image { x, _ in x < 16 ? (0.15, 0.15, 0.15) : (0.85, 0.85, 0.85) }
    var d = DetailParams()
    d.noiseLuminance = 60
    let v = values(Detail.denoise(edge, d, scale: 1))
    #expect(v[16 * 32 + 14].0 < 0.25 && v[16 * 32 + 17].0 > 0.75)
}

@Test func colorNoiseReductionRemovesBlotchesButKeepsBrightness() {
    let blotchy = image { x, y in (0.5 + 0.1 * noise(x, y, 1), 0.5 + 0.1 * noise(x, y, 2), 0.5 + 0.1 * noise(x, y, 3)) }
    var d = DetailParams()
    d.noiseColor = 100
    func chroma(_ v: [(Double, Double, Double)]) -> [Double] { v.map { $0.0 - $0.2 } }
    let before = values(blotchy), after = values(Detail.denoise(blotchy, d, scale: 1))
    let mid = (8 * 32)..<(24 * 32)
    #expect(stddev(Array(chroma(after)[mid])) < stddev(Array(chroma(before)[mid])) * 0.5)
    func luma(_ c: (Double, Double, Double)) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
    let i = 16 * 32 + 16
    #expect(abs(luma(after[i]) - luma(before[i])) < 0.03)
}

@Test func sharpeningAddsEdgeContrastAndDetailLimitsHalos() {
    let edge = image { x, _ in x < 16 ? (0.3, 0.3, 0.3) : (0.6, 0.6, 0.6) }
    var d = DetailParams()
    #expect(Detail.sharpen(edge, d, scale: 1) === edge)                    // amount 0 = untouched
    d.sharpenAmount = 100
    d.sharpenDetail = 100
    let strong = values(Detail.sharpen(edge, d, scale: 1))
    let row = 16 * 32
    #expect(strong[row + 15].0 < 0.27 && strong[row + 16].0 > 0.63)       // dark side darker, light side lighter
    #expect(abs(strong[row + 2].0 - 0.3) < 0.01)                          // flat areas unchanged
    d.sharpenDetail = 0
    let gentle = values(Detail.sharpen(edge, d, scale: 1))
    #expect(gentle[row + 16].0 - 0.6 < strong[row + 16].0 - 0.6)          // low Detail caps the halo
}

@Test func sharpenMaskingSparesFlatTexture() {
    // faint texture on the left, a strong edge on the right
    let img = image { x, y in
        let t = 0.5 + 0.02 * noise(x, y)
        return x < 20 ? (t, t, t) : (x < 26 ? (0.2, 0.2, 0.2) : (0.8, 0.8, 0.8))
    }
    var d = DetailParams()
    d.sharpenAmount = 120
    let plain = values(Detail.sharpen(img, d, scale: 1))
    d.sharpenMasking = 80
    let masked = values(Detail.sharpen(img, d, scale: 1))
    let src = values(img)
    let tex = Array((8 * 32)..<(24 * 32))
    func diff(_ a: [(Double, Double, Double)], _ i: Int) -> Double { abs(a[i].0 - src[i].0) }
    let texIdx: [Int] = tex.filter { i in i % 32 < 16 && i % 32 > 2 }
    let maskedSum: Double = texIdx.map { diff(masked, $0) }.reduce(0, +)
    let plainSum: Double = texIdx.map { diff(plain, $0) }.reduce(0, +)
    #expect(maskedSum < plainSum * 0.4)
    #expect(diff(masked, 16 * 32 + 25) > 0.02)                            // the real edge still sharpens
}

@Test func detailAndHSLRoundTripAndOldSidecarsLoad() throws {
    var e = EditSettings()
    e.hsl.hue[2] = 30; e.hsl.luminance[7] = -40
    e.detail.sharpenAmount = 60; e.detail.noiseColor = 25
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back == e)
    #expect(!e.isDefault)

    let old = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"version":1,"light":{"exposure":0.5}}"#.utf8))
    #expect(old.hsl.isDefault && old.detail.isDefault && old.detail.sharpenRadius == 1)
    let short = try JSONDecoder().decode(HSLParams.self, from: Data(#"{"hue":[10,20],"saturation":[500]}"#.utf8))
    #expect(short.hue.count == 8)
    #expect(short.hue[1] == 20)
    #expect(short.saturation[0] == 100)
    #expect(short.luminance == [Double](repeating: 0, count: 8))

    // paste carries HSL and Detail
    let pasted = e.pasting(onto: EditSettings())
    #expect(pasted.hsl == e.hsl && pasted.detail == e.detail)
}

@Test func colorNoiseReductionDoesNotBleedAcrossColourEdges() {
    // sky blue next to a brown branch: neither side may pick up the other's colour
    let edge = image { x, _ in x < 16 ? (0.45, 0.6, 0.85) : (0.45, 0.32, 0.2) }
    var d = DetailParams()
    d.noiseColor = 100
    let v = values(Detail.denoise(edge, d, scale: 1))
    let row = 16 * 32
    #expect(v[row + 14].2 - v[row + 14].0 > 0.33)      // still clearly blue right by the edge
    #expect(v[row + 17].0 - v[row + 17].2 > 0.2)       // still clearly brown
}
