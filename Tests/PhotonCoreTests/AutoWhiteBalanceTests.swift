import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// A green screen (or any one dominant colour) must not be "neutralised" by Auto: it judges from
/// the probably-neutral pixels, so a frame that is mostly green with a grey card stays as it is.
@Test func autoWhiteBalanceIgnoresADominantColour() throws {
    let dir = TestImages.dir()
    let url = dir.appendingPathComponent("greenscreen.png")
    let cg = TestImages.cgImage(64, 64) { x, y in
        (x > 20 && x < 44 && y > 20 && y < 44) ? (150, 150, 150) : (40, 170, 60)
    }
    TestImages.write(cg, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    let l = AutoWhiteBalance.auto(src, light: LightParams())
    // gray-world alone would push hard towards magenta to cancel the green
    #expect(abs(l.tint) < 8)
    #expect(abs(l.temperature) < 8)
}

/// With no neutral pixels at all, Auto falls back to the whole frame but stays within its limits.
@Test func autoWhiteBalanceStaysWithinLimits() throws {
    let dir = TestImages.dir()
    let url = dir.appendingPathComponent("allgreen.png")
    TestImages.write(TestImages.cgImage(32, 32) { _, _ in (30, 180, 50) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    let l = AutoWhiteBalance.auto(src, light: LightParams())
    #expect(abs(l.tint) <= 40 && abs(l.temperature) <= 60)
}
