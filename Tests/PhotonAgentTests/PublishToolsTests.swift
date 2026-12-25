import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `publish`, from the command line and MCP: a service set up, filled, published and changed.
@Suite(.serialized) struct PublishToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func ls(_ u: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }

    @Test func publish() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot"), site = dir.appendingPathComponent("site"), bin = dir.appendingPathComponent("bin")
        for d in [shoot, bin] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        Publisher.discard = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString)) }
        for n in ["a", "b"] {
            try CIContext().writePNGRepresentation(of: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: shoot.appendingPathComponent(n + ".png"),
                                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let a = shoot.appendingPathComponent("a.png").path, name = "Site \(UUID().uuidString.prefix(6))"
        var r = try await cli(["publish", "add-service", name, "--out", site.path, "--format", "png", "--long-edge", "30"])
        #expect(r["service"]?.string == name && r["folders"]?.array?.count == 1)
        r = try await cli(["publish", "create", "Maple", shoot.path, "--service", name])
        #expect(r["new"]?.array?.count == 2 && r["published"] == 0)
        r = try await cli(["publish", "run", "Maple", "--service", name])
        #expect(r["failed"] == 0 && r["published"]?.array?.first?["added"] == 2 && ls(site.appendingPathComponent("Maple")) == ["a.png", "b.png"])
        #expect(CGImageSourceCreateWithURL(site.appendingPathComponent("Maple/a.png") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 30)

        _ = try await cli(["set-settings", a, "--set", "light.exposure=1"])
        r = try await cli(["publish", "status", "Maple", "--service", name])
        #expect(r["modified"]?.array?.count == 1 && r["published"] == 1)
        r = try await cli(["publish", "mark", "Maple", a, "--service", name])
        #expect(r["marked"] == 1 && r["published"] == 2)
        r = try await cli(["publish", "mark", "Maple", a, "--service", name, "--current", "false"])
        #expect(r["modified"]?.array?.count == 1)
        r = try await cli(["publish", "remove", "Maple", a, "--service", name])
        #expect(r["taken_out"] == 1 && r["to_remove"]?.array == ["a.png"])
        // b was moved in the Finder: found again, still published
        let there = dir.appendingPathComponent("there")
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: shoot.appendingPathComponent("b.png"), to: there.appendingPathComponent("b.png"))
        r = try await cli(["publish", "status", "Maple", "--service", name])
        #expect(r["missing"]?.array?.count == 1 && r["to_remove"]?.array == ["a.png"])
        r = try await cli(["publish", "locate", "Maple", "--to", there.path, "--service", name])
        #expect(r["found"] == 1 && r["published"] == 1 && r["missing"] == nil)
        r = try await cli(["publish", "rename", "Maple", "--to", "Oak", "--service", name])
        r = try await cli(["publish", "run", "--service", name])
        #expect(ls(site.appendingPathComponent("Oak")) == ["b.png"] && ls(bin).count == 1 && FileManager.default.fileExists(atPath: a))

        r = try await cli(["publish", "create", "Best", "--service", name, "--kind", "smart", "--rules", "rating >= 5"])
        #expect(r["kind"] == "smart" && r["rules"]?.string?.isEmpty == false)
        r = try await cli(["publish", "create", "2027", "--service", name, "--kind", "set"])
        r = try await Sandbox.call("photon_publish", ["action": "move", "name": "Oak", "set": "2027", "service": .string(name)])
        #expect(r["name"] == "2027/Oak")
        r = try await cli(["publish", "edit-service", name, "--quality", "70", "--to", name + "x"])
        #expect(r["service"]?.string == name + "x")
        r = try await cli(["publish", "list", "--service", name + "x"])
        #expect(r["services"]?.array?.first?["folders"]?.array?.count == 4)
        r = try await cli(["publish", "delete", "2027", "--service", name + "x"])
        #expect(r["files_to_trash"] == 1 && ls(site).filter { $0 != "Photos" }.isEmpty)

        for bad in [["run", "Nope"], ["add-service", name + "x", "--out", site.path], ["add-service", "Other"], ["create", "X", "--service", "Nope"], ["create", "X", "--service", name + "x", "--kind", "smart"],
                    ["add", "Best", a, "--service", name + "x"], ["fly"], ["edit-service", name + "x", "--format", "pdf"], ["rename", "Best", "--service", name + "x"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["publish"] + bad) }
        }
        _ = try await cli(["publish", "remove-service", name + "x"])
        #expect(PublishStore().load().find(name + "x") == nil)
    }
}
