import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli doc neural.
@Suite struct NeuralToolsTests {
    static let models = NeuralModels(denoiser: { nil }, upscaler: { nil }, depth: { nil }, installed: { _ in false }, skin: { _ in nil }, subject: { _ in nil })

    static func picture(_ u: URL, _ w: Int, _ h: Int, _ f: (Int, Int) -> (CGFloat, CGFloat, CGFloat)) throws {
        let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for y in 0..<h { for x in 0..<w { let v = f(x, y); c.setFillColor(red: v.0, green: v.1, blue: v.2, alpha: 1); c.fill(CGRect(x: x, y: y, width: 1, height: 1)) } }
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(d, try #require(c.makeImage()), nil)
        #expect(CGImageDestinationFinalize(d))
    }
    static func refused(_ word: String, _ body: () async throws -> JSON) async {
        do { _ = try await body(); Issue.record("ran: \(word)") } catch { #expect("\(error) \(error.localizedDescription)".contains(word), "\(error)") }
    }

    @Test func theListSaysWhatRunsAndWhatIsMissing() async throws {
        try await NeuralModels.$scoped.withValue(Self.models) {
            let l = try #require(try await Sandbox.call("photon_doc_neural", ["action": "list"])["filters"]?.array)
            #expect(l.count == 12)
            func f(_ k: String) -> JSON? { l.first { $0["filter"]?.string == k } }
            #expect(f("skin-smoothing")?["available"]?.bool == true && f("photo-restoration")?["available"]?.bool == true)
            #expect(f("jpeg-artifacts-removal")?["available"]?.bool == false && f("jpeg-artifacts-removal")?["models"]?.array?.first?["license"]?.string == "Apache-2.0")
            #expect(f("colorize")?["available"]?.bool == false && f("colorize")?["models"]?.array?.first?["install"]?.string == "Photon can't use it yet.")
        }
    }

    @Test func eachOutputAndAnUpdate() async throws {
        let dir = Sandbox.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        try await NeuralModels.$scoped.withValue(Self.models) {
            let warm = dir.appendingPathComponent("warm.png"), cool = dir.appendingPathComponent("cool.png"), photo = dir.appendingPathComponent("photo.png")
            try Self.picture(warm, 32, 24) { x, y in (0.8 + CGFloat(x) / 320, 0.5 + CGFloat(y) / 240, 0.2) }
            try Self.picture(cool, 32, 24) { x, y in (0.2, 0.5 + CGFloat(y) / 240, 0.8 + CGFloat(x) / 320) }
            try Self.picture(photo, 40, 30) { x, y in (0.4 + CGFloat(x) / 200, 0.5, 0.5 + CGFloat(y) / 200) }
            let doc = dir.appendingPathComponent("a.photon").path
            _ = try await Sandbox.call("photon_doc_new", ["doc": .string(doc), "width": 40, "height": 30])
            _ = try await Sandbox.call("photon_doc_add_layer", ["doc": .string(doc), "image": .string(photo.path), "name": "Photo"])
            func neural(_ a: [String: JSON]) async throws -> JSON { try await Sandbox.call("photon_doc_neural", .object(["doc": .string(doc), "layer": "Photo", "action": "apply"].merging(a) { $1 })) }
            func layers() throws -> [DocLayer] { try DocumentPackage(directory: URL(fileURLWithPath: doc)).read().layers }
            let n = try layers().count

            await Self.refused("reference") { try await neural(["filter": "color-transfer"]) }
            await Self.refused("SCUNet") { try await neural(["filter": "jpeg"]) }
            await Self.refused("LivePortrait") { try await neural(["filter": "smart-portrait"]) }
            await Self.refused("goes from") { try await neural(["filter": "photo-restoration", "set": ["enhancement=400"]]) }
            await Self.refused("has no") { try await neural(["filter": "photo-restoration", "set": ["wobble=1"]]) }
            await Self.refused("smart object") { try await neural(["filter": "photo-restoration", "output": "current-layer"]) }
            #expect(try layers().count == n)

            let made = try await neural(["filter": "color-transfer", "reference": .string(warm.path), "set": ["luminance=off", "strength=80"]])
            #expect(made["layer"]?["name"]?.string == "Color Transfer")
            #expect(try layers().count == n + 1)

            _ = try await neural(["filters": [["filter": "photo-restoration", "set": ["enhancement": 40]], ["filter": "harmonization", "reference_layer": "Color Transfer"]], "output": "smart-filter"])
            func smart() throws -> SmartFilter? { try layers().first { $0.name == "Photo" }?.filters.last }
            let first = try #require(try smart()?.neural)
            #expect(first.filters.map(\.kind) == [.harmonization, .photoRestoration] && first.filters[1]["enhancement"] == 40)
            await Self.refused("Say which filter") { try await neural(["action": "update", "set": ["strength=100"]]) }
            _ = try await neural(["action": "update", "filter": "harmonization", "set": ["strength=100"], "reference": .string(cool.path)])
            let again = try #require(try smart()?.neural)
            #expect(again.assetID != first.assetID && again.filters[0]["strength"] == 100 && again.filters[0].reference?.name == "cool.png" && again.filters[1] == first.filters[1])

            // doc filter lists it, says when it's behind, and sends adding here
            func list() async throws -> JSON? { try await Sandbox.call("photon_doc_filter", ["doc": .string(doc), "layer": "Photo"])["filters"]?.array?.last }
            let listed = try await list()
            #expect(listed?["kind"]?.string == "neural" && listed?["notice"] == nil)
            await Self.refused("doc neural") { try await Sandbox.call("photon_doc_filter", ["doc": .string(doc), "layer": "Photo", "action": "add", "kind": "neural"]) }
            _ = try await Sandbox.call("photon_doc_filter", ["doc": .string(doc), "layer": "Photo", "action": "add", "kind": "gaussian-blur"])
            let count = try #require(try layers().first { $0.name == "Photo" }).filters.count
            _ = try await Sandbox.call("photon_doc_filter", ["doc": .string(doc), "layer": "Photo", "action": "move", "kind": .string("\(count)"), "set": ["1"]])
            let all = try await Sandbox.call("photon_doc_filter", ["doc": .string(doc), "layer": "Photo"])["filters"]?.array
            #expect(all?.first { $0["kind"]?.string == "neural" }?["notice"]?.string?.contains("doc neural update") == true)

            let out = dir.appendingPathComponent("b").path
            let new = try await neural(["filter": "photo-restoration", "output": "new-document", "out": .string(out)])
            #expect(new["doc"]?.string == out + ".photon" && new["canvas"]?["width"]?.number == 40)
            await Self.refused("already exists") { try await neural(["filter": "photo-restoration", "output": "new-document", "out": .string(out)]) }
        }
    }
}
