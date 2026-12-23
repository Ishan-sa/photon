import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `print`, from the command line and MCP.
@Suite(.serialized) struct PrintToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func printing() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot")
        PrintTools.store = ModuleTemplateStore<PrintLayout>(folder: dir.appendingPathComponent("templates"))
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        for n in ["a", "b", "c"] {
            try CIContext().writePNGRepresentation(of: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: shoot.appendingPathComponent(n + ".png"),
                                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let out = dir.appendingPathComponent("p.pdf"), low = #"{"resolution":72}"#
        var r = try await cli(["print", "pdf", shoot.path, "--out", out.path, "--paper", "a4 landscape", "--set", low])
        let box = CGPDFDocument(out as CFURL)?.page(at: 1)?.getBoxRect(.mediaBox)
        #expect(r["pages"] == 3 && abs((box?.width ?? 0) - 842) < 1 && abs((box?.height ?? 0) - 595) < 1)
        r = try await cli(["print", "pdf", shoot.path, "--out", out.path, "--template", "2x2 Cells", "--set", low])
        #expect(r["pages"] == 1 && r["pdf"]?.string != out.path)                                  // numbered, not over it
        r = try await cli(["print", "pdf", shoot.path, "--out", out.path, "--existing", "replace", "--package", "5x7,2.5x3.5*4", "--set", low])
        #expect(r["pages"] == 3 && r["pdf"]?.string == out.path && r["warning"] == nil)
        r = try await Sandbox.call("photon_print", ["action": "jpeg", "photos": [.string(shoot.appendingPathComponent("b.png").path)], "paper": "6x4", "set": ["resolution": 72]])
        #expect(r["pages"] == 1 && r["jpeg"]?.string?.hasSuffix("shoot Print.jpg") == true && r["paper"] == "6 x 4 in")
        r = try await cli(["print", "jpeg", shoot.path, "--set", low])
        #expect(r["folder"]?.string?.hasSuffix("shoot Print") == true)

        _ = try await cli(["print", "save", "--name", "Mine", "--template", "Triptych", "--paper", "8x10", "--set", #"{"stroke":true}"#])
        r = try await cli(["print", "show", "--name", "mine"])
        #expect(r["settings"]?["columns"] == 3 && r["settings"]?["stroke"] == true && r["settings"]?["paperHeight"] == 10 && r["builtIn"] == false)
        r = try await cli(["print", "templates"])
        #expect(r["templates"]?.array?.count == 14)

        for bad in [["pdf"], ["pdf", "/nope"], ["fly"], ["pdf", shoot.path, "--template", "None"], ["pdf", shoot.path, "--paper", "big"], ["pdf", shoot.path, "--paper", "0x4"],
                    ["pdf", shoot.path, "--package", "9x12"], ["pdf", shoot.path, "--package", "5x7*0"], ["pdf", shoot.path, "--package", "x"], ["pdf", shoot.path, "--quality", "0"],
                    ["pdf", shoot.path, "--set", #"{"x":1}"#], ["pdf", shoot.path, "--set", #"{"profile":"/nope.icc"}"#], ["save", "--name", "Triptych"], ["delete", "--name", "Triptych"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["print"] + bad) }
        }
    }
}
