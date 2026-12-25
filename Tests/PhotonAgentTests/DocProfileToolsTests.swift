import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc convert-profile` / `doc assign-profile` and their MCP tools.
@Suite struct DocProfileToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    @Test func convertAndAssign() async throws {
        let url = Sandbox.dir().appendingPathComponent("profile.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "40", "--height", "30", "--background", "#804080", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#336699", "--name", "Blue"])

        // no profile: shows it
        var r = try await cli(["doc", "convert-profile", url.path])
        #expect(r["after"]?["profile"] == "sRGB" && r["after"]?["name"] == "sRGB IEC61966-2.1")

        r = try await cli(["doc", "convert-profile", url.path, "Adobe RGB (1998)", "--intent", "perceptual"])
        #expect(r["before"]?["profile"] == "sRGB" && r["after"]?["profile"] == "adobeRGB" && r["intent"] == "perceptual")
        let converted = try read(url)
        #expect(converted.canvas.colorSpace == .adobeRGB && converted.layers.count == 2)

        r = try await Sandbox.call("photon_doc_convert_profile", ["doc": .string(url.path), "profile": "displayP3", "flatten": true])
        var d = try read(url)
        #expect(d.canvas.colorSpace == .displayP3 && d.layers.count == 1 && d.layers[0].isBackground)
        #expect(r["flattened"] == true)

        r = try await cli(["doc", "assign-profile", url.path, "prophoto"])
        d = try read(url)
        #expect(d.canvas.colorSpace == .proPhotoRGB && r["after"]?["name"] == "ProPhoto RGB")
        _ = try await Sandbox.call("photon_doc_assign_profile", ["doc": .string(url.path), "profile": "sRGB"])
        #expect(try read(url).canvas.colorSpace == .sRGB)

        await #expect(throws: AgentError.self) { try await cli(["doc", "convert-profile", url.path, "no such profile"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "convert-profile", url.path, "sRGB", "--intent", "vivid"]) }
        r = try await cli(["doc", "convert-profile", url.path, "cmyk"])
        #expect(try read(url).canvas.isCMYK && r["after"]?["name"]?.string == InkProfile.working.name, "the working CMYK profile")
    }

    @Test func newDocumentsTakeTheNewProfiles() async throws {
        let url = Sandbox.dir().appendingPathComponent("wide.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "20", "--height", "20", "--color-space", "proPhotoRGB", "--replace"])
        #expect(try read(url).canvas.colorSpace == .proPhotoRGB)
    }
}
