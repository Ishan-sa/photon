import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc load-stack`, `auto-align` and `auto-blend` from the command line and MCP.
@Suite struct DocAutoAlignToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// Three 420 × 320 pictures of one drawn scene, each 130 px further right, the second 12 px higher.
    static func shots(_ dir: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = 900, h = 400
        let g = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        g.setFillColor(CGColor(red: 0.45, green: 0.55, blue: 0.65, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var seed: UInt64 = 77
        func r() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
        for _ in 0..<420 {
            g.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1))
            g.fillEllipse(in: CGRect(x: r() * CGFloat(w), y: r() * CGFloat(h), width: 6 + 40 * r() * r(), height: 6 + 40 * r() * r()))
        }
        let scene = try #require(g.makeImage())
        return try (0..<3).map { i in
            let cut = try #require(scene.cropping(to: CGRect(x: 20 + 130 * i, y: i == 1 ? 28 : 40, width: 420, height: 320)))
            let u = dir.appendingPathComponent("shot\(i + 1).png")
            let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(d, cut, nil)
            #expect(CGImageDestinationFinalize(d))
            return u.path
        }
    }

    @Test func stackAlignAndBlend() async throws {
        let dir = Sandbox.dir(), shots = dir.appendingPathComponent("shots")
        let files = try Self.shots(shots)
        let doc = dir.appendingPathComponent("stack.photon").path
        var r = try await cli(["doc", "load-stack", dir.appendingPathComponent("stack").path, shots.path])
        #expect(r["doc"]?.string == doc)
        #expect(r["layers"]?.array?.compactMap(\.string) == ["shot1.png", "shot2.png", "shot3.png"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".load") })
        await #expect(throws: AgentError.self) { try await cli(["doc", "load-stack", doc, shots.path]) }

        r = try await cli(["doc", "auto-align", doc, "--projection", "reposition", "--reference", "shot1.png"])
        #expect(r["projection"] == "reposition" && r["reference"] == "shot1.png" && r["notAligned"] == nil && r["aligned"]?.array?.count == 3)
        #expect(r["canvas"]?["width"] == 680 && r["canvas"]?["height"] == 332)
        await #expect(throws: AgentError.self) { try await cli(["doc", "auto-align", doc, "shot1.png"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "auto-align", doc, "--projection", "round"]) }

        r = try await cli(["doc", "auto-blend", doc])
        #expect(r["method"] == "panorama" && r["masked"]?.array?.count == 3 && r["toned"]?.array?.isEmpty == true)
        let d = try DocumentPackage(directory: URL(fileURLWithPath: doc)).read()
        #expect(d.layers.allSatisfy { $0.mask != nil })
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }
}
