import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc frame`, from the command line and MCP.
@Suite struct DocFrameToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func frames() async throws {
        let dir = Sandbox.dir(), p = DocumentPackage(directory: dir.appendingPathComponent("f.photon")), doc = p.directory.path
        try p.ensureFolders()
        try p.write(PhotonDocument(canvas: DocCanvas(width: 200, height: 100), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White")]), preview: nil)
        let file = dir.appendingPathComponent("red.png")
        let ci = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 40))
        try CIContext().writePNGRepresentation(of: ci, to: file, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        func top() throws -> DocLayer { try #require(try p.read().layers.last) }
        func box() throws -> CGRect? { let d = try p.read(); return try FrameOps.rect(of: top(), in: d) }

        _ = try await cli(["doc", "frame", "add", doc, "--rect", "10,10,80,40"])
        var l = try top(), b = try box()
        #expect(l.isEmptyFrame && l.name == "Frame 1" && b == CGRect(x: 10, y: 10, width: 80, height: 40))
        _ = try await cli(["doc", "frame", "place", doc, "#1", "--file", file.path])
        l = try top(); b = try box()
        #expect(l.name == "red Frame" && !l.isEmptyFrame && l.content.transform?.scaleX == 2 && b == CGRect(x: 10, y: 10, width: 80, height: 40))
        _ = try await Sandbox.call("photon_doc_frame", ["action": "set", "doc": .string(doc), "layer": "#1", "rect": [0, 0, 60, 60], "linked": false])
        l = try top(); b = try box()
        #expect(b == CGRect(x: 0, y: 0, width: 60, height: 60) && l.vectorMask?.linked == false)
        _ = try await cli(["doc", "frame", "fit", doc, "#1"])
        l = try top()
        #expect(l.content.transform?.scaleX == 1.5)
        var r = try await cli(["doc", "frame", "list", doc])
        #expect(r["frames"]?.array?.count == 1 && r["frames"]?.array?[0]["frame"]?["empty"] == false)
        _ = try await cli(["doc", "frame", "clear", doc, "#1"])
        l = try top()
        #expect(l.isEmptyFrame)
        for bad in [["add", doc], ["add", doc, "--rect", "1,2,3"], ["add", doc, "--rect", "0,0,0,5"], ["add", doc, "--rect", "0,0,9,9", "--shape", "star"],
                    ["add", doc, "White", "--rect", "0,0,9,9"], ["fill", doc, "#1"], ["fill", doc, "White"], ["place", doc, "#1", "--file", "/nope.jpg"],
                    ["set", doc, "#1"], ["convert", doc, "White"], ["fly", doc]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "frame"] + bad) }
        }
        _ = try await cli(["doc", "frame", "remove", doc, "#1"])
        #expect(try p.read().layers.count == 1)

        _ = try await cli(["doc", "add-layer", doc, "--image", file.path])
        _ = try await cli(["doc", "frame", "add", doc, "red", "--rect", "90,40,20,20", "--shape", "ellipse", "--name", "Dot"])
        l = try top()
        #expect(l.frame?.shape == .ellipse && l.name == "Dot")
        _ = try await cli(["doc", "frame", "remove", doc, "Dot"])
        l = try top()
        #expect(!l.isFrame && l.vectorMask == nil)
        _ = try await cli(["doc", "add-layer", doc, "--shape", "rect:20,20,30,30"])
        r = try await cli(["doc", "frame", "convert", doc, "#1"])
        l = try top()
        #expect(l.isEmptyFrame && l.frame?.shape == .rectangle)
        _ = try await cli(["doc", "add-layer", doc, "--shape", "ellipse:60,20,30,30"])
        _ = try await cli(["doc", "frame", "remove", doc, "#2"])
        _ = try await cli(["doc", "frame", "from-layers", doc, "#1", "#2", "--name", "Both"])
        l = try top()
        #expect(l.isFrame && l.name == "Both")
    }
}
