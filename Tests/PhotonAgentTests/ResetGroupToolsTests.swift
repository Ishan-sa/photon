import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct ResetGroupToolsTests {
    init() { _ = Sandbox.ready }

    @Test func resetsOnlyTheGroup() async throws {
        let d = Sandbox.dir()
        let photo = Sandbox.photo(d, "a.jpg")
        var e = EditSettings()
        e.light.exposure = 1; e.light.shadows = 40; e.light.clarity = 30; e.detail.noiseLuminance = 20
        try Sidecar.save(e, for: photo)
        let out = try await Tools.call("reset_group", ["photo": .string(photo.path), "group": "tone"])
        #expect(out.json["changed"] == true)
        let after = try #require(try Sidecar.load(for: photo))
        #expect(after.light.exposure == 0 && after.light.shadows == 0)
        #expect(after.light.clarity == 30 && after.detail.noiseLuminance == 20)
        // a label works as well as the raw name; a second reset changes nothing
        _ = try await Tools.call("reset_group", ["photo": .string(photo.path), "group": "Noise Reduction"])
        #expect(try Sidecar.load(for: photo)?.detail.noiseLuminance == 0)
        let again = try await Tools.call("reset_group", ["photo": .string(photo.path), "group": "noiseReduction"])
        #expect(again.json["changed"] == false)
        await #expect(throws: AgentError.self) { try await Tools.call("reset_group", ["photo": .string(photo.path), "group": "nope"]) }
    }

    @Test func commandLineTakesPhotoThenGroup() throws {
        let (t, a) = try CLI.parse(["reset-group", "a.jpg", "presence"])
        #expect(t.name == "reset_group" && a["photo"] == "a.jpg" && a["group"] == "presence")
    }
}
