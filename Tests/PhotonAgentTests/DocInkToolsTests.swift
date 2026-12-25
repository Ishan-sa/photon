import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// CMYK Color documents from the command line.
@Suite struct DocInkToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    func inks(_ url: URL, _ at: String) async throws -> [Double] {
        let r = try await cli(["doc", "sample-color", url.path, at])
        return (r["samples"]?.array?.first?["cmyk"]?.array ?? []).compactMap(\.number)
    }

    @Test func newDocumentKeepsItsInks() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("ink.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "32", "--mode", "cmyk", "--replace"])
        #expect(try read(url).canvas.modeLabel == "CMYK/8")
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "cmyk(0/0/0/100)", "--name", "Black"])
        #expect(try await inks(url, "10,10") == [0, 0, 0, 100])
        var r = try await cli(["doc", "sample-color", url.path, "10,10"])
        #expect(r["samples"]?.array?.first?["totalInk"] == 100)
        // out as TIFF, JPEG and PDF in the same inks
        for ext in ["tif", "jpg", "pdf"] {
            let out = dir.appendingPathComponent("ink.\(ext)")
            r = try await cli(["doc", "export", url.path, "--out", out.path])
            #expect(r["colorProfile"] == .string(InkProfile.working.name), "\(ext): \(r)")
            let d = try Data(contentsOf: out)
            if ext == "pdf" { #expect(d.prefix(4) == Data("%PDF".utf8)); continue }
            let src = try #require(CGImageSourceCreateWithData(d as CFData, nil)), cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            #expect(cg.colorSpace?.model == .cmyk, "\(ext)")
        }
        // PNG has no CMYK
        r = try await cli(["doc", "export", url.path, "--out", dir.appendingPathComponent("ink.png").path])
        #expect(r["colorProfile"] == "srgb" || r["colorProfile"] == "sRGB", "\(r)")
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--adjustment", "vibrance"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "cmyk(0/0/0/120)"]) }
    }

    @Test func modeProfileAndChannels() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("photo.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "64", "--height", "32", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#cc3344"])
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "vibrance"])
        var r = try await cli(["doc", "mode", url.path, "--mode", "cmyk"])
        #expect(r["after"] == "CMYK/8" && r["mode"] == "cmyk" && r["discarded"]?.array?.count == 1, "\(r)")
        let i = try await inks(url, "5,5")
        #expect(i.count == 4 && i[1] > 70 && i[0] < 40, "\(i)")
        r = try await cli(["doc", "channels", url.path])
        #expect(r["channels"]?.array?.prefix(5).compactMap { $0["name"]?.string } == ["CMYK", "Cyan", "Magenta", "Yellow", "Black"], "\(r)")
        r = try await cli(["doc", "convert-profile", url.path, "sRGB"])
        #expect(try read(url).canvas.colorSpace == .sRGB)
        await #expect(throws: AgentError.self) { try await cli(["doc", "convert-profile", url.path, dir.appendingPathComponent("no.icc").path]) }
    }

    @Test func splitsAndMergesFour() async throws {
        let dir = Sandbox.dir(), url = dir.appendingPathComponent("four.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "32", "--height", "16", "--mode", "cmyk", "--background", "cmyk(20/40/60/80)", "--replace"])
        let r = try await cli(["doc", "channels", url.path, "split", "--out", dir.appendingPathComponent("parts").path])
        let parts = (r["made"]?.array ?? []).compactMap { $0["doc"]?.string }
        #expect(parts.count == 4)
        guard parts.count == 4 else { return }
        let back = dir.appendingPathComponent("back.photon")
        _ = try await cli(["doc", "channels", parts[0], "merge", "--magenta", parts[1], "--yellow", parts[2], "--black", parts[3], "--out", back.path])
        let i = try await inks(back, "5,5")
        #expect(zip(i, [20, 40, 60, 80]).allSatisfy { abs($0 - $1) < 0.5 }, "\(i)")
    }
}

/// Lab Color documents from the command line.
@Suite struct DocLabToolsTests {
    init() { _ = Sandbox.ready }

