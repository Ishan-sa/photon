import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// auto-stack and merge-stacks from the command line and MCP.
@Suite struct StackToolsTests {
    init() { _ = Sandbox.ready }

    @Test func aListingFromBracketsToMergedPhotos() async throws {
        let d = Sandbox.dir()
        // two rooms shot back to back, 1 s between frames: time alone makes one stack of them
        for (k, seed) in [11, 23].enumerated() {
            let scene = Sandbox.dir().appendingPathComponent("scene.jpg")
            try PhotoMergeSynth.writeScene(to: scene, width: 480, height: 320, seed: UInt64(seed))
            _ = try PhotoMergeSynth.bracket(from: scene, to: d, name: "room\(k)", evs: [-2, 0, 2], maxEdge: nil, shift: false, movingObject: false, startSecond: k * 3)
        }
        Sandbox.photo(d, "single.jpg")
        let time = try await Sandbox.call("photon_auto_stack", ["folder": .string(d.path), "seconds": 60, "dry_run": true])
        #expect(time["summary"]?.string == "1 stack, 1 unstacked" && time["dryRun"] == true)
        #expect(Sidecar.metadata(for: d.appendingPathComponent("room0-1.jpg"))?.stack == nil)
        let out = try await Sandbox.call("photon_auto_stack", ["folder": .string(d.path), "by": "bracket"])
        #expect(out["summary"]?.string == "2 stacks, 1 unstacked", "\(out.serialized())")
        #expect(out["stacks"]?.array?.first?["top"]?.string == "room0-2.jpg")
        #expect(Sidecar.metadata(for: d.appendingPathComponent("room1-2.jpg"))?.stack?.top == true)

        // one named photo is its whole stack
        let one = try await Sandbox.call("photon_merge_stacks", ["paths": [.string(d.appendingPathComponent("room1-3.jpg").path)], "deghost": "low"])
        #expect(one["stacks"]?.number == 1 && one["merged"]?.number == 1)
        let all = try await Sandbox.call("photon_merge_stacks", ["paths": [.string(d.path)]])
        #expect(all["summary"]?.string == "1 stack merged, 1 already merged", "\(all.serialized())")
        #expect(Sidecar.metadata(for: d.appendingPathComponent("room0-1-HDR.dng"))?.stack?.top == true)
        // stacking again leaves the merged ones as they are
        let again = try await Sandbox.call("photon_auto_stack", ["folder": .string(d.path), "by": "bracket"])
        #expect(again["kept"]?.number == 2 && again["replaced"]?.number == 0 && again["summary"]?.string == "2 stacks, 1 unstacked")
    }

    @Test func refusesWhatMakesNoSense() async throws {
        let d = Sandbox.dir()
        Sandbox.photo(d, "a.jpg")
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_auto_stack", ["folder": .string(d.path), "seconds": 4000]) }
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_auto_stack", ["folder": .string(d.path), "by": "colour"]) }
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_merge_stacks", ["paths": [.string(d.path)]]) }
    }
}
