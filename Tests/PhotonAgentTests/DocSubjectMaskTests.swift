import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc mask … subject` and the photo commands that bring subject masks (set_settings,
/// apply_preset) run Select Subject's engine: Photon's setting or `subject_engine`, with the
/// app's fallback chain and a notice. Every test runs in its own engine scope with the fake
/// server (no network, no Keychain). In SubjectToolsTests' serialized suite: they share its fake server.
extension SubjectToolsTests {
    func docCLI(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    /// A document with a Curves layer over a white background.
    func newSubjectDoc() async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("s.photon")
        _ = try await docCLI(["doc", "new", url.path, "--width", "80", "--height", "60", "--background", "white"])
        _ = try await docCLI(["doc", "add-layer", url.path, "--adjustment", "curves"])
        return url
    }

    func curvesMask(_ url: URL) throws -> LayerMask {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.name == "Curves 1" }?.mask)
    }

    @Test func appleVisionKeepsTheRecipeLive() async throws {
        let url = try await newSubjectDoc()
        let r = try await docCLI(["doc", "mask", url.path, "Curves 1", "subject"])
        #expect(r["subjectEngine"] == "vision")
        #expect(r["layer"]?["mask"]?["spec"] == "subject")
        #expect(try curvesMask(url).mask.items.first?.shape == .subject)
        #expect(SubjectStub.count == 0)
    }

    @Test func theSettingsCloudEngineIsFrozenWithItsRecipe() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"      // auto → Cloud ▸ your own server
        SubjectStub.reply = (200, SubjectToolsTests.serverMask())
        let url = try await newSubjectDoc()
        let r = try await docCLI(["doc", "mask", url.path, "Curves 1", "subject", "-luminance:0.9,1"])
        #expect(r["subjectEngine"] == "custom" && r["subjectNote"] == nil)
        #expect(SubjectStub.count == 1)
        #expect(r["layer"]?["mask"]?["spec"] == "subject (frozen) -luminance:0.9,1,0.1")
        let m = try curvesMask(url)
        guard case .raster(let id) = m.mask.items[0].shape else { Issue.record("not frozen"); return }
        #expect(m.recipes[id] == .subject)
        #expect(m.mask.items[1].shape == .luminance(lo: 0.9, hi: 1, feather: 0.1))
        // the frozen raster is the server's mask: white on the left half
        let img = try #require(DocumentPackage(directory: url).maskImage(id))
        let cg = try #require(AIMasks.ctx.createCGImage(img, from: img.extent))
        let g = SubjectEngines.greyBytesOf(cg), w = cg.width, row = cg.height / 2 * w
        #expect(g[row + 2] > 200 && g[row + w - 3] < 50)
        // a background mask reads the same subject, inverted
        let b = try await docCLI(["doc", "mask", url.path, "Curves 1", "background", "--subject-engine", "custom"])
        #expect(b["subjectEngine"] == "custom" && b["layer"]?["mask"]?["spec"] == "background (frozen)")
    }

    @Test func aFailingCloudEngineFallsBackAndSaysWhy() async throws {
        SubjectCloudService.leonardo.key = "bad-key"
        SubjectStub.reply = (401, try JSONSerialization.data(withJSONObject: ["error": ["message": "Invalid API key"]]))
        let url = try await newSubjectDoc()
        let r = try await docCLI(["doc", "mask", url.path, "Curves 1", "subject", "--subject-engine", "cloud"])
        #expect(r["subjectEngine"] == "vision")
        let note = try #require(r["subjectNote"]?.string)
        #expect(note.contains("Leonardo") && note.contains("401") && note.contains("Apple Vision"))
        #expect(try curvesMask(url).mask.items.count == 1)                          // the mask is there either way
    }

    @Test func theModelThatIsntInstalledFallsBackToVisionWithANote() async throws {
        let url = try await newSubjectDoc()
        let r = try await docCLI(["doc", "mask", url.path, "Curves 1", "subject", "--subject-engine", "model"])
        #expect(r["subjectEngine"] == "vision")
        #expect(r["subjectNote"]?.string?.contains("isn't installed") == true)
        #expect(SubjectStub.count == 0)
    }

    @Test func anEngineNamedForAnExistingMaskRunsItAgain() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        SubjectStub.reply = (200, SubjectToolsTests.serverMask())
        let url = try await newSubjectDoc()
        _ = try await docCLI(["doc", "mask", url.path, "Curves 1", "subject"])
        #expect(SubjectStub.count == 1)
        // naming Apple Vision puts the live recipe back
        let v = try await docCLI(["doc", "mask", url.path, "Curves 1", "--subject-engine", "vision"])
        #expect(v["subjectEngine"] == "vision" && v["layer"]?["mask"]?["spec"] == "subject")
        #expect(try curvesMask(url).recipes.isEmpty)
        // and a cloud engine freezes it again
        let c = try await docCLI(["doc", "mask", url.path, "Curves 1", "--subject-engine", "custom"])
        #expect(c["subjectEngine"] == "custom" && c["layer"]?["mask"]?["spec"] == "subject (frozen)")
        #expect(SubjectStub.count == 2)
        // masks that don't read the subject never run one
        let n = try await docCLI(["doc", "mask", url.path, "Curves 1", "linear:0,0,0,1", "--subject-engine", "custom"])
        #expect(n["subjectEngine"] == nil && SubjectStub.count == 2)
    }

    @Test func setSettingsWithASubjectMaskUsesTheEngine() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        SubjectStub.reply = (200, SubjectToolsTests.serverMask())
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        // a change that brings no subject mask runs nothing
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["light.exposure=0.3"]])
        #expect(SubjectStub.count == 0)
        var layer = Layer(Adjustment.Kind.develop.defaultAdjustment, name: "Pop")
        layer.mask = Mask(base: 0, items: [MaskItem(.add, .subject)])
        let j = try await Sandbox.call("set_settings", ["photo": .string(p.path), "patch": ["layers": try JSON(encoding: [layer])]])
        #expect(j["subjectEngine"] == "custom")
        #expect(SubjectStub.count == 1)
        // the next change reuses the subject kept for the photo
        let k = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["light.exposure=0.1"]])
        #expect(k["subjectEngine"] == nil && SubjectStub.count == 1)
    }

    @Test func mcpListsTheSubjectOptionOnDocMask() async throws {
        let s = MCPServer()
        guard let line = await s.handle(JSON.object(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]).serialized()) else { Issue.record("no reply"); return }
        let tools = try #require(try JSON.parse(line)["result"]?["tools"]?.array)
        for name in ["photon_doc_mask", "set_settings", "apply_preset"] {
            let t = try #require(tools.first { $0["name"]?.string == name })
            #expect(t["inputSchema"]?["properties"]?["subject_engine"]?["enum"]?.array?.contains("model") == true)
        }
        #expect(try CLI.parse(["doc", "mask", "a.photon", "L", "subject", "--subject-engine", "cloud"]).1["subject_engine"] == "cloud")
    }
}
