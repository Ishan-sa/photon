import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc artboard add|resize|move|list|export` and `doc slice add|list|export|clear`.
@Suite struct DocArtboardToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(CLI.normalized(argv))
        return try await tool.call(args).json
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    func size(_ url: URL) throws -> (Int, Int) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        return (img.width, img.height)
    }

    @Test func newDocumentWithArtboards() async throws {
        let url = Sandbox.dir().appendingPathComponent("artboard-new.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "300", "--height", "200", "--background", "black", "--artboards", "--replace"])
        let d = try read(url)
        #expect(d.layers.count == 1 && d.layers[0].isArtboard && d.layers[0].name == "Artboard 1")
        #expect(d.layers[0].artboard?.background == .black && d.layers[0].artboardRect == CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(d.layers[0].children.map(\.name) == ["Layer 1"])
    }

    @Test func artboards() async throws {
        let url = Sandbox.dir().appendingPathComponent("artboards.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "200", "--height", "100", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Pixels"])

        var r = try await cli(["doc", "artboard", "add", url.path, "--rect", "0,0,80,60", "--name", "Phone", "--background", "black"])
        #expect(r["artboard"]?["name"] == "Phone")
        #expect(r["artboard"]?["rect"] == [0, 0, 80, 60])
        r = try await cli(["doc", "artboard", "add", url.path, "--preset", "Instagram Square"])
        #expect(r["artboard"]?["rect"] == [180, 0, 1080, 1080])         // beside Phone, 100 px on
        #expect(r["canvas"]?["width"] == 1260 && r["canvas"]?["height"] == 1080)   // the canvas grew
        r = try await cli(["doc", "artboard", "add", url.path, "--layers", "Pixels", "--rect", "10,200,50,50", "--name", "Wrap"])
        #expect(try read(url).artboards.first { $0.name == "Wrap" }?.children.map(\.name) == ["Pixels"])

        r = try await cli(["doc", "artboard", "resize", url.path, "--artboard", "Phone", "--rect", "0,0,90,70", "--background", "#ff0000"])
        #expect(r["artboard"]?["rect"] == [0, 0, 90, 70])
        #expect(r["artboard"]?["color"] == "#FF0000")
        r = try await Sandbox.call("photon_doc_artboard", ["action": "move", "doc": .string(url.path), "artboard": "Phone", "by": [-20, 0]])
        #expect(r["canvas"]?["width"] == 1280)                         // grew 20 px left
        #expect(r["artboard"]?["rect"] == [0, 0, 90, 70])

        r = try await cli(["doc", "artboard", "list", url.path])
        #expect(r["artboards"]?.array?.compactMap { $0["name"]?.string } == ["Artboard 1", "Phone", "Wrap"])

        let folder = Sandbox.dir().appendingPathComponent("artboard-files")
        r = try await cli(["doc", "artboard", "export", url.path, "--folder", folder.path, "--format", "jpg", "--prefix", "A_"])
        let files = r["files"]?.array?.compactMap(\.string) ?? []
        #expect(files.count == 3)
        let phone = try #require(files.first { $0.hasSuffix("A_Phone.jpg") })
        #expect(try size(URL(fileURLWithPath: phone)) == (90, 70))
        r = try await Sandbox.call("photon_doc_artboard", ["action": "export", "doc": .string(url.path), "folder": .string(folder.path),
                                                          "artboards": ["Wrap"], "format": "psd"])
        #expect(r["files"]?.array?.count == 1)

        await #expect(throws: AgentError.self) { try await cli(["doc", "artboard", "resize", url.path, "--artboard", "Background", "--rect", "0,0,1,1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "artboard", "add", url.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "artboard", "spin", url.path]) }
    }

    @Test func slices() async throws {
        let url = Sandbox.dir().appendingPathComponent("slices.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "100", "--height", "100", "--replace"])
        var r = try await cli(["doc", "slice", "add", url.path, "--rect", "30,40,20,10", "--name", "button", "--url", "https://example.com"])
        let slices = r["slices"]?.array ?? []
        #expect(slices.count == 5)
        #expect(slices[2]["name"] == "button" && slices[2]["kind"] == "user" && slices[2]["url"] == "https://example.com")
        #expect(slices[0]["name"] == "slices_01" && slices[0]["kind"] == "auto")
        r = try await cli(["doc", "slice", "list", url.path])
        #expect(r["slices"]?.array?.count == 5)

        let folder = Sandbox.dir().appendingPathComponent("slice-images")
        r = try await cli(["doc", "slice", "export", url.path, "--folder", folder.path, "--format", "png"])
        let files = r["files"]?.array?.compactMap(\.string) ?? []
        #expect(files.map { URL(fileURLWithPath: $0).lastPathComponent } == ["button.png"])
        #expect(try size(URL(fileURLWithPath: files[0])) == (20, 10))
        r = try await Sandbox.call("photon_doc_slice", ["action": "export", "doc": .string(url.path), "folder": .string(folder.path), "all": true])
        #expect(r["files"]?.array?.count == 5)

        _ = try await cli(["doc", "slice", "clear", url.path])
        #expect(try read(url).slices.isEmpty)
        await #expect(throws: AgentError.self) { try await cli(["doc", "slice", "add", url.path, "--guides", "true"]) }   // no guides
        await #expect(throws: AgentError.self) { try await cli(["doc", "slice", "export", url.path, "--folder", folder.path]) }
    }
}
