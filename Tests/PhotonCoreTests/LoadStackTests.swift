import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// File ▸ Scripts ▸ Load Files into Stack, on pictures of a made-up scene.
@Suite struct LoadStackTests {
    static func write(_ cg: CGImage, _ url: URL) throws -> URL {
        let d = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(d, cg, nil)
        #expect(CGImageDestinationFinalize(d))
        return url
    }
    static func package(_ dir: URL) -> DocumentPackage { DocumentPackage(directory: dir.appendingPathComponent("\(UUID().uuidString).photon")) }

    @Test func aLayerPerFileTheFirstOnTop() throws {
        let dir = TestImages.dir(), s = AlignScene(seed: 41)
        let a = try Self.write(s.picture(300, 200) { ($0 + 100, $1 + 100) }, dir.appendingPathComponent("a.png"))
        let b = try Self.write(s.picture(200, 260) { ($0 + 112, $1 + 108) }, dir.appendingPathComponent("b.png"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("c.png"))
        let files = LoadStack.sources([dir])
        #expect(files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png"])
        let m = try LoadStack.make(files.map { .init($0) }, package: { Self.package(dir) })
        #expect(m.document.canvas.width == 300 && m.document.canvas.height == 260)
        #expect(m.document.layers.reversed().map(\.name) == ["a.png", "b.png"])
        #expect(m.layers == m.document.layers.reversed().map(\.id))
        #expect(m.failed.map(\.photo.lastPathComponent) == ["c.png"])
        #expect(m.projection == nil && m.document.layers.allSatisfy { if case .paint = $0.content { true } else { false } })
        // each at its own size, its pixels as they were
        if case .paint(let p) = m.document.layers[0].content { #expect(p.width == 200 && p.height == 260) }
        #expect(throws: (any Error).self) { try LoadStack.make([.init(dir.appendingPathComponent("c.png"))], package: { Self.package(dir) }) }

        // lined up: 12 right and 8 down, on whole pixels, the canvas grown
        let al = try LoadStack.make([.init(a), .init(b)], align: true, package: { Self.package(dir) })
        #expect(al.projection == .perspective && al.notAligned == nil && al.unaligned.isEmpty)
        #expect(al.document.canvas.width == 312 || al.document.canvas.width == 300, "\(al.document.canvas.width)")
        #expect(al.document.canvas.height == 268)
        let smart = try LoadStack.make([.init(a), .init(b)], align: true, smartObject: true, package: { Self.package(dir) })
        #expect(smart.document.layers.count == 1 && smart.document.layers[0].name == "a.png")
        if case .image = smart.document.layers[0].content {} else { Issue.record("not a smart object") }
    }

    @Test func picturesThatDontMatchAreStillStacked() throws {
        let dir = TestImages.dir()
        let a = try Self.write(AlignScene(seed: 1).picture(300, 200) { ($0, $1) }, dir.appendingPathComponent("a.png"))
        let b = try Self.write(AlignScene(seed: 2).picture(300, 200) { ($0, $1) }, dir.appendingPathComponent("b.png"))
        let m = try LoadStack.make([.init(a), .init(b)], align: true, package: { Self.package(dir) })
        #expect(m.document.layers.count == 2 && m.notAligned?.contains("couldn't be aligned") == true)
        #expect(throws: CancellationError.self) { try LoadStack.make([.init(a), .init(b)], package: { Self.package(dir) }, progress: { $0 < 1 }) }
    }
}
