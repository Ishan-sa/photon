import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let extended = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
private let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
private let genericCMYK = "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"

/// A flat patch of an encoded colour in `space`.
private func patch(_ r: Double, _ g: Double, _ b: Double, _ space: CGColorSpace = srgb) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: space)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
}

/// Working-space (extended linear sRGB) value of the first pixel, unclipped.
private func linear(_ img: CIImage) -> [Double] {
    var buf = [Float](repeating: 0, count: 4)
    TestImages.ctx.render(img, toBitmap: &buf, rowBytes: 16, bounds: CGRect(x: img.extent.minX, y: img.extent.minY, width: 1, height: 1),
                          format: .RGBAf, colorSpace: extended)
    return buf.prefix(3).map(Double.init)
}

private func proof(_ img: CIImage, _ profile: ProofProfile, intent: ProofIntent = .relative,
                   paper: Bool = false, warn: Bool = false) -> [Double] {
    var s = SoftProofSettings()
    s.profile = profile; s.intent = intent; s.simulatePaper = paper; s.gamutWarning = warn
    return linear(SoftProof.apply(img, s))
}

private func close(_ a: [Double], _ b: [Double], _ tol: Double) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tol } }
private func lum(_ c: [Double]) -> Double { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
private func isWarning(_ c: [Double]) -> Bool { c[0] > 0.9 && c[1] < 0.05 && c[2] > 0.6 }

@Test func srgbProofOfAnInGamutColourIsIdentity() {
    for c in [(0.5, 0.5, 0.5), (0.8, 0.3, 0.2), (0.1, 0.6, 0.9), (0.95, 0.95, 0.9), (0.02, 0.03, 0.02), (1, 0, 0)] {
        let img = patch(c.0, c.1, c.2)
        let before = linear(img)
        #expect(close(proof(img, .sRGB), before, 1e-3), "\(c)")
        #expect(close(proof(img, .sRGB, warn: true), before, 1e-3))        // no warning in gamut
        #expect(close(proof(img, .displayP3), before, 1e-3))               // sRGB fits in P3 and Adobe RGB too
        #expect(close(proof(img, .adobeRGB), before, 1e-3))
    }
}

@Test func perceptualLeavesModerateColoursAndSoftensSaturatedOnes() {
    // Perceptual leaves anything short of the last fifth of the way to the gamut edge alone…
    for c in [(0.5, 0.5, 0.5), (0.8, 0.5, 0.4), (0.4, 0.6, 0.8), (0.9, 0.8, 0.5)] {
        let img = patch(c.0, c.1, c.2)
        #expect(close(proof(img, .sRGB, intent: .perceptual), linear(img), 1e-3), "\(c)")
    }
    // …and gives up a little saturation right at the edge to make room for wider colours.
    let red = proof(patch(1, 0, 0), .sRGB, intent: .perceptual)
    #expect(red[0] > 0.9 && red[1] > 0.005 && red[1] < 0.1)
}

@Test func p3ColourIsClippedForSRGBButNotForP3() {
    let green = patch(0, 1, 0, p3)                    // P3 green: far outside sRGB
    let src = linear(green)
    #expect(src[0] < -0.1)                            // negative red in the working space

    let s = proof(green, .sRGB)
    #expect(s.allSatisfy { $0 >= -1e-4 && $0 <= 1 + 1e-4 })   // clipped into sRGB
    #expect(!close(s, src, 0.05))
    #expect(isWarning(proof(green, .sRGB, warn: true)))

    #expect(close(proof(green, .displayP3), src, 2e-3))          // P3 holds it
    #expect(!isWarning(proof(green, .displayP3, warn: true)))

    // Perceptual keeps it inside sRGB too, but rolls the saturation off instead of clipping
    let p = proof(green, .sRGB, intent: .perceptual)
    #expect(p.allSatisfy { $0 >= -1e-4 && $0 <= 1 + 1e-4 })
}

@Test func perceptualCompressesSmoothlyWhereRelativeClips() {
    // Greens with less and less red, past the sRGB edge (red < 0) and on: relative clips the
    // ones past the edge to the same colour, perceptual keeps them apart.
    let reds = [0.1, 0.05, 0.0, -0.05, -0.1, -0.15]
    func run(_ intent: ProofIntent) -> [[Double]] {
        reds.map { r in
            let img = CIImage(color: CIColor(red: r, green: 0.6, blue: 0.1, alpha: 1, colorSpace: extended)!)
                .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            return proof(img, .sRGB, intent: intent)
        }
    }
    let rel = run(.relative), per = run(.perceptual)
    #expect(rel.suffix(4).allSatisfy { abs($0[0]) < 1e-4 })
    for i in 1..<per.count { #expect(per[i][0] < per[i - 1][0] - 1e-3) }
    #expect(per.last![0] > 0.005)
}

@Test func extendedColourIsFlaggedForSRGB() {
    // A working-space colour beyond any display: deep cyan with negative red.
    let c = CIImage(color: CIColor(red: -0.2, green: 0.6, blue: 0.7, alpha: 1, colorSpace: extended)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    #expect(isWarning(proof(c, .sRGB, warn: true)))
    #expect(proof(c, .sRGB).allSatisfy { $0 >= -1e-4 })
    // Too-bright but neutral highlights aren't a gamut problem (that's the clipping overlay)
    let hot = CIImage(color: CIColor(red: 1.3, green: 1.3, blue: 1.3, alpha: 1, colorSpace: extended)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    #expect(!isWarning(proof(hot, .sRGB, warn: true)))
}

@Test func iccLoadsASystemPrinterProfile() throws {
    #expect(SoftProof.canLoad(genericCMYK))
    #expect(!SoftProof.canLoad("/nonexistent.icc"))
    #expect(!SoftProof.canLoad("/Library/ColorSync/Profiles/Sepia Tone.icc"))   // abstract: not an output space
    let info = try #require(SoftProof.profileInfo(genericCMYK))
    #expect(info.deviceClass == "prtr" && info.colorSpace == "CMYK")
    #expect(SoftProof.outputProfiles().contains { $0.path == genericCMYK })
    #expect(!SoftProof.outputProfiles().contains { $0.deviceClass != "prtr" })

    // Grey stays grey and keeps its brightness; a saturated colour loses saturation (CMYK gamut).
    let grey = linear(patch(0.5, 0.5, 0.5))
    let g = proof(patch(0.5, 0.5, 0.5), .icc(path: genericCMYK))
    #expect(close(g, grey, 0.02))
    let red = patch(1, 0, 0)
    let r = proof(red, .icc(path: genericCMYK))
    #expect(r[0] < 0.85 && r[1] > 0.02)
    #expect(isWarning(proof(red, .icc(path: genericCMYK), warn: true)))
    #expect(!isWarning(proof(patch(0.5, 0.5, 0.5), .icc(path: genericCMYK), warn: true)))
    #expect(!isWarning(proof(patch(0.6, 0.45, 0.35), .icc(path: genericCMYK), warn: true)))   // skin tone prints

    // A missing profile leaves the photo alone.
    #expect(close(proof(red, .icc(path: "/nonexistent.icc")), linear(red), 1e-4))
}

@Test func paperSimulationLowersContrast() {
    let white = patch(1, 1, 1), black = patch(0, 0, 0)
    let icc = ProofProfile.icc(path: genericCMYK)
    let w0 = lum(proof(white, icc)), b0 = lum(proof(black, icc))
    let w1 = lum(proof(white, icc, paper: true)), b1 = lum(proof(black, icc, paper: true))
    #expect(w0 > 0.95 && b0 < 0.003)                  // off: paper is screen white, ink is screen black
    #expect(w1 < w0 - 0.05)                           // paper white is duller than the screen
    #expect(b1 > b0)                                  // ink black is lighter than screen black
    #expect(w1 / max(b1, 1e-4) < w0 / max(b0, 1e-4))  // so contrast drops
    // and the paper's tint shows (Generic CMYK's media white is warm)
    let pw = proof(white, icc, paper: true)
    #expect(pw[2] < pw[0])
}

// MARK: View ▸ Proof Setup

private let ink = InkProfile.generic.id

@Test func oneplateIsAGrey() {
    let red = patch(0.8, 0.1, 0.1)                                    // much magenta and yellow, little cyan
    let v = ProofPlates.allCases.filter { $0 != .cmy }.map { proof(red, .plates(id: ink, $0)) }
    for c in v { #expect(close(c, [c[0], c[0], c[0]], 2e-3), "\(c)") }
    #expect(v[0][0] > v[1][0] + 0.2 && v[0][0] > v[2][0] + 0.2)       // ink is dark
    let paper = proof(patch(1, 1, 1), .plates(id: ink, .magenta))
    #expect(paper[0] > 0.97)
    // without the black plate a dark grey is lighter, and still about grey
    let dark = patch(0.15, 0.15, 0.15)
    #expect(lum(proof(dark, .plates(id: ink, .cmy))) > lum(proof(dark, .cmyk(id: ink))) + 0.01)
}

@Test func colorBlindnessMixesRedAndGreen() {
    for c in ColorBlindness.allCases {
        #expect(close(proof(patch(0.5, 0.5, 0.5), .colorBlind(c)), linear(patch(0.5, 0.5, 0.5)), 3e-3))
        #expect(close(proof(patch(1, 1, 1), .colorBlind(c)), [1, 1, 1], 3e-3))
        let r = proof(patch(0.8, 0.2, 0.1), .colorBlind(c))
        #expect(abs(r[0] - r[1]) < 1e-3)                              // red and green read alike
        #expect(close(proof(patch(0, 0, 1), .colorBlind(c)), [0, 0, 1], 3e-3))
    }
    // red is darker without the long cones than without the middle ones
    #expect(proof(patch(1, 0, 0), .colorBlind(.protanopia))[0] < proof(patch(1, 0, 0), .colorBlind(.deuteranopia))[0])
}

@Test func screensShowTheDocumentsNumbers() {
    func on(_ s: ProofScreen, _ img: CIImage, _ space: DocColorSpace) -> [Double] {
        var p = SoftProofSettings(); p.profile = .screen(s); p.numbers = space
        return linear(SoftProof.apply(img, p))
    }
    let grey = patch(0.5, 0.5, 0.5)
    #expect(close(on(.internet, grey, .sRGB), linear(grey), 1e-3))
    #expect(abs(on(.legacyMac, grey, .sRGB)[1] - pow(0.5, 1.8)) < 4e-3)              // lighter than sRGB's 0.214
    // P3's full red, its numbers taken for sRGB's: sRGB's full red
    #expect(close(on(.internet, patch(1, 0, 0, p3), .displayP3), [1, 0, 0], 3e-3))
    #expect(ProofScreen.monitor.space.model == .rgb)
}
