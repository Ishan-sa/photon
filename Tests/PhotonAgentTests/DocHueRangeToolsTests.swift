import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc hue-range`, Lens Correction on a mask and Red Eye in a selection, from the command line.
@Suite struct DocHueRangeToolsTests {
    init() { _ = Sandbox.ready }

    private func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// 200 × 100: orange, a red pupil in the middle of a skin-coloured half on the right.
    private func document(_ extra: [DocLayer] = []) throws -> (URL, DocumentPackage) {
        let u = Sandbox.dir().appendingPathComponent("Hue.photon", isDirectory: true), p = DocumentPackage(directory: u)
        try p.ensureFolders()
        let c = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: CGRect, round: Bool = false) {
            c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); if round { c.fillEllipse(in: x) } else { c.fill(x) }
        }
        fill(1, 0.5, 0, CGRect(x: 0, y: 0, width: 100, height: 100))
        fill(0.8, 0.7, 0.6, CGRect(x: 100, y: 0, width: 100, height: 100))
        fill(0.86, 0.12, 0.12, CGRect(x: 142, y: 42, width: 16, height: 16), round: true)
        let id = try p.addAsset(image: try #require(c.makeImage()), format: .legacy)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 100, transform: LayerTransform(x: 100, y: 50))))
        l.name = "Photo"
        try p.write(PhotonDocument(canvas: DocCanvas(width: 200, height: 100), layers: [l] + extra))
        return (u, p)
    }

    @Test func pickAddAndSubtract() async throws {
        var adj = DocLayer(.adjustment(.hueSaturation(HueSaturation()))); adj.name = "Hue"
        let (u, p) = try document([adj])
        var r = try await cli(["doc", "hue-range", u.path, "Hue", "pick", "50,50", "--range", "blues"])
        #expect(r["stops"]?.array?.compactMap(\.number).map { ($0 + 360).truncatingRemainder(dividingBy: 360).rounded() } == [345, 15, 45, 75])
        r = try await cli(["doc", "hue-range", u.path, "Hue", "add", "150,50", "--range", "blues"])
        guard case .adjustment(.hueSaturation(let h))? = try p.read().layer(adj.id)?.content else { Issue.record("not Hue/Saturation"); return }
        #expect(h.weight(of: 0, in: 4) == 1 && h.weight(of: 30, in: 4) == 1, "\(h.stops(4))")
        await #expect(throws: AgentError.self) { try await cli(["doc", "hue-range", u.path, "Hue", "pick", "50,50", "--range", "master"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "hue-range", u.path, "Photo", "pick", "50,50", "--range", "reds"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "hue-range", u.path, "Hue", "pick", "900,50", "--range", "reds"]) }
    }

    @Test func redEyeInASelection() async throws {
        let (u, p) = try document()
        _ = try await cli(["doc", "retouch", u.path, "red-eye", "--points", "150,50", "--selection", "rect:0,0,150,100"])
        let d = try p.read(), r = DocumentRenderer(package: p)
        func red(_ x: Double) throws -> Double { try #require(DocInfo.sample(d, renderer: r, at: CGPoint(x: x, y: 50))).r }
        #expect(try red(146) < 0.5 && red(154) > 0.8, "only the half that's selected")
    }

    @Test func lensCorrectionOnAMask() async throws {
        let (u, p) = try document()
        var made = try p.read()
        made.layers[0].mask = LayerMask(DocumentSelection.rect(CGRect(x: 0, y: 0, width: 100, height: 100), canvas: made.size), linked: true)
        try p.write(made)
        _ = try await cli(["doc", "filter", u.path, "mask:Photo", "add", "lens-correction", "angle=180"])
        let d = try p.read(), r = DocumentRenderer(package: p)
        func alpha(_ x: Double) throws -> Double { try #require(DocInfo.sample(d, renderer: r, at: CGPoint(x: x, y: 50))).alpha }
        #expect(try alpha(50) < 0.05 && alpha(180) > 0.95 && d.layers[0].filters.isEmpty)
    }
}