    @Test func labFromTheCommandLine() async throws {
        let t = DocInkToolsTests(), dir = Sandbox.dir(), url = dir.appendingPathComponent("lab.photon")
        _ = try await t.cli(["doc", "new", url.path, "--width", "32", "--height", "16", "--mode", "lab", "--background", "lab(60/-100/60)", "--replace"])
        #expect(try t.read(url).canvas.modeLabel == "Lab/8")
        func lab() async throws -> [Double] { try await t.cli(["doc", "sample-color", url.path, "5,5"])["samples"]?.array?.first?["lab"]?.array?.compactMap(\.number) ?? [] }
        var v = try await lab()
        #expect(v.count == 3 && abs(v[0] - 60) < 0.3 && abs(v[1] + 100) < 0.6 && abs(v[2] - 60) < 0.6, "\(v)")
        var r = try await t.cli(["doc", "channels", url.path])
        #expect(r["channels"]?.array?.prefix(4).compactMap { $0["name"]?.string } == ["Lab", "Lightness", "a", "b"], "\(r)")
        // a PSD and back
        let psd = dir.appendingPathComponent("lab.psd"), again = dir.appendingPathComponent("again.photon")
        _ = try await t.cli(["doc", "export-psd", url.path, "--out", psd.path])
        _ = try await t.cli(["doc", "import-psd", psd.path, "--out", again.path])
        #expect(try t.read(again).canvas.isLab)
        // split and merge
        r = try await t.cli(["doc", "channels", url.path, "split", "--out", dir.appendingPathComponent("parts").path])
        let parts = (r["made"]?.array ?? []).compactMap { $0["doc"]?.string }
        #expect(parts.count == 3)
        if parts.count == 3 {
            let back = dir.appendingPathComponent("back.photon")
            _ = try await t.cli(["doc", "channels", parts[0], "merge", "--a", parts[1], "--b", parts[2], "--out", back.path])
            #expect(try t.read(back).canvas.isLab)
        }
        await #expect(throws: AgentError.self) { try await t.cli(["doc", "add-layer", url.path, "--adjustment", "channelMixer"]) }
        await #expect(throws: AgentError.self) { try await t.cli(["doc", "add-layer", url.path, "--fill", "lab(50/200/0)"]) }
        r = try await t.cli(["doc", "mode", url.path, "--mode", "rgb"])
        #expect(r["after"] == "RGB/8" && r["before"] == "Lab/8")
        v = try await lab()
        #expect(v[1] > -95, "sRGB can't hold it: \(v)")
    }
}

/// Spot channels from the command line.
@Suite struct DocSpotToolsTests {
    init() { _ = Sandbox.ready }

    @Test func spotsFromTheCommandLine() async throws {
        let t = DocInkToolsTests(), dir = Sandbox.dir(), url = dir.appendingPathComponent("spot.photon")
        _ = try await t.cli(["doc", "new", url.path, "--width", "32", "--height", "16", "--mode", "cmyk", "--background", "white", "--replace"])
        var r = try await t.cli(["doc", "channels", url.path, "new-spot", "Varnish", "--color", "cmyk(0/60/100/0)", "--solidity", "50", "--selection", "rect:0,0,16,16"])
        #expect(r["channel"]?["kind"] == "spot" && r["channel"]?["solidity"]?.number == 0.5, "\(r)")
        #expect(try t.read(url).spots.first?.shown.color.ink?.values.map { ($0 * 100).rounded() } == [0, 60, 100, 0])
        r = try await t.cli(["doc", "channels", url.path, "options", "Varnish", "--solidity", "100"])
        #expect(r["channel"]?["solidity"]?.number == 1)
        let png = dir.appendingPathComponent("spots.png")
        _ = try await t.cli(["doc", "channels", url.path, "image", "spots", "--out", png.path])
        #expect(FileManager.default.fileExists(atPath: png.path))
        await #expect(throws: AgentError.self) { try await t.cli(["doc", "channels", url.path, "new", "Mask", "--solidity", "10"]) }
        r = try await t.cli(["doc", "channels", url.path, "merge-spot", "Varnish"])
        #expect(try t.read(url).spots.isEmpty)
        let c = try await t.cli(["doc", "sample-color", url.path, "5,5"])["samples"]?.array?.first?["cmyk"]?.array?.compactMap(\.number) ?? []
        #expect(c.count == 4 && abs(c[1] - 60) < 1 && abs(c[2] - 100) < 1 && c[3] < 0.5, "\(c)")
        await #expect(throws: AgentError.self) { try await t.cli(["doc", "channels", url.path, "merge-spot", "Varnish"]) }
    }
}
