import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `web`, from the command line and MCP.
@Suite(.serialized) struct WebToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func web() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot")
        WebTools.store = WebTemplateStore(folder: dir.appendingPathComponent("templates"))
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        for n in ["a", "b"] {
            try CIContext().writePNGRepresentation(of: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: shoot.appendingPathComponent(n + ".png"),
                                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        var r = try await cli(["web", "export", shoot.path, "--template", "Track Gallery", "--set", #"{"siteTitle":"12 Maple St"}"#])
        #expect(r["photos"] == 2 && r["folder"]?.string?.hasSuffix("shoot Web") == true)
        let html = try String(contentsOfFile: r["page"]?.string ?? "", encoding: .utf8)
        #expect(html.contains("<body class=\"track\">") && html.contains("12 Maple St") && html.contains("images/large/b.jpg"))
        r = try await Sandbox.call("photon_web", ["action": "export", "photos": [.string(shoot.appendingPathComponent("b.png").path)], "out": .string(dir.appendingPathComponent("shoot Web").path)])
        #expect(r["photos"] == 1 && r["folder"]?.string?.hasSuffix("shoot Web 2") == true)

        _ = try await cli(["web", "save", "--name", "Mine", "--template", "Square Gallery", "--set", #"{"quality":70}"#])
        r = try await cli(["web", "show", "--name", "mine"])
        #expect(r["settings"]?["quality"] == 70 && r["settings"]?["style"] == "square" && r["builtIn"] == false)
        r = try await cli(["web", "templates"])
        #expect(r["templates"]?.array?.count == 5)

        for bad in [["export"], ["export", "/nope"], ["fly"], ["export", shoot.path, "--template", "None"], ["export", shoot.path, "--set", #"{"x":1}"#], ["export", shoot.path, "--set", #"{"link":"javascript:x"}"#],
                    ["save", "--name", "Grid Gallery"], ["delete", "--name", "Grid Gallery"], ["show", "--name", "No"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["web"] + bad) }
        }
    }
}
