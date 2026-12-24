import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Clips from the command line and MCP. They're made here, and silent or a quiet tone nobody plays.
@Suite(.serialized) struct VideoToolsTests {
    static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("video-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func clip(_ name: String = "clip.mov", in d: URL, _ set: (inout VideoSynth.Options) -> Void = { _ in }) throws -> URL {
        let u = d.appendingPathComponent(name)
        var o = VideoSynth.Options()
        set(&o)
        try VideoSynth.write(to: u, o)
        return u
    }
    static func call(_ command: String, _ args: JSON) async throws -> JSON { try await #require(Tools.command(command)).call(args).json }

    @Test func infoTrimPosterCapture() async throws {
        let d = try Self.folder(), u = try Self.clip(in: d) { $0.sound = true }, path = JSON.string(u.path)
        let bytes = try Data(contentsOf: u)
        let i = try await Self.call("video", ["photo": path])
        #expect(i["video"]?["duration"]?.number == 2 && i["video"]?["frameRate"]?.number == 30 && i["video"]?["trimmed"]?.bool == false)
        let t = try await Self.call("video", ["photo": path, "action": "trim", "start": "0:00.5", "end": 1.5])
        #expect(t["video"]?["kept"]?.number == 1 && t["video"]?["poster"]?.number == 0.5)
        _ = try await Self.call("video", ["photo": path, "action": "poster", "at": 1])
        #expect(try Sidecar.load(for: u)?.clip == VideoEdits(trimStart: 0.5, trimEnd: 1.5, poster: 1))
        let c = try await Self.call("video", ["photo": path, "action": "capture"])
        let made = URL(fileURLWithPath: try #require(c["captured"]?.string))
        #expect(made.lastPathComponent == "clip-frame-1.jpg" && Sidecar.metadata(for: made)?.stack?.id == Sidecar.metadata(for: u)?.stack?.id)
        _ = try await Self.call("video", ["photo": path, "action": "trim", "reset": true])
        #expect(try Sidecar.load(for: u)?.clip == VideoEdits(poster: 1))
        for bad: JSON in [["photo": path, "action": "trim"], ["photo": path, "action": "trim", "start": 9], ["photo": path, "action": "trim", "start": 1, "end": 0.5],
                          ["photo": path, "action": "poster", "at": "soon"], ["photo": path, "action": "play"], ["photo": .string(made.path)]] {
            await #expect(throws: AgentError.self) { try await Self.call("video", bad) }
        }
        #expect(try Data(contentsOf: u) == bytes)
    }

    @Test func settingsThatVideoHasNot() async throws {
        let d = try Self.folder(), u = try Self.clip(in: d) { $0.seconds = 0.3 }, path = JSON.string(u.path)
        _ = try await Self.call("set-settings", ["photo": path, "set": ["exposure=0.5", "vibrance=20"]])
        #expect(try Sidecar.load(for: u)?.light.exposure == 0.5)
        // refused by name, and nothing is saved
        for bad: JSON in [["photo": path, "set": ["exposure=1", "clarity=20"]], ["photo": path, "set": ["highlights=-20"]]] {
            await #expect(throws: AgentError.self) { try await Self.call("set-settings", bad) }
        }
        #expect(try Sidecar.load(for: u)?.light.exposure == 0.5)
        for (command, args) in [("rotate", ["photo": path]), ("crop", ["photo": path, "ratio": "1:1"]), ("enhance", ["photo": path]), ("remove", ["photo": path, "rects": "0,0,1,1"])] as [(String, JSON)] {
            await #expect(throws: AgentError.self) { try await Self.call(command, args) }
        }
        // synced from a photo: what fits goes, the rest is said
        let jpg = d.appendingPathComponent("p.jpg")
        try PhotoMergeSynth.writeScene(to: jpg, width: 60, height: 40, seed: 3)
        var e = EditSettings(); e.light.contrast = 25; e.light.clarity = 30
        try Sidecar.save(e, for: jpg)
        let s = try await Self.call("sync-settings", ["from": .string(jpg.path), "to": [path]])
        #expect(s["photos"]?.array?.first?["videoNote"]?.string?.contains("Clarity") == true, "\(s.serialized())")
        let now = try #require(try Sidecar.load(for: u))
        #expect(now.light.contrast == 25 && now.light.clarity == 0)
        _ = try await Self.call("auto-tone", ["photo": path])
        #expect(try Sidecar.load(for: u)?.notForVideo == [])
    }

    @Test func dustAndFacesAreForPhotos() async throws {
        let d = try Self.folder(), u = JSON.string(try Self.clip(in: d).path)
        defer { try? FileManager.default.removeItem(at: d) }
        for (command, args): (String, JSON) in [("distractions", ["kind": "dust", "photos": [u]]), ("distractions", ["kind": "people", "photos": [u]]), ("visualize-spots", ["photo": u]), ("faces", ["action": "list", "photos": [u]])] {
            await #expect(throws: AgentError.self, "\(command)") { try await Self.call(command, args) }
        }
    }

    @Test func foldersWithClips() async throws {
        let d = try Self.folder(), u = try Self.clip(in: d) { $0.sound = true }
        try PhotoMergeSynth.writeScene(to: d.appendingPathComponent("p.jpg"), width: 60, height: 40, seed: 4)
        try Data("no".utf8).write(to: d.appendingPathComponent("bad.mp4"))
        _ = try await Self.call("video", ["photo": .string(u.path), "action": "trim", "start": 0.5, "end": 1.5])
        let l = try await Self.call("list", ["folder": .string(d.path)])
        let rows = Dictionary(uniqueKeysWithValues: (l["photos"]?.array ?? []).map { ($0["name"]?.string ?? "", $0["video"]?.number) })
        #expect(rows == ["bad.mp4": 0, "clip.mov": 2, "p.jpg": nil], "\(rows)")
        let only = try await Self.call("list", ["folder": .string(d.path), "kind": "video"])
        #expect(only["count"]?.number == 2)
        let out = d.appendingPathComponent("Out")
        let x = try await Self.call("export", ["folder": .string(d.path), "out": .string(out.path), "video": "hevc", "video_quality": "low"])
        #expect(x["count"]?.number == 3 && x["failed"]?.number == 1, "\(x.serialized())")
        let made = VideoInfo.read(out.appendingPathComponent("clip.mp4"))
        #expect(abs(made.duration - 1) < 0.05 && made.codec?.contains("HEVC") == true && made.audio != nil, "\(made)")
        let none = d.appendingPathComponent("None")
        _ = try await Self.call("export", ["folder": .string(d.path), "out": .string(none.path), "video": "none"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: none.path).filter { !$0.hasPrefix(".") } == ["p.jpg"])
        await #expect(throws: AgentError.self) { try await Self.call("export", ["folder": .string(d.path), "video": "dpx"]) }
        // stacks and merges leave them out
        _ = try await Self.call("auto-stack", ["folder": .string(d.path), "by": "bracket"])
        #expect(Sidecar.metadata(for: u)?.stack == nil)
    }
}
