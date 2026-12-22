import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// A panorama and then an HDR panorama in one run of the app.
@Suite struct HDRPanoramaOrderTests {
    @Test func anHDRPanoramaAfterAPanoramaFindsItsCropAndSeams() throws {
        let dir = TestImages.dir(), scene = dir.appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: scene, width: 1500, height: 800, seed: 7)
        let set = try PhotoMergeSynth.panorama(from: scene, to: dir, frames: 3, totalFOV: 80, frameFOV: 40, frameSize: CGSize(width: 420, height: 500)).urls
        _ = try PhotoMerge.previewPano(set, options: PanoMergeOptions())
        let brackets = try set.enumerated().flatMap { k, u in
            try PhotoMergeSynth.bracket(from: u, to: dir, name: "hp\(k)", evs: [-2, 0, 2], maxEdge: nil, shift: false, movingObject: false, startSecond: k * 10).urls
        }
        let p = try PhotoMerge.previewPano(brackets, options: PanoMergeOptions(), hdr: true)
        #expect(p.report["seams"] != "0" && p.report["overlapDifference"] != "0.0000" && !p.settings.crop.isFull, "\(p.report)")
    }
}
