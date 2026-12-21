import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// A w×h image from a per-pixel closure of gamma-2.2 RGB values (top-left origin).
private func image(_ w: Int, _ h: Int, _ f: (Int, Int) -> (Double, Double, Double)) -> CIImage {
    let cg = TestImages.cgImage(w, h) { x, y in
        let (r, g, b) = f(x, y)
        func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return (q(r), q(g), q(b))
    }
    return CIImage(cgImage: cg)
}

/// Gamma-2.2 RGB pixels, top-left origin.
private struct Pixels {
    let w: Int, h: Int
    let p: [Float]
    init(_ img: CIImage) {
        let px = TestImages.pixels(img)
        w = px.w; h = px.h; p = px.p
    }
    func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let i = (y * w + x) * 4
        func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
        return (e(p[i]), e(p[i + 1]), e(p[i + 2]))
    }
    func luma(_ x: Int, _ y: Int) -> Double {
        let c = rgb(x, y)
        return 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
    }
    /// Brightness of every pixel in a region.
    func lumas(_ xs: Range<Int>, _ ys: Range<Int>) -> [Double] {
        ys.flatMap { y in xs.map { x in luma(x, y) } }
    }
    /// Mean of max−min over RGB in a region (a simple colourfulness measure).
    func chroma(_ xs: Range<Int>, _ ys: Range<Int>) -> Double {
        let v = ys.flatMap { y in xs.map { x -> Double in
            let c = rgb(x, y)
            return max(c.0, c.1, c.2) - min(c.0, c.1, c.2)
        } }
        return mean(v)
    }
}

