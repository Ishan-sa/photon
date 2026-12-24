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

        // which part of a photo its cell shows
        let two = dir.appendingPathComponent("two"), pic = dir.appendingPathComponent("two.jpg")
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        try CIContext().writePNGRepresentation(of: CIImage(color: .blue).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100)).composited(over: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))),
                                               to: two.appendingPathComponent("rb.png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        func shown(_ argv: [String]) async throws -> (JSON, [String]) {
            let r = try await cli(["print", "jpeg", two.path, "--out", pic.path, "--existing", "replace", "--paper", "4x4"] + argv)
            let cg = CGImageSourceCreateWithURL(pic as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }!, c = CIImage(cgImage: cg)
            // left and right of the middle of the first cell, and the second's middle
            return (r, [(108.0, 144.0), (180.0, 144.0), (252.0, 252.0)].map { x, y in
                var b = [UInt8](repeating: 0, count: 4)
                CIContext().render(c, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: 288 - y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                return b[0] > 150 && b[2] > 150 ? "white" : b[0] > 150 ? "red" : "blue"
            })
        }
        var s = try await shown(["--offset", "-1,0", "--set", low])
        #expect(s.1 == ["red", "red", "red"] && s.0["warning"] == nil)
        s = try await shown(["--offset", "rb.png=1,0", "--set", low])
        #expect(s.1 == ["blue", "blue", "blue"] && s.0["warning"] == nil)
        s = try await shown(["--set", #"{"resolution":72,"zoomToFill":true,"offsets":[{"x":1,"photo":"\#(two.path)/rb.png"}]}"#])
        #expect(s.1 == ["blue", "blue", "blue"] && s.0["warning"] == nil)
        s = try await shown(["--set", #"{"resolution":72,"zoomToFill":true,"style":"picture","cells":[{"x":1,"y":1,"width":2,"height":2,"offsets":[{"x":-1}]},{"x":3,"y":3,"width":1,"height":1,"offsets":[{"x":1}]}]}"#])
        #expect(s.1 == ["red", "red", "blue"])
        s = try await shown(["--set", #"{"resolution":72,"zoomToFill":true,"offsets":[{"x":1,"photo":"/not/there.jpg"}]}"#])
        #expect(s.1 == ["red", "blue", "blue"] && s.0["warning"]?.string?.contains("/not/there.jpg") == true)

        for bad in [["pdf", shoot.path, "--offset", "2,0"], ["pdf", shoot.path, "--offset", "top"], ["pdf", shoot.path, "--offset", "nobody.png=0,1"], ["pdf", shoot.path, "--set", #"{"offsets":[{"x":5}]}"#],
                    ["pdf"], ["pdf", "/nope"], ["fly"], ["pdf", shoot.path, "--template", "None"], ["pdf", shoot.path, "--paper", "big"], ["pdf", shoot.path, "--paper", "0x4"],
                    ["pdf", shoot.path, "--package", "9x12"], ["pdf", shoot.path, "--package", "5x7*0"], ["pdf", shoot.path, "--package", "x"], ["pdf", shoot.path, "--quality", "0"],
                    ["pdf", shoot.path, "--set", #"{"x":1}"#], ["pdf", shoot.path, "--set", #"{"profile":"/nope.icc"}"#], ["save", "--name", "Triptych"], ["delete", "--name", "Triptych"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["print"] + bad) }
        }
    }
}
