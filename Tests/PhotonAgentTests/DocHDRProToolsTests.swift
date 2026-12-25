import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc merge-hdr` and `doc hdr-presets`.
@Suite struct DocHDRProToolsTests {
    init() { _ = Sandbox.ready }
    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func mergesABracket() async throws {
        let dir = Sandbox.dir(), scene = dir.appendingPathComponent("scene.jpg"), out = dir.appendingPathComponent("room.photon")
        try PhotoMergeSynth.writeScene(to: scene, width: 480, height: 320)
        let b = try PhotoMergeSynth.bracket(from: scene, to: dir, maxEdge: nil, shift: false, movingObject: true)
        let files = b.urls.map(\.path), before = try b.urls.map { try Data(contentsOf: $0) }
        var r = try await cli(["doc", "merge-hdr", dir.appendingPathComponent("room").path] + files + ["--white-point", "2"])
        #expect(r["doc"]?.string == out.path && r["mode"] == "RGB/32")
        let evs = r["photos"]?.array?.compactMap { $0["ev"]?.number } ?? []
        #expect(evs.count == 3 && evs[1] == 0 && abs(evs[0] + 2) < 0.2 && abs(evs[2] - 2) < 0.2, "\(evs)")
        #expect(try DocumentPackage(directory: out).read().canvas.floatPreview?.exposure == -2)

        await #expect(throws: AgentError.self) { _ = try await cli(["doc", "merge-hdr", out.path] + files) }
        r = try await cli(["doc", "merge-hdr", out.path] + files + ["--replace", "--bits", "16", "--remove-ghosts", "--base", "1", "--preset", "Crisp Detail", "--shadow", "20"])
        #expect(r["mode"] == "RGB/16" && r["base"]?.string == b.urls[0].lastPathComponent && r["method"] == "Local Adaptation")
        r = try await cli(["doc", "merge-hdr", out.path] + files + ["--replace", "--bits", "8", "--remove-ghosts", "--base", b.urls[2].lastPathComponent, "--method", "equalize-histogram"])
        #expect(r["mode"] == "RGB/8" && r["base"]?.string == b.urls[2].lastPathComponent)
        #expect(try b.urls.map { try Data(contentsOf: $0) } == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".merge-hdr") })
    }

    @Test func refusals() async throws {
        let dir = Sandbox.dir(), scene = dir.appendingPathComponent("scene.jpg"), out = dir.appendingPathComponent("no.photon").path
        try PhotoMergeSynth.writeScene(to: scene, width: 240, height: 160)
        let f = try PhotoMergeSynth.bracket(from: scene, to: dir, evs: [0, 2], maxEdge: nil, shift: false, movingObject: false).urls.map(\.path)
        for bad in [[f[0]], f + ["--bits", "12"], f + ["--base", "1"], f + ["--remove-ghosts", "--base", "3"], f + ["--exposure", "1"], f + ["--bits", "8", "--white-point", "1"],
                    f + ["--bits", "8", "--preset", "nothing like it"], f + ["--white-point", "50"]] {
            await #expect(throws: AgentError.self, "\(bad)") { _ = try await cli(["doc", "merge-hdr", out] + bad) }
        }
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func presets() async throws {
        let name = "Test \(UUID().uuidString.prefix(6))"
        var r = try await cli(["doc", "hdr-presets"])
        #expect(r["presets"]?.array?.first?["name"] == "Default")
        r = try await cli(["doc", "hdr-presets", "save", name, "--detail", "80", "--shadow", "15"])
        let p = r["presets"]?.array?.first { $0["name"]?.string == name }
        #expect(p?["saved"] == true && p?["detail"] == 80 && p?["shadow"] == 15)
        r = try await cli(["doc", "hdr-presets", "delete", name])
        #expect(r["presets"]?.array?.contains { $0["name"]?.string == name } == false)
        for bad in [["save"], ["save", "Default"], ["delete", "Default"], ["delete", "nothing like it"], ["other"]] {
            await #expect(throws: AgentError.self, "\(bad)") { _ = try await cli(["doc", "hdr-presets"] + bad) }
        }
    }
}
