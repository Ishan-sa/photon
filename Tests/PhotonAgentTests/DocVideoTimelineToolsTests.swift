import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc video-timeline`: bars, keyframes, clips and Render Video from the command line and MCP.
@Suite(.serialized) struct DocVideoTimelineToolsTests {
    init() { _ = Sandbox.ready }

    private func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func fromStillsToAMovie() async throws {
        let dir = Sandbox.dir(), p = DocumentPackage(directory: dir.appendingPathComponent("film.photon"))
        let dot = DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 24, height: 24)), fill: FillContent(.solid(RGB(1, 0, 0))), transform: LayerTransform(x: 20, y: 45))), name: "Dot")
        try p.write(PhotonDocument(canvas: DocCanvas(width: 160, height: 90), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White"), dot]))
        let doc = p.directory.path, t = ["doc", "video-timeline"]
        #expect(try await cli(t + ["list", doc])["timeline"]?.isNull == true)
        await #expect(throws: AgentError.self) { try await cli(t + ["time", doc, "--at", "1"]) }
        var r = try await cli(t + ["create", doc, "--end", "2"])
        #expect(r["timeline"]?["seconds"]?.number == 2 && r["timeline"]?["frames"]?.number == 60)
        _ = try await cli(t + ["key", doc, "Dot", "--property", "opacity"])
        _ = try await cli(t + ["time", doc, "--at", "1"])
        _ = try await cli(["doc", "set", doc, "Dot", "opacity=0.5"])                                // another command's edit is a keyframe
        #expect(try p.read().video?[dot.id]?.opacity.map(\.time) == [0, 1])
        _ = try await cli(t + ["key", doc, "Dot", "--property", "opacity", "--at", "0", "--hold"])
        r = try await cli(t + ["key", doc, "Dot", "--property", "opacity", "--at", "1", "--to", "1.5"])
        #expect(try p.read().video?[dot.id]?.opacity.map(\.time) == [0, 1.5] && p.read().layer(dot.id)?.opacity == 1)
        _ = try await cli(t + ["set", doc, "Dot", "--start", "0.5", "--end", "1.8", "--fade-in", "0.2"])
        r = try await cli(t + ["split", doc, "Dot", "--at", "1"])
        #expect(r["timeline"]?["layers"]?.array?.count == 3)
        await #expect(throws: AgentError.self) { try await cli(t + ["set", doc, "Dot", "--volume", "50"]) }
        await #expect(throws: AgentError.self) { try await cli(t + ["key", doc, "White", "--property", "transform"]) }

        let clip = dir.appendingPathComponent("clip.mov")
        var o = VideoSynth.Options(); o.seconds = 1; o.sound = true
        try VideoSynth.write(to: clip, o)
        _ = try await cli(t + ["add-video", doc, "--file", clip.path, "--start", "0", "--above", "White"])
        _ = try await cli(t + ["set", doc, "clip", "--volume", "40"])
        _ = try await cli(t + ["add-audio", doc, "--file", clip.path, "--start", "1"])
        r = try await cli(t + ["set", doc, "--audio", "1", "--end", "1.5", "--fade-out", "0.25", "--mute"])
        let a = try #require(p.read().video?.audio.first)
        #expect(a.end == 1.5 && a.fadeOut == 0.25 && a.mute)
        #expect(try p.read().layers.map(\.name).prefix(2) == ["White", "clip"])
        await #expect(throws: AgentError.self) { try await cli(t + ["to-frames", doc]) }
        await #expect(throws: AgentError.self) { try await cli(t + ["add-video", doc, "--file", dir.appendingPathComponent("none.mov").path]) }

        _ = try await cli(t + ["options", doc, "--frame-rate", "25", "--work-start", "0.4", "--work-end", "1.2"])
        let out = dir.appendingPathComponent("film.mp4").path
        r = try await cli(t + ["render", doc, "--out", out, "--format", "hevc", "--width", "320"])
        #expect(r["frames"]?.number == 50 && r["width"]?.number == 320 && r["height"]?.number == 180)
        #expect(VideoInfo.read(URL(fileURLWithPath: out)).audio != nil)
        r = try await cli(t + ["render", doc, "--out", out, "--existing", "replace", "--work-area", "--sound", "false"])
        #expect(r["frames"]?.number == 20 && VideoInfo.read(URL(fileURLWithPath: out)).audio == nil)
        await #expect(throws: AgentError.self) { try await cli(t + ["render", doc, "--out", dir.appendingPathComponent("film.mov").path]) }

        _ = try await cli(t + ["remove-audio", doc, "--audio", "clip"])
        #expect(try p.read().video?.audio.isEmpty == true)
        _ = try await cli(t + ["delete", doc])
        #expect(try p.read().video == nil)
    }
}
