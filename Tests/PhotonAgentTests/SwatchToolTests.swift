import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite(.serialized, .sharedLibraries) struct SwatchToolTests {
    private func groups(_ j: JSON) -> [String] { j["groups"]?.array?.compactMap { $0["name"]?.string } ?? [] }

    @Test func swatches() async throws {
        let dir = Sandbox.dir()
        try SwatchLibrary.shared.change { $0 = .standard }
        var j = try await Sandbox.call("photon_swatches", [:])
        #expect(groups(j) == ["Pure", "Light", "Pastel", "Dark", "Grays"])
        #expect(j["groups"]?.array?.first?["swatches"]?.array?.first?["color"]?.string == "#FF0000")

        j = try await Sandbox.call("photon_swatches", ["action": "add", "name": "Brand Blue", "color": "#1463ff", "group": "Client"])
        #expect(j["added"]?["color"]?.string == "#1463FF" && groups(j).last == "Client")
        _ = try await Sandbox.call("photon_swatches", ["action": "add", "name": "Ink", "color": "black"])
        _ = try await Sandbox.call("photon_swatches", ["action": "move", "name": "ink", "group": "client", "before": "brand blue"])
        #expect(SwatchLibrary.shared.sheet.groups.last?.swatches.map(\.name) == ["Ink", "Brand Blue"])

        // out and in again, both formats
        for ext in ["ase", "aco"] {
            let f = dir.appendingPathComponent("client." + ext).path
            j = try await Sandbox.call("photon_swatches", ["action": "export", "name": .string(f), "group": "Client"])
            #expect(j["exported"]?.number == 2)
            j = try await Sandbox.call("photon_swatches", ["action": "import", "name": .string(f)])
            #expect(j["imported"]?.number == 2 && groups(j).last == (ext == "ase" ? "Client" : "client"))
        }
        // a CMYK swatch keeps its inks, through a file too, and says them as `color` takes them
        _ = try await Sandbox.call("photon_swatches", ["action": "add", "name": "Press Black", "color": "cmyk(0/0/0/100)", "group": "Press"])
        let press = dir.appendingPathComponent("press.ase").path
        _ = try await Sandbox.call("photon_swatches", ["action": "export", "name": .string(press), "group": "Press"])
        _ = try await Sandbox.call("photon_swatches", ["action": "delete", "group": "Press"])
        _ = try await Sandbox.call("photon_swatches", ["action": "import", "name": .string(press)])
        j = try await Sandbox.call("photon_swatches", ["action": "list", "group": "Press"])
        #expect(j["groups"]?.array?.first?["swatches"]?.array?.first?["cmyk"]?.string == "cmyk(0/0/0/100)")
        _ = try await Sandbox.call("photon_swatches", ["action": "delete", "group": "Press"])
        // three groups have one now: the group or the id says which
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_swatches", ["action": "delete", "name": "Ink"]) }
        let id = SwatchLibrary.shared.sheet.groups.last!.swatches[0].id.uuidString
        _ = try await Sandbox.call("photon_swatches", ["action": "delete", "name": .string(id)])
        _ = try await Sandbox.call("photon_swatches", ["action": "rename", "group": "Client", "to": "Acme"])
        #expect(SwatchLibrary.shared.sheet.groups.map(\.name).suffix(3) == ["Acme", "Client", "client"])
        _ = try await Sandbox.call("photon_swatches", ["action": "delete", "group": "Acme"])
        #expect(!SwatchLibrary.shared.sheet.groups.contains { $0.name == "Acme" })

        // what can't be done says so
        let bad = dir.appendingPathComponent("bad.aco")
        try Data([0, 1, 0, 9]).write(to: bad)
        let before = SwatchLibrary.shared.sheet
        await #expect(throws: (any Error).self) { try await Sandbox.call("photon_swatches", ["action": "import", "name": .string(bad.path)]) }
        for a: JSON in [["action": "add", "name": "x"], ["action": "add", "name": "x", "color": "blueish"], ["action": "export", "name": "/tmp/x.txt"],
                        ["action": "delete"], ["action": "paint"], ["action": "list", "group": "nope"], ["action": "new-group", "name": "Pure"]] {
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_swatches", a) }
        }
        #expect(SwatchLibrary.shared.sheet == before)
    }

    @Test func gradientGroups() async throws {
        _ = Sandbox.dir()
        try GradientPresetLibrary.shared.add(GradientPreset("Tool Test", GradientFill()))
        var j = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "move", "name": "Tool Test", "group": "Tools"])
        #expect(j["groups"]?.array?.contains { $0["name"]?.string == "Tools" && $0["gradients"]?.array?.count == 1 } == true)
        j = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "rename", "group": "tools", "to": "More"])
        #expect(groups(j).contains("More") && !groups(j).contains("Tools"))
        _ = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "delete", "group": "More"])
        #expect(!GradientPresetLibrary.shared.saved.contains { $0.name == "Tool Test" })
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_library", ["kind": "pattern", "action": "move", "name": "x", "group": "y"]) }
    }
}
