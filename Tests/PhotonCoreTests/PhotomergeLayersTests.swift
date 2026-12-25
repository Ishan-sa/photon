import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// File ▸ Automate ▸ Photomerge, on frames of a made-up scene.
@Suite struct PhotomergeLayersTests {
    @Test func photomergeMakesAMaskedPanorama() throws {
        let dir = TestImages.dir(), s = AlignScene(seed: 42)
        let (pics, _, _) = AutoAlignTests.frames(s, [-24, 0, 24])
        var files = try pics.enumerated().map { try LoadStackTests.write($1, dir.appendingPathComponent("p\($0 + 1).png")) }
        files.append(try LoadStackTests.write(AlignScene(seed: 77).picture(420, 560) { ($0, $1) }, dir.appendingPathComponent("z stranger.png")))
        let m = try Photomerge.make(files.map { .init($0) }, options: .init(layout: .cylindrical), package: { LoadStackTests.package(dir) })
        #expect(m.projection == .cylindrical && m.unaligned == ["z stranger.png"])
        #expect(m.document.layers.count == 4)
        let shown = m.document.layers.filter(\.visible)
        #expect(shown.count == 3 && shown.allSatisfy { $0.mask != nil })
        #expect(m.document.layers.first { !$0.visible }?.name == "z stranger.png")
        // the canvas is just what the frames cover: 48° at 700 px a radian, and a frame
        #expect(abs(Double(m.document.canvas.width) - (48 * .pi / 180 * 700 + 2 * 700 * atan(210.0 / 700))) < 14, "\(m.document.canvas.width)")
        // small ones, as the fill is slow in a debug build
        let small = try [(0.0, 0.0), (90.0, 14.0)].enumerated().map { n, o in
            try LoadStackTests.write(s.picture(180, 130) { ($0 + 100 + o.0, $1 + 100 + o.1) }, dir.appendingPathComponent("s\(n).png"))
        }
        let plain = try Photomerge.make(small.map { .init($0) }, options: .init(layout: .reposition, blend: false, fill: true), package: { LoadStackTests.package(dir) })
        #expect(plain.document.canvas.width == 270 && plain.document.canvas.height == 144)
        #expect(plain.projection == .reposition && plain.filled != nil && plain.document.layers.count == 3)
        #expect(plain.document.layers.prefix(2).allSatisfy { $0.mask == nil })
        // the selection's file is still in the package
        if case .raster(let id)? = plain.selection?.items.first?.shape { #expect(FileManager.default.fileExists(atPath: plain.package.maskURL(id).path)) } else { Issue.record("no selection") }
    }

    @Test func picturesThatDontMatchMakeNoPanorama() throws {
        let dir = TestImages.dir()
        let two = try (1...2).map { try LoadStackTests.write(AlignScene(seed: UInt64($0)).picture(300, 200) { ($0, $1) }, dir.appendingPathComponent("\($0).png")) }
        #expect(throws: AutoAlign.Failure.self) { try Photomerge.make(two.map { .init($0) }, options: .init(), package: { LoadStackTests.package(dir) }) }
        #expect(throws: AutoAlign.Failure.self) { try Photomerge.make([.init(two[0])], options: .init(), package: { LoadStackTests.package(dir) }) }
    }
}
