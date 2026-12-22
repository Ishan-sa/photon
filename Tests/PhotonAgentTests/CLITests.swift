import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct CLITests {
    init() { _ = Sandbox.ready }

    @Test func argumentsMapOntoToolParameters() throws {
        let (t, a) = try CLI.parse(["add-layer", "p.jpg", "develop", "--params", #"{"exposure":0.5}"#, "--mask", "subject",
                                    "--mask=-luminance:0.8,1", "--invert-mask", "--opacity", "0.5", "--index", "0"])
        #expect(t.name == "add_layer")
        #expect(a == ["photo": "p.jpg", "kind": "develop", "params": #"{"exposure":0.5}"#, "mask": ["subject", "-luminance:0.8,1"],
                      "invert_mask": true, "opacity": 0.5, "index": 0])
        let (r, b) = try CLI.parse(["remove", "p.jpg", "--rect", "0.1,0.2,0.3,0.4", "--rect", "0,0,0.1,0.1", "--engine", "lama-local"])
        #expect(r.name == "remove_object")
        #expect(b["rects"] == ["0.1,0.2,0.3,0.4", "0,0,0.1,0.1"])
        let (_, c) = try CLI.parse(["update-layer", "p.jpg", "2", "--visible", "false"])
        #expect(c["visible"] == false && c["layer"] == 2)
        let (_, e) = try CLI.parse(["export", "a.jpg", "b.jpg", "--strip-location", "--long-edge", "2048"])
        #expect(e["paths"] == ["a.jpg", "b.jpg"] && e["strip_location"] == true && e["long_edge"] == 2048)
        let (_, w) = try CLI.parse(["auto-wb", "p.jpg", "--at", "0.5,0.5"])
        #expect(w["point"] == ["0.5,0.5"])
    }

    @Test func badCommandLinesAreRefused() {
        #expect(throws: AgentError.self) { try CLI.parse(["frobnicate"]) }
        #expect(throws: AgentError.self) { try CLI.parse(["info", "p.jpg", "--colour", "red"]) }
        #expect(throws: AgentError.self) { try CLI.parse(["info", "a.jpg", "b.jpg"]) }
        #expect(throws: AgentError.self) { try CLI.parse(["render", "p.jpg", "--long-edge"]) }
    }

    @Test func runPrintsJSONAndErrors() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }
        let box = Box()
        var code = await CLI.run(["set-settings", p.path, "--set", "exposure=0.3"], print: { box.out.append($0) }, error: { box.err.append($0) })
        #expect(code == 0)
        #expect(try JSON.parse(box.out.last ?? "")["settings"]?["light"]?["exposure"] == 0.3)
        code = await CLI.run(["get-settings", d.appendingPathComponent("missing.jpg").path], print: { box.out.append($0) }, error: { box.err.append($0) })
        #expect(code == 1)
        #expect(try JSON.parse(box.err.last ?? "")["error"]?.string?.contains("No file") == true)
        // render saves to a file when no --out is given
        code = await CLI.run(["render", p.path, "--long-edge", "32"], print: { box.out.append($0) }, error: { box.err.append($0) })
        #expect(code == 0)
        let path = try #require(try JSON.parse(box.out.last ?? "")["path"]?.string)
        #expect(FileManager.default.fileExists(atPath: path))
        // export keeps its human summary unless --json
        code = await CLI.run(["export", d.path, "--out", d.appendingPathComponent("x").path], print: { box.out.append($0) }, error: { box.err.append($0) })
        #expect(code == 0 && box.out.last?.contains("Done: 1 photos") == true)
    }

    @Test func everyToolHasACommandAndHelp() {
        #expect(Set(Tools.all.map(\.command)).count == Tools.all.count)
        #expect(Set(Tools.all.map(\.name)).count == Tools.all.count)
        for t in Tools.all {
            for p in t.positionals { #expect(t.properties[p] != nil, "\(t.name).\(p)") }
            for r in t.required { #expect(t.properties[r] != nil, "\(t.name).\(r)") }
            for (_, target) in t.aliases { #expect(t.properties[target] != nil, "\(t.name) alias → \(target)") }
        }
        #expect(CLI.help.contains("photon-cli remove <photo>"))
    }

    /// `--help` can be added to a command already typed: it shows the help and changes nothing.
    @Test func helpAnywhereInACommand() async throws {
        final class Box: @unchecked Sendable { var out: [String] = [], err: [String] = [] }
        func run(_ argv: String...) async -> (Int32, String) {
            let box = Box()
            let code = await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
            return (code, (box.out + box.err).joined(separator: "\n"))
        }
        let doc = Sandbox.dir().appendingPathComponent("new.photon")
        let crop = await run("doc", "crop", "--help"), add = await run("add-layer", "--help")
        #expect(crop.0 == 0 && crop.1.hasPrefix("photon-cli doc crop <doc>"))
        #expect(add.0 == 0 && add.1.hasPrefix("photon-cli add-layer"))
        #expect(await run("doc", "crop", "x.photon", "--help") == crop)
        #expect(await run("doc", "crop", "x.photon", "--rect", "0,0,5,5", "--help") == crop)
        #expect(await run("doc", "crop", "x.photon", "--rect", "--help") == crop)
        #expect(await run("doc", "crop", "x.photon", "-h") == crop)
        #expect(await run("doc", "help", "crop") == crop)
        #expect(await run("help", "doc", "crop") == crop)
        #expect(await run("help", "add-layer") == add)
        #expect(await run("add-layer", "p.jpg", "develop", "--params", "{}", "--help") == add)
        let made = await run("doc", "new", doc.path, "--width", "40", "--height", "30", "--help")
        #expect(made.0 == 0 && !FileManager.default.fileExists(atPath: doc.path), "asking for help makes nothing")
        // still a value after an option that takes one, and still an error for a command there isn't
        #expect(!CLI.asksForHelp(["add-layer", "p.jpg", "develop", "--name", "-h"], try #require(Tools.command("add-layer"))))
        #expect(!CLI.asksForHelp(["add-layer", "p.jpg", "develop", "--name=--help"], try #require(Tools.command("add-layer"))))
        #expect(await run("doc", "nope", "--help").0 == 1)
        #expect(await run("help", "nope").0 == 1)
    }
}
