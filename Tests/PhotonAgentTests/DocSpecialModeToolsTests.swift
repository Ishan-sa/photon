import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc mode` to Duotone, Indexed Color, Bitmap and Multichannel, and `doc color-table`.
@Suite struct DocSpecialModeToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    /// Orange over the left half of white paper.
    func document(_ mode: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("special-\(mode).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "32", "--ppi", "72", "--mode", mode, "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#c86432", "--name", "Orange"])
        return url
    }

    @Test func duotone() async throws {
        let url = try await document("grayscale")
        var r = try await cli(["doc", "mode", url.path, "--mode", "duotone", "--inks", "Black=#000000", "--inks", "Blue=#0a3cb4@0:0,50:30,100:80"])
        #expect(r["after"] == "Duotone/8" && r["type"] == "Duotone")
        #expect(r["inks"]?.array?.last?["name"] == "Blue" && r["inks"]?.array?.last?["curve"] == "0:0,50:30,100:80", "\(r)")
        #expect(try read(url).layers.count == 2, "a Duotone keeps its layers")
        r = try await cli(["doc", "info", url.path])
        #expect(r["canvas"]?["mode"] == "Duotone/8")
        let psd = Sandbox.dir().appendingPathComponent("duo.psd")
        _ = try await cli(["doc", "export-psd", url.path, "--out", psd.path])
        #expect(Array(try Data(contentsOf: psd)[24..<26]) == [0, 8])
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "duotone", "--inks", "Blue"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "duotone", "--inks", "Blue=#0a3cb4@33:10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--bits", "16"]) }
        r = try await cli(["doc", "mode", url.path, "--mode", "grayscale"])
        #expect(try r["after"] == "Gray/8" && read(url).canvas.special == nil)
    }

    @Test func indexedAndItsTable() async throws {
        let url = try await document("rgb")
        await #expect(throws: AgentError.self) { try await cli(["doc", "color-table", url.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "duotone"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "indexed", "--frequency", "9"]) }
        var r = try await cli(["doc", "mode", url.path, "--mode", "indexed", "--palette", "exact", "--dither", "none"])
        #expect(r["after"] == "Index" && r["colors"] == 1, "\(r)")
        let act = Sandbox.dir().appendingPathComponent("table.act")
        r = try await cli(["doc", "color-table", url.path, "--set", "0=#112233", "--save", act.path])
        #expect(r["colors"]?.array == ["#112233"], "\(r)")
        #expect(try ColorTable(act: Data(contentsOf: act))?.colors.map(\.hex) == ["112233"])
        r = try await cli(["doc", "sample-color", url.path, "5,5"])
        #expect("\(r)".lowercased().contains("112233"), "\(r)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "color-table", url.path, "--set", "9=#112233"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "color-table", url.path, "--preset", "windows", "--load", act.path]) }
        // an edit from the tools settles too
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#ffffff", "--name", "White"])
        #expect(try read(url).layers.map(\.name) == ["Index"])
        r = try await cli(["doc", "mode", url.path, "--mode", "rgb"])
        #expect(r["after"] == "RGB/8")
    }

    @Test func bitmapAndBack() async throws {
        let url = try await document("grayscale")
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "bitmap", "--method", "diffusion", "--angle", "9"]) }
        var r = try await cli(["doc", "mode", url.path, "--mode", "bitmap", "--method", "halftone", "--frequency", "12", "--angle", "30", "--shape", "round", "--output", "144"])
        #expect(try r["after"] == "Bitmap" && read(url).canvas.width == 128 && read(url).layers.count == 1, "\(r)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "mode", url.path, "--mode", "rgb"]) }
        r = try await cli(["doc", "mode", url.path, "--mode", "grayscale", "--size-ratio", "2"])
        #expect(try r["after"] == "Gray/8" && read(url).canvas.width == 64, "\(r)")
    }

    @Test func aTimelineGoesWithTheLayers() async throws {
        for (tool, mode, start) in [("timeline", "indexed", "rgb"), ("video-timeline", "bitmap", "grayscale"), ("video-timeline", "multichannel", "cmyk")] {
            let url = try await document(start)
            _ = try await cli(["doc", tool, "create", url.path])
            #expect(try read(url).animation != nil || read(url).video != nil)
            _ = try await cli(["doc", "mode", url.path, "--mode", mode])
            #expect(try read(url).animation == nil && read(url).video == nil, "\(mode) has one layer, and it isn't on the timeline")
            for t in ["timeline", "video-timeline"] {
                do { _ = try await cli(["doc", t, "create", url.path]); Issue.record("\(t) in \(mode)") } catch { #expect(error.localizedDescription.contains("no timeline"), "\(error.localizedDescription)") }
            }
            #expect(try read(url).animation == nil && read(url).video == nil)
        }
    }

    @Test func multichannel() async throws {
        let url = try await document("cmyk")
        var r = try await cli(["doc", "mode", url.path, "--mode", "multichannel"])
        #expect(try r["after"] == "Multichannel/8" && read(url).savedSelections.map(\.name) == ["Cyan", "Magenta", "Yellow", "Black"], "\(r)")
        r = try await cli(["doc", "channels", url.path])
        #expect("\(r)".contains("Magenta"))
        r = try await cli(["doc", "mode", url.path, "--mode", "cmyk"])
        #expect(try r["after"] == "CMYK/8" && read(url).savedSelections.isEmpty, "\(r)")
    }
}
