import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Track 3's agent tools: doc link-layers, doc rasterize, doc define-shape / custom shapes,
/// doc warp split, doc puppet-warp.
@Suite struct DocTrack3ToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    func layer(_ url: URL, _ name: String) throws -> DocLayer {
        try #require(try read(url).allLayers.first { $0.name == name })
    }

    func shapes(_ url: URL) async throws {
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "120", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:10,10,40,30", "--fill", "#ff0000", "--name", "A"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "ellipse:80,20,40,40", "--fill", "#00ff00", "--name", "B"])
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:150,60,30,30", "--fill", "#0000ff", "--name", "C"])
    }

    @Test func linkLayers() async throws {
        let url = Sandbox.dir().appendingPathComponent("links.photon")
        try await shapes(url)
        var r = try await cli(["doc", "link-layers", url.path, "A", "B"])
        #expect(r["links"]?.array?.count == 1)
        #expect(try layer(url, "A").link == layer(url, "B").link && layer(url, "A").link != nil)
        r = try await cli(["doc", "link-layers", url.path, "A", "--select"])
        #expect(r["selected"]?.array?.count == 2)
        // flipping A turns B with it
        let bx = try #require(try layer(url, "B").content.transform?.x)
        _ = try await cli(["doc", "transform", url.path, "A", "flip-h"])
        #expect(try layer(url, "B").content.transform?.x != bx)
        _ = try await cli(["doc", "link-layers", url.path, "B", "--disable"])
        #expect(try layer(url, "B").linkDisabled)
        r = try await Sandbox.call("photon_doc_link_layers", ["doc": .string(url.path), "layers": ["A", "B"], "unlink": true])
        #expect(r["links"]?.array?.isEmpty == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "link-layers", url.path, "A"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "link-layers", url.path, "C", "--disable"]) }
    }

    @Test func rasterize() async throws {
        let url = Sandbox.dir().appendingPathComponent("raster.photon")
        try await shapes(url)
        _ = try await cli(["doc", "style", url.path, "A", "add", "stroke", "size=4", "color=#000000"])
        var r = try await cli(["doc", "rasterize", url.path, "A", "--style"])
        #expect(r["kind"] == "layer-style")
        var a = try layer(url, "A")
        #expect(a.styles.isEmpty)
        if case .paint = a.content {} else { Issue.record("A isn't pixels") }
        r = try await Sandbox.call("photon_doc_rasterize", ["doc": .string(url.path), "layer": "B"])
        if case .paint = try layer(url, "B").content {} else { Issue.record("B isn't pixels") }
        r = try await cli(["doc", "rasterize", url.path, "all-layers"])
        #expect((r["rasterized"]?.array?.count ?? 0) >= 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "rasterize", url.path, "A", "--style"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "rasterize", url.path, "A", "wobble"]) }
        a = try layer(url, "A")
        #expect(a.name == "A")
    }
}

extension DocTrack3ToolsTests {
    @Test func customShapesAndTriangle() async throws {
        let url = Sandbox.dir().appendingPathComponent("shapes.photon")
        try await shapes(url)
        var r = try await cli(["doc", "shapes"])
        #expect((r["shapes"]?.array?.count ?? 0) >= 20)
        _ = try await cli(["doc", "custom-shape", url.path, "heart", "10,10,60,40", "--fill", "#ff0000"])
        let heart = try layer(url, "Heart")
        guard case .shape(let s) = heart.content else { Issue.record("not a shape"); return }
        #expect(s.live == nil && abs(s.path.bounds.width - 60) < 0.5 && abs(s.path.bounds.height - 40) < 0.5)
        // define from a layer, then draw it
        r = try await cli(["doc", "define-shape", url.path, "B", "Blob"])
        #expect(r["defined"]?["name"] == "Blob")
        _ = try await Sandbox.call("photon_doc_custom_shape", ["doc": .string(url.path), "shape": "Blob", "box": "100,10,80,40",
                                                              "keep_proportions": true, "name": "Mine"])
        guard case .shape(let m) = try layer(url, "Mine").content else { Issue.record("Mine"); return }
        #expect(abs(m.path.bounds.width - 40) < 0.5 && abs(m.path.bounds.height - 40) < 0.5)
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "triangle:20,60,60,40", "--radius", "4", "--name", "Tri"])
        guard case .shape(let t) = try layer(url, "Tri").content else { Issue.record("Tri"); return }
        #expect(t.live == .triangle(width: 60, height: 40, cornerRadius: 4))
        await #expect(throws: AgentError.self) { try await cli(["doc", "custom-shape", url.path, "nope", "0,0,10,10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "define-shape", url.path, "work-path"]) }
    }
}

