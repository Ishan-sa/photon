import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli plugins, and a plug-in as a Smart Filter of `doc filter`.
@Suite struct PlugInToolsTests {
    static func plugIn(_ dir: URL, version: String = "1.0", source: String = "float4 filter() { float4 c = pixel(0, 0); return float4(mix(c.rgb, 1 - c.rgb, amount / 100), c.a); }") throws -> URL {
        let u = dir.appendingPathComponent("negative-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        try Data(#"{"format": 1, "identifier": "test.negative", "name": "Negative", "version": "\#(version)", "kind": "filter", "file": "n.metal", "parameters": [{"key": "amount", "label": "Amount", "default": 100, "unit": "%"}]}"#.utf8).write(to: u.appendingPathComponent("plugin.json"))
        try Data(source.utf8).write(to: u.appendingPathComponent("n.metal"))
        return u
    }

    @Test func fromInstallToADocumentAndBack() async throws {
        let dir = Sandbox.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        try await PlugInLibrary.$override.withValue(PlugInLibrary(support: dir.appendingPathComponent("support"))) {
            #expect(try await Sandbox.call("photon_plugins", [:])["plugins"]?.array?.isEmpty == true)
            let made = try Self.plugIn(dir)
            #expect(try await Sandbox.call("photon_plugins", ["action": "check", "plugin": .string(made.path)])["ok"]?.bool == true)
            #expect(try await Sandbox.call("photon_plugins", ["action": "list"])["plugins"]?.array?.isEmpty == true, "check installs nothing")
            let r = try await Sandbox.call("photon_plugins", ["action": "install", "plugin": .string(made.path)])
            #expect(r["on"]?.bool == false && r["identifier"]?.string == "test.negative" && r["settings"]?.array?.first?["key"]?.string == "amount")

            let doc = dir.appendingPathComponent("a.photon").path
            _ = try await Sandbox.call("photon_doc_new", ["doc": .string(doc), "width": 40, "height": 30])
            func filter(_ a: [String: JSON]) async throws -> JSON { try await Sandbox.call("photon_doc_filter", .object(a.merging(["doc": .string(doc), "layer": "Background"]) { a, _ in a })) }
            // off: refused, with what to do
            do { _ = try await filter(["action": "add", "kind": "test.negative"]); Issue.record("an off plug-in ran") } catch { #expect("\(error)".contains("turned off") || error.localizedDescription.contains("turned off")) }
            _ = try await Sandbox.call("photon_plugins", ["action": "on", "plugin": "Negative"])
            let f = try await filter(["action": "add", "kind": "negative", "set": ["amount=60"]])["filters"]?.array?.first
            #expect(f?["label"]?.string == "Negative" && f?["plugin"]?["version"]?.string == "1.0" && f?["plugin"]?["runs"]?.bool == true && f?["values"]?["amount"]?.string?.hasPrefix("60") == true)
            await #expect(throws: AgentError.self) { try await filter(["action": "set", "kind": "1", "set": ["wobble=1"]]) }
            // its picture is kept for the day it's gone
            let kept = try FileManager.default.contentsOfDirectory(atPath: doc + "/filters")
            #expect(kept.contains { $0.hasSuffix(".png") })

            // a newer version waits to be asked
            #expect(try await Sandbox.call("photon_plugins", ["action": "install", "plugin": .string(Self.plugIn(dir, version: "1.1").path), "on": true])["replaced"]?.string == "1.0")
            #expect(try await filter(["action": "list"])["filters"]?.array?.first?["plugin"]?["cantRun"]?.string?.contains("1.1") == true)
            let up = try await filter(["action": "set", "kind": "1", "set": ["update=on"]])["filters"]?.array?.first
            #expect(up?["plugin"]?["version"]?.string == "1.1" && up?["values"]?["amount"]?.string?.hasPrefix("60") == true)

            #expect(try await Sandbox.call("photon_plugins", ["action": "remove", "plugin": "test.negative"])["removed"]?.string == "test.negative")
            #expect(try await filter(["action": "list"])["filters"]?.array?.first?["plugin"]?["cantRun"]?.string?.contains("isn't installed") == true)
            await #expect(throws: AgentError.self) { try await filter(["action": "add", "kind": "test.negative"]) }
            // refused outright, and nothing is left behind
            let bad = try Self.plugIn(dir, source: "float4 filter() { while (true) { } }")
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_plugins", ["action": "install", "plugin": .string(bad.path), "on": true]) }
            #expect(try await Sandbox.call("photon_plugins", [:])["plugins"]?.array?.isEmpty == true)
        }
    }
}
