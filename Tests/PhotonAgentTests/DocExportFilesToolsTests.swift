import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc export-files`, `doc video-frames` and `doc artboard export --format pdf` from the command line.
@Suite struct DocExportFilesToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func files(_ j: JSON) -> [String] { j["files"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } ?? [] }

    /// A 200 × 100 document: Background, a photo, a word and Invert.
    func card(_ dir: URL) async throws -> String {
        let doc = dir.appendingPathComponent("Card.photon").path, photo = Sandbox.photo(dir, "first.jpg", w: 120, h: 80)
        _ = try await cli(["doc", "new", doc, "--width", "200", "--height", "100"])
        _ = try await cli(["doc", "add-layer", doc, "--image", photo.path, "--name", "Photo"])
        _ = try await cli(["doc", "add-layer", doc, "--text", "Hello", "--size", "20", "--name", "Word"])
        _ = try await cli(["doc", "add-layer", doc, "--adjustment", "invert", "--name", "Invert"])
        return doc
    }

    @Test func layersPathsAndLookups() async throws {
        let dir = Sandbox.dir(), doc = try await card(dir), out = dir.appendingPathComponent("out").path
        var r = try await cli(["doc", "export-files", "layers", doc, out, "--prefix", "card", "--format", "png24", "--trim"])
        #expect(files(r) == ["card_0000_Word.png", "card_0001_Photo.png", "card_0002_Background.png"] && r["notes"]?.array?.count == 1, "\(r)")
        r = try await cli(["doc", "export-files", "layers", doc, out, "--prefix", "card", "--format", "png24", "--existing", "skip"])
        #expect(files(r).isEmpty && r["skipped"]?.array?.count == 3)
        r = try await cli(["doc", "export-files", "layers", doc, out, "--format", "tiff", "--compression", "zip", "--no-icc", "--visible"])
        #expect(files(r).count == 3 && files(r).allSatisfy { $0.hasSuffix(".tif") }, "\(files(r))")
        r = try await cli(["doc", "export-files", "paths", doc, out + "/edge", "--path", "bounds"])
        #expect(files(r) == ["edge.ai"] && CGPDFDocument(URL(fileURLWithPath: out + "/edge.ai") as CFURL)?.numberOfPages == 1)
        r = try await cli(["doc", "export-files", "lookup", doc, out, "--name", "Look", "--grid", "9", "--formats", "cube,csp"])
        #expect(Set(files(r)) == ["Look.cube", "Look.csp"], "\(r)")
        for bad in [["layers", doc], ["layers", doc, out, "--format", "webm"], ["layers", doc, out, "--format", "png8", "--compression", "zip"], ["paths", doc, out + "/a.ai", "--path", "nope"], ["paths", doc, out + "/a.ai"],
                    ["lookup", doc, out, "--formats", "look"], ["lookup", doc, out, "--grid", "1"], ["zoomify", doc, out, "--viewer", "5x5"], ["zoomify", doc, out, "--quality", "40"], ["what", doc, out], ["assets", doc]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "export-files"] + bad) }
        }
    }

    @Test func zoomifyAssetsAndPackage() async throws {
        let dir = Sandbox.dir(), doc = try await card(dir), out = dir.appendingPathComponent("out")
        var r = try await cli(["doc", "export-files", "zoomify", doc, out.path, "--name", "Big", "--viewer", "400x300", "--background", "white", "--no-navigator"])
        #expect(files(r) == ["Big.html", "Big_img"] && r["tiles"] == 1 && r["levels"]?.array?.first == "200x100", "\(r)")

        let linked = Sandbox.photo(dir, "linked.jpg", w: 60, h: 40), was = try Data(contentsOf: linked)
        _ = try await cli(["doc", "place-linked", doc, linked.path])
        r = try await cli(["doc", "export-files", "package", doc, out.path])
        #expect(files(r) == ["Card.photon", "Card Report.txt", "linked.jpg"] && r["folder"]?.string?.hasSuffix("Card Folder") == true, "\(r)")
        #expect(try Data(contentsOf: linked) == was)

        _ = try await cli(["doc", "set", doc, "Photo", "name=photo.jpg, 50% photo@0.5x.png"])
        r = try await cli(["doc", "export-files", "assets", doc, "--on", "true"])
        #expect(r["on"] == true && Set(files(r)) == ["photo.jpg", "photo@0.5x.png"], "\(r)")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Card-assets/photo.jpg").path))
        #expect(try DocumentPackage(directory: URL(fileURLWithPath: doc)).read().imageAssets == true)
        r = try await cli(["doc", "export-files", "assets", doc, "--on", "false"])
        #expect(r["on"] == false && files(r).isEmpty)
        #expect(try DocumentPackage(directory: URL(fileURLWithPath: doc)).read().imageAssets == nil)
    }

    @Test func artboardsAsPDF() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("Boards.photon").path, out = dir.appendingPathComponent("out").path
        _ = try await cli(["doc", "new", doc, "--width", "300", "--height", "200"])
        _ = try await cli(["doc", "artboard", "add", doc, "--rect", "0,0,100,80", "--name", "One"])
        _ = try await cli(["doc", "artboard", "add", doc, "--rect", "120,0,60,90", "--name", "Two"])
        var r = try await cli(["doc", "artboard", "export", doc, "--folder", out, "--format", "pdf"])
        #expect(files(r) == ["Boards.pdf"] && CGPDFDocument(URL(fileURLWithPath: out + "/Boards.pdf") as CFURL)?.numberOfPages == 2, "\(r)")
        r = try await cli(["doc", "artboard", "export", doc, "--folder", out, "--format", "pdf", "--separate", "--names", "--lossless", "--prefix", "Set"])
        #expect(files(r).count == 2 && files(r).allSatisfy { $0.hasPrefix("Set") && $0.hasSuffix(".pdf") }, "\(r)")
    }

    @Test func videoFrames() async throws {
        let dir = Sandbox.dir(), clip = dir.appendingPathComponent("clip.mov"), doc = dir.appendingPathComponent("Clip").path
        var o = VideoSynth.Options()
        o.size = CGSize(width: 96, height: 64); o.seconds = 1; o.frameRate = 10
        try VideoSynth.write(to: clip, o)
        var r = try await cli(["doc", "video-frames", doc, clip.path, "--every", "2"])
        #expect(r["layers"] == 5 && r["frames"] == 5 && r["duration"] == 1, "\(r)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "video-frames", doc, clip.path]) }          // it's there
        await #expect(throws: AgentError.self) { try await cli(["doc", "video-frames", doc + "2", clip.path, "--start", "5"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "video-frames", doc + "2", dir.appendingPathComponent("no.mov").path]) }
        #expect(!FileManager.default.fileExists(atPath: doc + "2.photon"))
        r = try await cli(["doc", "video-frames", doc + "2", clip.path, "--start", "0.2", "--end", "0.55", "--no-animation"])
        #expect(r["layers"] == 4 && r["frames"] == nil, "\(r)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".video-frames") })
    }
}
