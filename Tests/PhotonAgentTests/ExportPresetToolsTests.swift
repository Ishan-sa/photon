import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// export with presets, templates and the dialog's other settings, and export-presets.
@Suite(.serialized) struct ExportPresetToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }
    private func cli(_ argv: [String], _ box: Box) async -> Int32 { await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) }) }
    private func names(_ j: JSON?) -> [String] { j?["results"]?.array?.compactMap { $0["name"]?.string } ?? [] }

    @Test func severalPresetsFromTheCommandLine() async throws {
        let d = Sandbox.dir(), box = Box()
        Sandbox.photo(d, "a.jpg"); Sandbox.photo(d, "b.jpg")
        #expect(await cli(["export", d.path, "--preset", "MLS and Portals (2048 px)", "--preset", "print, full size", "--name-template", "{text}-{seq:2}", "--name-text", "Maple", "--json"], box) == 0, "\(box.err)")
        let out = try JSON.parse(box.out.last!), each = try #require(out["presets"]?.array)
        #expect(out["count"]?.number == 4 && out["failed"]?.number == 0)
        #expect(each.map { ($0["folder"]?.string ?? "").components(separatedBy: "/").suffix(2).joined(separator: "/") } == ["Exports/MLS", "Exports/Print"])
        #expect(names(each[0]) == ["Maple-01.jpg", "Maple-02.jpg"])
        // again: numbered, nothing replaced
        #expect(await cli(["export", d.path + "/a.jpg", "--preset", "MLS and Portals (2048 px)", "--json"], box) == 0)
        #expect(await cli(["export", d.path + "/a.jpg", "--preset", "MLS and Portals (2048 px)", "--json"], box) == 0)
        #expect(names(try JSON.parse(box.out.last!)["presets"]?.array?.first) == ["a 2.jpg"])
        #expect(await cli(["export", d.path + "/a.jpg", "--preset", "Website (1920 px)"], box) == 0)
        #expect(box.out.last!.contains("Website (1920 px)") && box.out.last!.contains("Done: 1 photos -> "))
        // out: theirs go in it
        let o = Sandbox.dir()
        let r = try await Sandbox.call("export", ["paths": [.string(d.path + "/a.jpg")], "preset": "Website (1920 px)", "out": .string(o.path)])
        #expect(r["presets"]?.array?.first?["folder"]?.string?.hasSuffix(o.lastPathComponent + "/Exports/Web") == true)
        #expect(await cli(["export", d.path, "--preset", "Nope"], box) != 0)
        #expect(box.err.joined().contains("Website (1920 px)"))
    }

    @Test func theDialogsSettingsAsArguments() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "IMG_7.jpg", w: 300, h: 200)
        let r = try await Sandbox.call("export", ["paths": [.string(a.path)], "percent": 50, "name_template": "{number}-{size}-{seq}", "start_number": 5, "sharpen_for": "matte", "sharpen_amount": "high",
                                                  "metadata": "copyrightonly", "remove_people": true, "resolution": 240])
        #expect(names(r) == ["7-150x100-5.jpg"], "\(r.serialized())")
        #expect(try await Sandbox.call("export", ["paths": [.string(a.path)], "megapixels": 0.24, "enlarge": true])["results"]?.array?.first?["width"]?.number == 600)
        #expect(try await Sandbox.call("export", ["paths": [.string(a.path)], "fit": "90x90"])["results"]?.array?.first?["height"]?.number == 60)
        for bad: JSON in [["percent": 50, "long_edge": 100], ["fit": "12"], ["name_template": "{what}"], ["name_text": "x"], ["sharpen_amount": "high"], ["metadata": "none"], ["megapixels": 0]] {
            var args = bad.object!; args["paths"] = [.string(a.path)]
            await #expect(throws: AgentError.self, "\(bad.serialized())") { try await Sandbox.call("export", .object(args)) }
        }
    }

    @Test func presetsFromStartToEnd() async throws {
        let d = Sandbox.dir()
        let made = try await Sandbox.call("photon_export_presets", ["action": "save", "name": "Client", "from": "Website (1920 px)", "set": ["quality": 66, "naming": ["pattern": "{text}-{seq}", "text": "C", "start": 1]], "subfolder": "Web/Client"])
        #expect(made["options"]?["quality"]?.number == 66 && made["options"]?["resizeValue"]?.number == 1920 && made["subfolder"]?.string == "Web/Client")
        let list = try await Sandbox.call("photon_export_presets", [:])
        #expect(list["presets"]?.array?.count == ExportPreset.builtIns.count + 1)
        // changed, keeping the rest
        #expect(try await Sandbox.call("photon_export_presets", ["action": "save", "name": "client", "set": ["quality": 70]])["options"]?["naming"]?["text"]?.string == "C")
        let f = d.appendingPathComponent("c.photonexport").path
        _ = try await Sandbox.call("photon_export_presets", ["action": "export", "name": "Client", "file": .string(f)])
        #expect(try await Sandbox.call("photon_export_presets", ["action": "import", "file": .string(f)])["name"]?.string == "Client 2")
        #expect(try await Sandbox.call("photon_export_presets", ["action": "rename", "name": "Client 2", "to": "Agent"])["name"]?.string == "Agent")
        for n in ["Client", "Agent"] { _ = try await Sandbox.call("photon_export_presets", ["action": "remove", "name": .string(n)]) }
        for bad: JSON in [["action": "remove", "name": "Print, Full Size"], ["action": "save", "name": "Print, Full Size"], ["action": "save", "name": "X", "set": ["qualty": 5]],
                          ["action": "save", "name": "X", "set": ["format": "bmp"]], ["action": "export", "name": "Print, Full Size", "file": .string(f)], ["action": "fly"]] {
            await #expect(throws: AgentError.self, "\(bad.serialized())") { try await Sandbox.call("photon_export_presets", bad) }
        }
        #expect(try await Sandbox.call("photon_export_presets", [:])["presets"]?.array?.count == ExportPreset.builtIns.count)
    }
}
