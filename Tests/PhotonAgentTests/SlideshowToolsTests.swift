import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `slideshow`, from the command line and MCP.
@Suite(.serialized) struct SlideshowToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func slideshow() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot")
        SlideshowTools.store = SlideshowTemplateStore(folder: dir.appendingPathComponent("templates"))
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        for n in ["a", "b"] {
            try CIContext().writePNGRepresentation(of: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 40)), to: shoot.appendingPathComponent(n + ".png"),
                                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let out = dir.appendingPathComponent("s.pdf")
        var r = try await cli(["slideshow", "pdf", shoot.path, "--out", out.path, "--size", "320x180", "--set", #"{"intro":{"on":true,"text":"Hi"}}"#])
        #expect(r["slides"] == 3 && CGPDFDocument(out as CFURL)?.numberOfPages == 3)
        r = try await cli(["slideshow", "pdf", shoot.path, "--out", out.path, "--size", "320x180"])
        #expect(r["pdf"]?.string != out.path && CGPDFDocument(out as CFURL)?.numberOfPages == 3)                // numbered, not over it
        r = try await cli(["slideshow", "pdf", shoot.path, "--out", out.path, "--size", "320x180", "--existing", "replace"])
        #expect(r["pdf"]?.string == out.path && CGPDFDocument(out as CFURL)?.numberOfPages == 2)
        r = try await Sandbox.call("photon_slideshow", ["action": "jpeg", "photos": [.string(shoot.appendingPathComponent("b.png").path)], "size": "320x180", "template": "Crop To Fill"])
        #expect(r["slides"] == 1 && r["folder"]?.string?.hasSuffix("shoot Slideshow") == true)

        r = try await cli(["slideshow", "video", shoot.path, "--out", dir.appendingPathComponent("s").path, "--size", "320x180", "--fps", "10", "--set", #"{"slideLength":0.5,"crossfade":0}"#])
        #expect(r["slides"] == 2 && r["seconds"] == 1 && r["video"]?.string?.hasSuffix("/s.mp4") == true && abs(VideoInfo.read(dir.appendingPathComponent("s.mp4")).duration - 1) < 0.05)

        _ = try await cli(["slideshow", "save", "--name", "Mine", "--template", "Widescreen", "--set", #"{"panZoom":40}"#])
        r = try await cli(["slideshow", "show", "--name", "mine"])
        #expect(r["settings"]?["panZoom"] == 40 && r["settings"]?["marginTop"] == 0 && r["builtIn"] == false)
        r = try await cli(["slideshow", "templates"])
        #expect(r["templates"]?.array?.count == 6)

        for bad in [["pdf"], ["pdf", "/nope"], ["fly"], ["pdf", shoot.path, "--template", "None"], ["pdf", shoot.path, "--size", "9"], ["pdf", shoot.path, "--quality", "0"], ["video", shoot.path, "--fps", "0"], ["video", shoot.path, "--size", "8000x4000"],
                    ["pdf", shoot.path, "--set", #"{"x":1}"#], ["pdf", shoot.path, "--set", "[1]"], ["save", "--name", "Default"], ["delete", "--name", "Default"], ["show", "--name", "No"]] {
            await #expect(throws: (any Error).self, "\(bad)") { try await cli(["slideshow"] + bad) }
        }
    }
}
