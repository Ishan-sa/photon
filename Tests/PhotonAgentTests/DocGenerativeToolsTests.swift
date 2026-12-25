import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Paints the hole red, then green, then blue; stays here, but says it's a service.
private final class Painter: VariedInpaintEngine, TextToImageEngine, RemoteEngine, @unchecked Sendable {
    let id = "stub", name = "Stub", acceptsPrompt = true, needsExactSize = true, workingSize = 128, maxVariations = 4, destination = "Stub Service"
    private(set) var prompts: [String?] = []
    private var made = 0
    private func color() -> (UInt8, UInt8, UInt8) { defer { made += 1 }; return [(220, 40, 40), (40, 200, 40), (40, 60, 220)][made % 3] }
    private func flat(_ w: Int, _ h: Int) -> CGImage {
        let c = color(), n = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        n.setFillColor(CGColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1))
        n.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return n.makeImage()!
    }
    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage { try await inpaint(image: image, mask: mask, prompt: prompt, count: 1)[0] }
    func inpaint(image: CGImage, mask: CGImage, prompt: String?, count: Int) async throws -> [CGImage] {
        prompts.append(prompt)
        // the picture as it was, with the colour in the hole
        let pic = CAImage(cgImage: image), m = CAMask.from(cgImage: mask, width: image.width, height: image.height)
        return (0..<count).map { _ in
            var p = pic
            let c = color()
            for i in 0..<p.count where m[i] > 0.5 { p.rgb[i * 3] = Float(c.0) / 255; p.rgb[i * 3 + 1] = Float(c.1) / 255; p.rgb[i * 3 + 2] = Float(c.2) / 255 }
            return p.cgImage(mask: [Float](repeating: 1, count: p.count))!
        }
    }
    func generate(prompt: String, width: Int, height: Int, count: Int) async throws -> [CGImage] {
        prompts.append(prompt)
        return (0..<count).map { _ in flat(width / 4, height / 4) }
    }
}

@Suite struct DocGenerativeToolsTests {
    init() { _ = Sandbox.ready }

