import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photo-merge (Photo ▸ Photo Merge) and photo-merge-test-set from the command line and MCP.
@Suite struct PhotoMergeToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }

    @Test func parsesModesAndOptions() throws {
        let (t, a) = try CLI.parse(["photo-merge", "pano", "a.jpg", "b.jpg", "c.jpg", "--projection", "cylindrical",
                                    "--boundary-warp", "40", "--fill-edges", "--auto-crop", "false"])
        #expect(t.name == "photon_photo_merge")
        #expect(a["mode"]?.string == "pano")
        #expect(a["photos"]?.array?.count == 3)
        #expect(a["boundary_warp"]?.number == 40 && a["fill_edges"] == true && a["auto_crop"] == false)
    }

    @Test func hdrMergeFromTheCommandLine() async throws {
        let d = Sandbox.dir()
        let box = Box()
        #expect(await cli(["photo-merge-test-set", "bracket", "synthetic", d.path, "--scene-width", "480", "--scene-height", "320",
                           "--evs", "-2,0,2", "--max-edge", "0"], box) == 0, "\(box.err)")
        let files = try #require(try JSON.parse(box.out.last!)["files"]?.array?.compactMap(\.string))
        #expect(files.count == 3)
        #expect(await cli(["photo-merge", "hdr"] + files + ["--deghost", "medium", "--create-stack", "--preview", d.appendingPathComponent("p.jpg").path], box) == 0, "\(box.err)")
        let out = try JSON.parse(box.out.last!)
        let file = try #require(out["file"]?.string)
        #expect(file.hasSuffix("bracket-1-HDR.dng"))
        // handheld frames: cropped to what all three cover
        let w = out["width"]?.number ?? 0, h = out["height"]?.number ?? 0
        #expect(w < 480 && w > 440 && h < 320 && h > 290, "\(w)×\(h)")
        #expect(out["report"]?["croppedFrom"]?.string == "480×320")
        #expect(out["report"]?["evRange"]?.string.flatMap(Double.init).map { abs($0 - 4) < 0.2 } == true)
        #expect(LinearDNG.isFloatLinear(URL(fileURLWithPath: file)))
        #expect(Sidecar.metadata(for: URL(fileURLWithPath: file))?.stack?.top == true)
        #expect(FileManager.default.fileExists(atPath: d.appendingPathComponent("p.jpg").path))
        // its Exposure runs ±10 EV, a JPEG's ±5
        #expect(await cli(["set-settings", file, "--set", "exposure=-7"], box) == 0, "\(box.err)")
        #expect(await cli(["set-settings", files[0], "--set", "exposure=-7"], box) != 0)
    }

    @Test func panoramaThroughMCP() async throws {
        let d = Sandbox.dir()
        let set = try await Sandbox.call("photon_photo_merge_test_set", [
            "kind": "pano", "source": "synthetic", "folder": .string(d.path), "scene_width": 1600, "scene_height": 800,
            "frames": 3, "total_fov": 90, "frame_fov": 36, "frame_width": 360, "frame_height": 480,
        ])
        let files = try #require(set["files"]?.array)
        let out = try await Sandbox.call("photon_photo_merge", ["mode": "pano", "photos": .array(files), "projection": "cylindrical"])
        #expect(out["file"]?.string?.hasSuffix("pano-1-Pano.dng") == true)
        #expect(out["report"]?["projection"]?.string == "cylindrical")
        #expect(out["crop"]?["w"]?.number != nil)                    // Auto Crop is a crop on the result
        #expect((out["width"]?.number ?? 0) > 600)
    }

    @Test func refusesTooFewPhotos() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg")
        let box = Box()
        #expect(await cli(["photo-merge", "hdr", a.path], box) != 0)
        #expect(box.err.joined().contains("two or more"))
    }
}