private func mean(_ a: [Double]) -> Double { a.reduce(0, +) / Double(a.count) }
private func stddev(_ a: [Double]) -> Double {
    let m = mean(a)
    return (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
}

private func light(texture: Double = 0, clarity: Double = 0, dehaze: Double = 0) -> LightParams {
    var l = LightParams()
    l.texture = texture; l.clarity = clarity; l.dehaze = dehaze
    return l
}

@Test func presenceAtZeroIsIdentity() {
    let img = image(64, 64) { x, y in (Double(x) / 64, Double(y) / 64, 0.5) }
    #expect(Presence.dehaze(img, LightParams()) === img)
    #expect(Presence.localContrast(img, LightParams()) === img)
    // other Basic sliders don't trigger presence work
    var l = LightParams(); l.exposure = 1; l.contrast = 30
    #expect(Presence.dehaze(img, l) === img)
    #expect(Presence.localContrast(img, l) === img)
}

/// 512×512: left half a mid-grey checker (16 px squares, 0.4 / 0.6), top right flat 0.5,
/// bottom right a black block and a white block.
private let clarityScene = image(512, 512) { x, y in
    let v: Double
    if x < 256 { v = ((x / 16 + y / 16) % 2 == 0) ? 0.4 : 0.6 }
    else if y < 256 { v = 0.5 }
    else { v = x < 384 ? 0 : 1 }
    return (v, v, v)
}

@Test func clarityRaisesMidtoneLocalContrastAndKeepsExtremes() {
    let before = Pixels(clarityScene)
    let up = Pixels(Presence.localContrast(clarityScene, light(clarity: 60)))
    let down = Pixels(Presence.localContrast(clarityScene, light(clarity: -60)))
    let pattern = (64..<192, 64..<192)
    let s0 = stddev(before.lumas(pattern.0, pattern.1))
    let sUp = stddev(up.lumas(pattern.0, pattern.1))
    let sDown = stddev(down.lumas(pattern.0, pattern.1))
    #expect(sUp > s0 * 1.15)
    #expect(sDown < s0 * 0.85)
    // the pattern's average brightness barely moves
    #expect(abs(mean(up.lumas(pattern.0, pattern.1)) - mean(before.lumas(pattern.0, pattern.1))) < 0.02)

    // flat areas stay flat; black and white don't crush or blow
    let flat = up.lumas(320..<448, 64..<192)
    #expect(abs(mean(flat) - 0.5) < 0.01 && stddev(flat) < 0.005)
    for img in [up, down] {
        #expect(mean(img.lumas(290..<350, 350..<480)) < 0.02)
        #expect(mean(img.lumas(418..<480, 350..<480)) > 0.98)
    }
}

@Test func clarityDoesNotHaloStrongEdges() {
    // a hard step between dark and light: the light side next to the edge must not
    // brighten much (no glowing rim)
    let step = image(512, 128) { x, _ in x < 256 ? (0.15, 0.15, 0.15) : (0.8, 0.8, 0.8) }
    let out = Pixels(Presence.localContrast(step, light(clarity: 100)))
    for x in [258, 262, 270, 285] {
        #expect(abs(out.luma(x, 64) - 0.8) < 0.04)
    }
    for x in [253, 249, 241, 226] {
        #expect(abs(out.luma(x, 64) - 0.15) < 0.04)
    }
}

/// 1024×256: left half a fine low-contrast checker (3 px squares, ±0.03 around 0.5),
/// right half a broad gradient from 0.3 to 0.7.
private let textureScene = image(1024, 256) { x, y in
    let v: Double
    if x < 512 { v = ((x / 3 + y / 3) % 2 == 0) ? 0.47 : 0.53 }
    else { v = 0.3 + 0.4 * Double(x - 512) / 511 }
    return (v, v, v)
}

@Test func textureAffectsFineDetailMoreThanGradients() {
    let before = Pixels(textureScene)
    let up = Pixels(Presence.localContrast(textureScene, light(texture: 80)))
    let down = Pixels(Presence.localContrast(textureScene, light(texture: -80)))
    let fine = (64..<448, 64..<192)
    let s0 = stddev(before.lumas(fine.0, fine.1))
    #expect(stddev(up.lumas(fine.0, fine.1)) > s0 * 1.2)
    #expect(stddev(down.lumas(fine.0, fine.1)) < s0 * 0.8)
    // the gradient (away from the seam) is untouched
    var worst = 0.0
    for y in stride(from: 64, to: 192, by: 16) {
        for x in stride(from: 560, to: 1000, by: 7) {
            worst = max(worst, abs(up.luma(x, y) - before.luma(x, y)), abs(down.luma(x, y) - before.luma(x, y)))
        }
    }
    #expect(worst < 0.01)
}

/// 256×256: a bright haze-coloured sky on top; below, saturated blocks seen through haze
/// (blended in linear light, transmission 0.45).
private let hazyScene = image(256, 256) { x, y in
    let haze = (0.86, 0.87, 0.89)
    if y < 64 { return haze }
    let palette: [(Double, Double, Double)] = [(0.7, 0.15, 0.1), (0.1, 0.45, 0.15), (0.15, 0.2, 0.6),
                                               (0.6, 0.55, 0.1), (0.08, 0.08, 0.08), (0.5, 0.3, 0.2)]
    let c = palette[(x / 32 + (y / 32) * 5) % palette.count]
    let t = 0.45
    func mixLin(_ a: Double, _ h: Double) -> Double {
        pow(pow(a, 2.2) * t + pow(h, 2.2) * (1 - t), 1 / 2.2)
    }
    return (mixLin(c.0, haze.0), mixLin(c.1, haze.1), mixLin(c.2, haze.2))
}

@Test func dehazeRestoresContrastAndColourAndNegativeAddsHaze() {
    let before = Pixels(hazyScene)
    let clear = Pixels(Presence.dehaze(hazyScene, light(dehaze: 60)))
    let hazier = Pixels(Presence.dehaze(hazyScene, light(dehaze: -60)))
    let scene = (0..<256, 96..<256)
    let c0 = stddev(before.lumas(scene.0, scene.1)), k0 = before.chroma(scene.0, scene.1)
    #expect(stddev(clear.lumas(scene.0, scene.1)) > c0 * 1.2)
    #expect(clear.chroma(scene.0, scene.1) > k0 * 1.2)
    #expect(stddev(hazier.lumas(scene.0, scene.1)) < c0 * 0.9)
    #expect(hazier.chroma(scene.0, scene.1) < k0 * 0.9)

    // the sky stays bright, smooth and neutral
    let sky = clear.lumas(16..<240, 8..<48)
    #expect(mean(sky) > 0.75 && stddev(sky) < 0.01)
    let s = clear.rgb(128, 24)
    #expect(abs(s.0 - s.2) < 0.06)
}

@Test func dehazeLeavesAClearPhotoMostlyAlone() {
    // a contrasty, haze-free scene with a true black: nothing to remove
    let clearScene = image(256, 256) { x, y in
        ((x / 32 + y / 32) % 2 == 0) ? (0.02, 0.02, 0.02) : (0.8, 0.5, 0.3)
    }
    let before = Pixels(clearScene)
    let out = Pixels(Presence.dehaze(clearScene, light(dehaze: 60)))
    #expect(abs(mean(out.lumas(0..<256, 0..<256)) - mean(before.lumas(0..<256, 0..<256))) < 0.05)
}

/// A smooth pattern defined on normalised coordinates, rendered at `n` pixels wide.
private func scaledScene(_ n: Int) -> CIImage {
    image(n, n / 2) { x, y in
        let u = (Double(x) + 0.5) / Double(n), v = (Double(y) + 0.5) / Double(n)
        let w = 0.5 + 0.12 * sin(2 * .pi * u * 24) * cos(2 * .pi * v * 9) + (u > 0.6 ? 0.2 : 0)
        return (w, w * 0.95, w * 0.9)
    }
}

@Test func presenceLooksTheSameOnAProxyAndAtFullSize() {
    let l = light(texture: 50, clarity: 60)
    let big = Pixels(Presence.localContrast(scaledScene(1600), l))
    let small = Pixels(Presence.localContrast(scaledScene(800), l))
    var diffs: [Double] = []
    for y in stride(from: 20, to: 380, by: 9) {
        for x in stride(from: 20, to: 780, by: 9) {
            // 2×2 average of the big render vs the small render
            let b = (big.luma(2 * x, 2 * y) + big.luma(2 * x + 1, 2 * y) + big.luma(2 * x, 2 * y + 1) + big.luma(2 * x + 1, 2 * y + 1)) / 4
            diffs.append(abs(b - small.luma(x, y)))
        }
    }
    #expect(mean(diffs) < 0.01)

    let hz = light(dehaze: 60)
    let bigH = Pixels(Presence.dehaze(scaledScene(1600), hz)), smallH = Pixels(Presence.dehaze(scaledScene(800), hz))
    #expect(abs(mean(bigH.lumas(0..<1600, 0..<800)) - mean(smallH.lumas(0..<800, 0..<400))) < 0.01)
}

@Test(.disabled(if: ContinuousIntegration.isRunning, "a speed budget for a real Apple GPU; a CI runner's virtual GPU is far slower"))
func presenceIsFastEnoughOnAPreview() {
    // a 2560 px proxy with all three sliders: render must stay interactive
    let img = scaledScene(2560)
    let l = light(texture: 40, clarity: 40, dehaze: 40)
    let ctx = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    let render = {
        let out = Presence.localContrast(Presence.dehaze(img, l), l)
        _ = ctx.createCGImage(out, from: out.extent)
    }
    render()     // warm-up: kernel compiles
    let t0 = Date()
    render()
    let dt = Date().timeIntervalSince(t0)
    print("presence 2560×1280 render: \(Int(dt * 1000)) ms")
    #expect(dt < 1.5)
}