    func document() async throws -> (URL, JSON) {
        let u = Sandbox.dir().appendingPathComponent("g.photon"), d = JSON.string(u.path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": d, "width": 120, "height": 80, "background": "#808890"])
        return (u, d)
    }
    fileprivate func with<T>(_ e: Painter, _ body: () async throws -> T) async throws -> T { try await DocGenerativeTools.$engines.withValue([e], operation: body) }
    func cli(_ v: [String]) async throws -> JSON { let (t, a) = try CLI.parse(CLI.normalized(v)); return try await Tools.call(t.name, a).json }
    func rgb(_ d: JSON, _ x: Int, _ y: Int) async throws -> [Double] {
        try await Sandbox.call("photon_doc_sample_color", ["doc": d, "at": [.number(Double(x)), .number(Double(y))]])["samples"]?.array?.first?["rgb"]?.array?.compactMap(\.number) ?? []
    }
    func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= 8 } }
    func message(_ tool: String, _ args: JSON) async -> String { do { _ = try await Sandbox.call(tool, args); return "" } catch { return error.localizedDescription } }

    @Test func fillThenItsVariations() async throws {
        let (u, d) = try await document(), e = Painter()
        try await with(e) {
            let r = try await cli(["doc", "generative-fill", u.path, "rect:40,20,30,30", "--prompt", "a lamp", "--engine", "stub", "--count", "3"])
            #expect(r["made"] == 3 && r["sentTo"] == "Stub Service" && r["layer"]?["kindLabel"] == "Generative Layer")
            #expect(r["layer"]?["generative"]?["shown"] == 1 && r["layer"]?["generative"]?["variations"]?.array?.count == 3)
            #expect(near(try await rgb(d, 55, 35), [220, 40, 40]))
            #expect(near(try await rgb(d, 10, 10), [128, 136, 144]))
            _ = try await cli(["doc", "variations", u.path, "a lamp", "select", "2"])
            #expect(near(try await rgb(d, 55, 35), [40, 200, 40]))
            _ = try await cli(["doc", "variations", u.path, "a lamp", "delete", "2"])
            #expect(near(try await rgb(d, 55, 35), [40, 60, 220]))
            let more = try await cli(["doc", "variations", u.path, "a lamp", "generate", "--engine", "stub", "--count", "1"])
            #expect(more["layer"]?["generative"]?["variations"]?.array?.count == 3 && more["layer"]?["generative"]?["shown"] == 3)
            _ = try await cli(["doc", "variations", u.path, "a lamp", "similar", "--engine", "stub", "--count", "1"])
            #expect(e.prompts.count == 3 && e.prompts[1] == "a lamp" && e.prompts[2]?.contains("another version") == true)
            let info = try await cli(["doc", "info", u.path])
            #expect(info["layers"]?.array?.first?["generative"]?["variations"]?.array?.count == 4)
        }
    }

    @Test func nothingIsSentUnlessAnEngineIsNamed() async throws {
        let (_, d) = try await document(), e = Painter()
        try await with(e) {
            let r = try await Sandbox.call("photon_doc_generative_fill", ["doc": d, "selection": ["rect:40,20,20,20"], "count": 2])
            #expect(r["sentTo"] == .null && r["layer"]?["generative"]?["variations"]?.array?.compactMap { $0["engine"]?.string } == ["content-aware", "content-aware"])
            #expect(await message("photon_doc_generative_fill", ["doc": d, "selection": ["rect:40,20,20,20"], "prompt": "a lamp"]).contains("doesn't take a prompt"))
            #expect(await message("photon_doc_generate_image", ["doc": d, "prompt": "a lamp", "engine": "content-aware"]).contains("from words"))
            #expect(await message("photon_doc_generative_fill", ["doc": d, "selection": ["rect:4,2,20,20"], "engine": "cloud-openai"]).contains("isn't available"))
            #expect(await message("photon_doc_variations", ["doc": d, "layer": "Background"]).contains("isn't a Generative Layer"))
            #expect(e.prompts.isEmpty)
        }
    }

    @Test func expandWithTheCrop() async throws {
        let (u, d) = try await document(), e = Painter()
        // pixels, as a photo's: a new document's plain Background goes on for ever, and leaves nothing to fill
        let pkg = DocumentPackage(directory: u)
        var doc = try pkg.read()
        let c = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 128 / 255, green: 136 / 255, blue: 144 / 255, alpha: 1)); c.fill(doc.canvasRect)
        doc.layers = [DocumentLayerOps.bitmapLayer(asset: try pkg.addAsset(image: c.makeImage()!, format: doc.canvas.pixelFormat), name: "Photo", canvas: doc.canvas)]
        try pkg.write(doc)
        try await with(e) {
            let r = try await cli(["doc", "crop", u.path, "--rect=-30,0,180,80", "--fill", "generative-expand", "--prompt", "more wall", "--engine", "stub", "--count", "2"])
            #expect(r["canvas"]?["width"] == 180 && r["fillLayer"]?.string != nil && r["sentTo"] == "Stub Service")
            #expect(near(try await rgb(d, 5, 40), [220, 40, 40]))
            #expect(near(try await rgb(d, 90, 40), [128, 136, 144]))
            #expect(near(try await rgb(d, 175, 40), [220, 40, 40]))
            #expect(try DocumentPackage(directory: u).read().layers.last?.generative?.kind == .expand)
            #expect(await message("photon_doc_crop", ["doc": d, "rect": [0, 0, 20, 20], "prompt": "a lamp"]).contains("generative-expand"))
        }
    }

    @Test func imagesInADocumentAndInANewOne() async throws {
        let (u, _) = try await document(), e = Painter()
        try await with(e) {
            let r = try await cli(["doc", "generate-image", u.path, "a red door", "--engine", "stub", "--shape", "square", "--count", "2"])
            #expect(r["made"] == 2 && r["layer"]?["generative"]?["kind"] == "image")
            let new = u.deletingLastPathComponent().appendingPathComponent("door")
            let n = try await cli(["doc", "generate-image", new.path, "a red door", "--engine", "stub", "--size", "320x200", "--count", "1"])
            #expect(n["canvas"]?["width"] == 320 && n["canvas"]?["height"] == 200)
            #expect(try DocumentPackage(directory: new.appendingPathExtension("photon")).read().layers.count == 2)
            let bad = u.deletingLastPathComponent().appendingPathComponent("no.photon")
            await #expect(throws: AgentError.self) { try await cli(["doc", "generate-image", bad.path, "a door", "--engine", "stub", "--size", "big"]) }
            #expect(!FileManager.default.fileExists(atPath: bad.path))
        }
    }

    /// CMYK and Lab documents take nothing from an engine: they say so, and nothing is sent.
    @Test(arguments: ["cmyk", "lab"]) func printDocumentsAreRefused(mode: String) async throws {
        let u = Sandbox.dir().appendingPathComponent("p.photon"), d = JSON.string(u.path), e = Painter()
        _ = try await Sandbox.call("photon_doc_new", ["doc": d, "width": 120, "height": 80, "mode": .string(mode)])
        let before = try Data(contentsOf: u.appendingPathComponent("document.json"))
        try await with(e) {
            for (tool, args) in [("photon_doc_generative_fill", ["doc": d, "selection": "rect:40,20,30,30", "prompt": "a lamp", "engine": "stub"] as JSON),
                                 ("photon_doc_generate_image", ["doc": d, "prompt": "a lamp", "engine": "stub"]),
                                 ("photon_doc_crop", ["doc": d, "rect": "-20,0,160,80", "fill": "generative-expand", "engine": "stub"])] {
                let said = await message(tool, args)
                #expect(said.contains("RGB Color and Grayscale") && said.contains(mode == "cmyk" ? "CMYK" : "Lab"), "\(tool): \(said)")
            }
        }
        #expect(e.prompts.isEmpty)
        #expect(try Data(contentsOf: u.appendingPathComponent("document.json")) == before)
    }

    /// Image ▸ Mode ▸ CMYK Color and Lab Color turn the hidden variations as well as the one that
    /// shows, so choosing another one later brings inks, not an RGB picture.
    @Test(arguments: ["cmyk", "lab"]) func variationsAreSeparatedWithTheDocument(mode: String) async throws {
        let (u, d) = try await document(), e = Painter()
        try await with(e) {
            _ = try await cli(["doc", "generative-fill", u.path, "rect:40,20,30,30", "--prompt", "a lamp", "--engine", "stub", "--count", "3"])
            _ = try await cli(["doc", "mode", u.path, "--mode", mode])
            let p = try DocumentPackage(directory: u), g = try #require(try p.read().layers.last?.generative)
            #expect(g.variations.count == 3 && g.variations.allSatisfy { p.inkBitmap($0.assetID) != nil })
            _ = try await cli(["doc", "variations", u.path, "a lamp", "select", "3"])
            let now = try await rgb(d, 55, 35)
            #expect(now.count == 3 && now[2] > now[0] + 60, "the blue one: \(now)")
            #expect(await message("photon_doc_variations", ["doc": d, "layer": "a lamp", "action": "generate", "engine": "stub"]).contains("RGB Color and Grayscale"))
            #expect(e.prompts.count == 1)
        }
    }
}
