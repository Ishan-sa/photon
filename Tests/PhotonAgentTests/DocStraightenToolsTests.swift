import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonAgent
@testable import PhotonCore

/// `doc crop-straighten`, `doc save-as --merged` and `doc crop --trim-sides`.
@Suite struct DocStraightenToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// Two prints on white, 200 ppi.
    static func scan(_ u: URL) throws {
        let c = try #require(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        for (x, a) in [(260.0, 5.0), (740.0, -3.0)] {
            c.saveGState(); c.translateBy(x: x, y: 300); c.rotate(by: -a * .pi / 180)
            c.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.5, alpha: 1)); c.fill(CGRect(x: -150, y: -200, width: 300, height: 400)); c.restoreGState()
        }
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(d, try #require(c.makeImage()), [kCGImagePropertyDPIWidth: 200, kCGImagePropertyDPIHeight: 200] as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
    }

    @Test func aScanBecomesDocuments() async throws {
        let dir = Sandbox.dir(), photo = dir.appendingPathComponent("album.png")
        try Self.scan(photo)
        let bytes = try Data(contentsOf: photo)
        let found = try await cli(["doc", "crop-straighten", photo.path, "--find"])
        #expect(found["photos"]?.array?.count == 2 && abs((found["photos"]?.array?.first?["angle"]?.number ?? 0) - 5) < 0.2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["album.png"])

        let out = dir.appendingPathComponent("prints")
        var r = try await cli(["doc", "crop-straighten", photo.path, out.path])
        var names = r["documents"]?.array?.compactMap { $0["doc"]?.string.map { URL(fileURLWithPath: $0).lastPathComponent } }
        #expect(names == ["album copy.photon", "album copy 2.photon"])
        let info = try await cli(["doc", "info", out.appendingPathComponent("album copy.photon").path])
        #expect(info["canvas"]?["ppi"] == 200 && abs((info["canvas"]?["width"]?.number ?? 0) - 300) <= 3 && abs((info["canvas"]?["height"]?.number ?? 0) - 400) <= 3)

        // from a document, part of it, and never over what is there
        let doc = dir.appendingPathComponent("album.photon").path
        _ = try await cli(["doc", "new", doc, "--from", photo.path])
        r = try await cli(["doc", "crop-straighten", doc, out.path, "--selection", "rect:500,0,500,600"])
        names = r["documents"]?.array?.compactMap { $0["doc"]?.string.map { URL(fileURLWithPath: $0).lastPathComponent } }
        #expect(names == ["album copy 3.photon"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "crop-straighten", doc, "--selection", "rect:0,0,60,60"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "crop-straighten", photo.path, photo.path]) }
        #expect(try Data(contentsOf: photo) == bytes)

        // Duplicate Merged Layers Only, and two sides trimmed
        _ = try await cli(["doc", "add-layer", doc, "--fill", "#ff0000", "--name", "Red"])
        _ = try await cli(["doc", "set", doc, "Red", "visible=false"])
        let flat = dir.appendingPathComponent("flat.photon").path
        _ = try await cli(["doc", "save-as", doc, flat, "--merged"])
        #expect(try await cli(["doc", "info", flat])["layers"]?.array?.count == 1)
        #expect(try await cli(["doc", "info", doc])["layers"]?.array?.count == 2)
        let t = try await cli(["doc", "crop", flat, "--trim", "bottom-right", "--trim-sides", "top,bottom"])
        #expect(t["canvas"]?["width"] == 1000 && (t["canvas"]?["height"]?.number ?? 600) < 440)
        await #expect(throws: AgentError.self) { try await cli(["doc", "crop", flat, "--trim", "color", "--trim-sides", "up"]) }
    }
}
