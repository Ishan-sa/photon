import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc file-info`, `doc export --layers`, `doc new --smart-object`.
@Suite struct DocFileInfoToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func info() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("i.photon").path
        _ = try await cli(["doc", "new", doc, "--width", "60", "--height", "40"])
        #expect(try await cli(["doc", "file-info", doc])["changed"] == false)
        let r = try await cli(["doc", "file-info", doc, "--set", "title=Open = house", "--set", "authortitle=Agent", "--keywords", "a", "--keywords", "b", "--rating", "3", "--copyright-status", "copyrighted"])
        #expect(r["title"] == "Open = house" && r["authorTitle"] == "Agent" && r["rating"] == 3 && r["copyrightStatus"] == "copyrighted", "\(r)")
        #expect(r["keywords"]?.array?.count == 2, "\(r)")
        for bad in [["--set", "colour=red"], ["--set", "title"], ["--rating", "6"], ["--copyright-status", "mine"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "file-info", doc] + bad) }
        }
        let out = dir.appendingPathComponent("i.jpg")
        _ = try await cli(["doc", "export", doc, "--out", out.path])
        let src = try #require(CGImageSourceCreateWithURL(out as CFURL, nil)), m = try #require(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        #expect(FileInfo(xmp: m)[.title] == "Open = house")
        let gone = try await cli(["doc", "file-info", doc, "--set", "title="])
        #expect(gone["title"] == nil && gone["authorTitle"] == "Agent")
        #expect(try await cli(["doc", "file-info", doc, "--clear"])["authorTitle"] == nil)
    }

    @Test func layers() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("l.photon").path
        _ = try await cli(["doc", "new", doc, "--width", "200", "--height", "100"])
        for (n, r) in [("Sign", "rect:20,10,60,30"), ("Dot", "rect:120,50,20,24")] { _ = try await cli(["doc", "add-layer", doc, "--shape", r, "--fill", "#cc3322", "--name", n]) }
        let r = try await cli(["doc", "export", doc, "--layers", "Sign", "--layers", "Dot"])
        let files = try #require(r["files"]?.array)
        #expect(files.map { $0["width"]?.number } == [60, 20] && files.map { $0["height"]?.number } == [30, 24], "\(r)")
        #expect(r["folder"]?.string?.hasSuffix("l-layers") == true && r["format"] == "png")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("l-layers").path).sorted() == ["Dot.png", "Sign.png"])
        let one = dir.appendingPathComponent("just.jpg")
        let s = try await cli(["doc", "export", doc, "--layers", "Dot", "--out", one.path])
        #expect(s["format"] == "jpeg" && FileManager.default.fileExists(atPath: one.path), "\(s)")
        let skipped = try await cli(["doc", "export", doc, "--layers", "Dot", "--out", one.path, "--existing", "skip"])
        #expect(skipped["skipped"]?.array?.count == 1)
        await #expect(throws: AgentError.self) { try await cli(["doc", "export", doc, "--layers", "Nobody"]) }
    }

    @Test func smartObject() async throws {
        let dir = Sandbox.dir(), photo = try Sandbox.photo(dir), doc = dir.appendingPathComponent("s.photon").path
        let r = try await cli(["doc", "new", doc, "--from", photo.path, "--smart-object"])
        #expect(r["created"] == true, "\(r)")
        let d = try DocumentPackage(directory: URL(fileURLWithPath: doc)).read()
        #expect(d.size == CGSize(width: 96, height: 64) && d.layers.count == 1 && !d.layers[0].isBackground && d.layers[0].kindLabel == "Smart Object")
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", dir.appendingPathComponent("x.photon").path, "--width", "10", "--height", "10", "--smart-object"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", dir.appendingPathComponent("y.photon").path, "--from", photo.path, "--smart-object", "--bits", "16"]) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("y.photon").path))
    }
}
