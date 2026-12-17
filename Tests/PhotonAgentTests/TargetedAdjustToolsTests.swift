import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct TargetedAdjustToolsTests {
    init() { _ = Sandbox.ready }

    @Test func movesTheBandsOfTheColourAtThePoint() async throws {
        let d = Sandbox.dir()
        let photo = Sandbox.photo(d, "red.jpg", tint: (120, -60, -60))      // a reddish gradient
        let out = try await Tools.call("targeted_adjust", ["photo": .string(photo.path), "kind": "saturation", "at": "0.1,0.1", "amount": 20])
        let e = try #require(try Sidecar.load(for: photo))
        #expect(e.hsl.saturation[ColorBand.red.rawValue] > 10)
        #expect(e.hsl.saturation.reduce(0, +) == 20)
        #expect(out.json["kind"] == "saturation")
        // the tone curve: a dark spot moves the shadows or darks region, nothing else
        let dark = Sandbox.photo(d, "dark.jpg")
        _ = try await Tools.call("targeted_adjust", ["photo": .string(dark.path), "kind": "toneCurve", "at": [0.5, 0.5], "amount": -10])
        let t = try #require(try Sidecar.load(for: dark)).toneCurve
        #expect(t.shadows + t.darks == -10 && t.lights == 0 && t.highlights == 0)
        await #expect(throws: AgentError.self) {
            try await Tools.call("targeted_adjust", ["photo": .string(photo.path), "kind": "nope", "at": "0.1,0.1", "amount": 5])
        }
    }

    @Test func commandLineTakesPhotoThenKind() throws {
        let (t, a) = try CLI.parse(["target-adjust", "a.jpg", "hue", "--at", "0.2,0.3", "--amount", "-5"])
        #expect(t.name == "targeted_adjust" && a["photo"] == "a.jpg" && a["kind"] == "hue")
    }
}
