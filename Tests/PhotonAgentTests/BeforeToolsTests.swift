import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct BeforeToolsTests {
    init() { _ = Sandbox.ready }

    @Test func copiesSwapsAndResetsTheBeforeState() async throws {
        let d = Sandbox.dir()
        let photo = Sandbox.photo(d, "a.jpg")
        var e = EditSettings(); e.light.exposure = 1
        try Sidecar.save(e, for: photo)
        var out = try await Tools.call("photon_before", ["photo": .string(photo.path)])
        #expect(out.json["beforeIsDefault"] == true)
        out = try await Tools.call("photon_before", ["photo": .string(photo.path), "action": "copy-after"])
        #expect(out.json["beforeExposure"]?.number == 1)
        // a later edit keeps the Before
        e.light.exposure = -0.5
        try Sidecar.save(e, for: photo)
        #expect(Sidecar.before(for: photo)?.light.exposure == 1)
        _ = try await Tools.call("photon_before", ["photo": .string(photo.path), "action": "swap"])
        #expect(try Sidecar.load(for: photo)?.light.exposure == 1 && Sidecar.before(for: photo)?.light.exposure == -0.5)
        _ = try await Tools.call("photon_before", ["photo": .string(photo.path), "action": "copy-to-after"])
        #expect(try Sidecar.load(for: photo)?.light.exposure == -0.5)
        _ = try await Tools.call("photon_before", ["photo": .string(photo.path), "action": "reset"])
        #expect(Sidecar.before(for: photo) == nil)
        // with the edits reset too, the sidecar goes
        try Sidecar.save(EditSettings(), for: photo)
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
        let (t, a) = try CLI.parse(["before", "a.jpg", "swap"])
        #expect(t.name == "photon_before" && a["action"] == "swap")
    }
}
