import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc save-for-web`: one image or the slices, every format, presets, sizes and download times,
/// per-slice settings kept with `store`.
@Suite struct DocSaveForWebToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(CLI.normalized(argv))
        return try await tool.call(args).json
    }

    func type(_ path: String) -> String? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceGetType(src) as String?
    }

    func newDoc(_ name: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent(name)
        _ = try await cli(["doc", "new", url.path, "--width", "120", "--height", "80", "--background", "#3366cc", "--replace"])
        return url
    }

    @Test func oneImageInEachFormat() async throws {
        let url = try await newDoc("sfw.photon")
        let out = Sandbox.dir().appendingPathComponent("sfw-out")
        var r = try await cli(["doc", "save-for-web", url.path, out.appendingPathComponent("a.gif").path, "--preset", "GIF 32 No Dither"])
        let gif = try #require(r["files"]?.array?.first?["path"]?.string)
        #expect(type(gif) == "com.compuserve.gif")
        #expect(r["files"]?.array?.first?["colors"] == 1)
        #expect(r["files"]?.array?.first?["settings"]?["preset"] == "GIF 32 No Dither")
        #expect(r["download"]?.string?.hasSuffix("@ 56.6 Kbps") == true)

        r = try await cli(["doc", "save-for-web", url.path, out.appendingPathComponent("b.png").path, "--format", "png8", "--colors", "8",
                           "--dither", "pattern", "--interlaced"])
        #expect(type(try #require(r["files"]?.array?.first?["path"]?.string)) == "public.png")
        #expect(r["files"]?.array?.first?["settings"]?["format"] == "PNG-8")

        r = try await cli(["doc", "save-for-web", url.path, out.path, "--format", "jpg", "--quality", "80", "--progressive", "--speed", "2 Mbps"])
        let jpg = try #require(r["files"]?.array?.first?["path"]?.string)
        #expect(jpg.hasSuffix("sfw.jpg") && type(jpg) == "public.jpeg")         // a folder: <document>.<ext>
        #expect(r["files"]?.array?.first?["settings"]?["preset"] == "[Unnamed]")
        #expect(r["download"]?.string?.hasSuffix("@ 2 Mbps") == true)

        r = try await Sandbox.call("photon_doc_save_for_web", ["doc": .string(url.path), "format": "png24", "percent": 50, "dry_run": true])
        #expect(r["files"]?.array?.first?["width"] == 60 && r["files"]?.array?.first?["path"] == nil)

        await #expect(throws: AgentError.self) { try await cli(["doc", "save-for-web", url.path, out.path, "--preset", "GIF 999"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "save-for-web", url.path, out.path, "--quality", "120"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "save-for-web", url.path, "--dry-run", "--slices", "user"]) }
    }

    @Test func slicesWithTheirOwnSettings() async throws {
        let url = try await newDoc("sfw-slices.photon")
        _ = try await cli(["doc", "slice", "add", url.path, "--rect", "0,0,60,40", "--name", "logo"])
        _ = try await cli(["doc", "slice", "add", url.path, "--rect", "60,40,60,40"])
        var r = try await cli(["doc", "save-for-web", url.path, "--slice", "logo", "--store", "--preset", "PNG-8 128 Dithered"])
        #expect(r["settings"]?["format"] == "PNG-8")
        let list = try await cli(["doc", "slice", "list", url.path])
        #expect(list["slices"]?.array?.first { $0["name"] == "logo" }?["web"]?["preset"] == "PNG-8 128 Dithered")

        let out = Sandbox.dir().appendingPathComponent("sfw-slices-out")
        r = try await cli(["doc", "save-for-web", url.path, out.path, "--preset", "JPEG Medium"])
        let paths = r["files"]?.array?.compactMap { $0["path"]?.string } ?? []
        #expect(paths.count == 2)
        #expect(paths.contains { $0.hasSuffix("images/logo.png") })
        #expect(paths.contains { $0.hasSuffix(".jpg") })
        r = try await cli(["doc", "save-for-web", url.path, "--slices", "all", "--dry-run"])
        #expect(r["files"]?.array?.count == SliceOps.numbered(try DocumentPackage(directory: url).read()).count)
        await #expect(throws: AgentError.self) { try await cli(["doc", "save-for-web", url.path, "--slice", "nope", "--store"]) }
    }
}