extension DocTrack3ToolsTests {
    @Test func puppetWarpAndSplitWarp() async throws {
        let dir = Sandbox.dir()
        let photo = Sandbox.photo(dir, w: 120, h: 80)
        let url = dir.appendingPathComponent("puppet.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "300", "--height", "200", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--image", photo.path, "--name", "Photo"])
        let b = try #require(DocumentRenderer.bounds(of: try layer(url, "Photo"), in: try read(url)))
        let l = (Double(b.minX) + 10, Double(b.midY)), r = (Double(b.maxX) - 10, Double(b.midY))
        // short form: the left pin holds, the right one moves up
        var out = try await cli(["doc", "puppet-warp", url.path, "Photo", "\(l.0),\(l.1); \(r.0),\(r.1)>\(r.0),\(r.1 - 20)", "--mode", "rigid"])
        #expect(out["puppetWarp"]?["pins"]?.array?.count == 2 && out["puppetWarp"]?["mode"] == "rigid")
        var f = try #require(try layer(url, "Photo").filters.first)
        #expect(f.kind == .puppetWarp && f.puppet?.pins.count == 2 && !(f.puppet?.isIdentity ?? true))
        // JSON pins through MCP, editing that filter
        out = try await Sandbox.call("photon_doc_puppet_warp", ["doc": .string(url.path), "layer": "Photo", "filter": 1, "density": "more",
                                                               "pins": [["at": [.number(l.0), .number(l.1)], "angle": 20]]])
        f = try #require(try layer(url, "Photo").filters.first)
        #expect(try layer(url, "Photo").filters.count == 1 && f.puppet?.pins.first?.angle == 20 && f.puppet?.density == .more)
        out = try await cli(["doc", "puppet-warp", url.path, "Photo"])
        #expect(out["puppetWarps"]?.array?.count == 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "puppet-warp", url.path, "Photo", "5,5"]) }   // off the content
        await #expect(throws: AgentError.self) { try await cli(["doc", "puppet-warp", url.path, "Photo", "10,10", "--mode", "wobbly"]) }

        // Split Warp through doc warp
        _ = try await cli(["doc", "add-layer", url.path, "--image", photo.path, "--name", "Two"])
        // a flat grid is no warp at all; on a bent warp the grid keeps its shape
        out = try await cli(["doc", "warp", url.path, "Two", "grid", "3x3"])
        #expect(out["warp"] == "none")
        _ = try await cli(["doc", "warp", url.path, "Two", "arc", "bend=30"])
        out = try await cli(["doc", "warp", url.path, "Two", "grid", "3x3"])
        #expect(out["warp"]?["columns"]?.array?.count == 2 && out["warp"]?["rows"]?.array?.count == 2)
        out = try await cli(["doc", "warp", url.path, "Two", "split", "u=0.5"])
        #expect(out["warp"]?["columns"]?.array?.count == 3)
        out = try await cli(["doc", "warp", url.path, "Two", "remove-split", "u=0.5"])
        #expect(out["warp"]?["columns"]?.array?.count == 2)
        let w = try #require(try layer(url, "Two").content.transform?.warp)
        #expect(w.isSplit)
        await #expect(throws: AgentError.self) { try await cli(["doc", "warp", url.path, "Two", "split", "u=2"]) }
    }
}

extension DocTrack3ToolsTests {
    /// A cut-out: a 120 × 120 PNG, transparent but for an opaque ring (outer 50, inner 22).
    func ringPNG(_ dir: URL) throws -> URL {
        let n = 120
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let r = hypot(Double(x) + 0.5 - 60, Double(y) + 0.5 - 60)
            guard r <= 50 && r >= 22 else { continue }
            let i = (y * n + x) * 4
            px[i] = 200; px[i + 1] = 60; px[i + 2] = 40; px[i + 3] = 255
        } }
        let cg = try #require(CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = dir.appendingPathComponent("ring.png")
        let d = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(d, cg, nil)
        #expect(CGImageDestinationFinalize(d))
        return url
    }

    @Test func puppetWarpMeshFollowsACutOut() async throws {
        let dir = Sandbox.dir()
        let url = dir.appendingPathComponent("puppet-ring.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "300", "--height", "200", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--image", try ringPNG(dir).path, "--name", "Ring"])
        let b = try #require(DocumentRenderer.bounds(of: try layer(url, "Ring"), in: try read(url)))
        let c = (Double(b.midX), Double(b.midY)), k = Double(b.width) / 120
        // pins on the ring's left and right; the right one moves down
        let out = try await cli(["doc", "puppet-warp", url.path, "Ring", "\(c.0 - 36 * k),\(c.1); \(c.0 + 36 * k),\(c.1)>\(c.0 + 36 * k),\(c.1 + 15)",
                                 "--density", "more", "--expansion", "3"])
        let mesh = try #require(out["puppetWarp"]?["mesh"])
        #expect(mesh["outlines"] == 2 && mesh["holes"] == 1 && mesh["pieces"] == 1, "\(mesh)")
        #expect(out["puppetWarp"]?["density"] == "more" && out["puppetWarp"]?["expansion"] == 3)
        let f = try #require(try layer(url, "Ring").filters.first?.puppet)
        #expect(f.density == .more && f.expansion == 3 && f.pins.count == 2)
        // the hole and the corners have no mesh: pins there are refused
        await #expect(throws: AgentError.self) { try await cli(["doc", "puppet-warp", url.path, "Ring", "\(c.0),\(c.1)"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "puppet-warp", url.path, "Ring", "\(Double(b.minX) + 3),\(Double(b.minY) + 3)"]) }
    }
}
