import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `book`, from the command line and MCP.
@Suite(.serialized) struct BookToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func book() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot")
        BookTools.store = ModuleTemplateStore<Book>(folder: dir.appendingPathComponent("books"))
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        for n in ["a", "b", "c"] {
            try CIContext().writePNGRepresentation(of: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: shoot.appendingPathComponent(n + ".png"),
                                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let small = #"{"resolution":72,"bleed":0}"#, b = shoot.appendingPathComponent("b.png").path
        var r = try await cli(["book", "pdf", shoot.path, "--size", "smallSquare", "--auto", "twoPerPage", "--title", "Maple", "--set", small])
        #expect(r["pages"] == 4 && r["pdf"]?.string?.hasSuffix("shoot Book.pdf") == true)
        let pdf = CGPDFDocument(URL(fileURLWithPath: r["pdf"]?.string ?? "") as CFURL)
        #expect(pdf?.numberOfPages == 4 && pdf?.page(at: 1)?.getBoxRect(.mediaBox).size == CGSize(width: 504, height: 504))

        r = try await cli(["book", "save", shoot.path, "--name", "Maple", "--title", "Old", "--set", small])
        #expect(r["pages"] == 5)
        r = try await cli(["book", "save", "--name", "Two", "--from", "maple", "--title", "New"])
        r = try await cli(["book", "show", "--name", "Two"])
        #expect(r["settings"]?["pages"]?.array?.first?["text"]?.string == "New" && r["settings"]?["resolution"] == 72)
        r = try await cli(["book", "books"])
        #expect(r["books"]?.array?.count == 2)
        r = try await Sandbox.call("photon_book", ["action": "jpeg", "name": "Two", "out": .string(dir.appendingPathComponent("pages").path)])
        #expect(r["pages"] == 5 && r["folder"]?.string?.hasSuffix("pages") == true)
        // pages written out
        r = try await cli(["book", "pdf", "--out", dir.appendingPathComponent("own.pdf").path, "--set", #"{"cover":false,"resolution":72,"pages":[{"layout":"one","cells":["\#(b)"]},{"layout":"text","text":"Hi"}]}"#])
        #expect(r["pages"] == 2)

        for bad in [["pdf"], ["pdf", "/nope"], ["fly"], ["pdf", shoot.path, "--size", "huge"], ["pdf", shoot.path, "--auto", "x"], ["pdf", "--name", "None"], ["pdf", shoot.path, "--set", #"{"x":1}"#],
                    ["pdf", "--set", #"{"pages":[{"layout":"one","cells":["/nope.jpg"]}]}"#], ["show"], ["delete", "--name", "None"], ["pdf", "--name", "Two", "--auto", "mixed"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["book"] + bad) }
        }
    }
}
