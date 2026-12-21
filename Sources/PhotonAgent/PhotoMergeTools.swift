import Foundation
import PhotonCore

/// Lightroom Classic's Photo ▸ Photo Merge from the command line and MCP: HDR, Panorama and HDR
/// Panorama, writing the floating-point DNG beside the first photo as the app does.
///
///     photon-cli photo-merge hdr a.ARW b.ARW c.ARW --deghost medium --create-stack
///     photon-cli photo-merge pano p1.jpg p2.jpg p3.jpg --projection cylindrical --boundary-warp 60
///     photon-cli photo-merge hdr-pano *.ARW
///     photon-cli photo-merge-test-set bracket photo.jpg ~/scratch/hdr --evs -2,0,2
enum PhotoMergeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_photo_merge", command: "photo-merge",
             summary: """
             Photo ▸ Photo Merge (Lightroom Classic): merges photos into a floating-point (16-bit float) linear DNG that develops like a RAW with Exposure ±10 EV. \
             mode hdr: a bracket → "<first>-HDR.dng" (Auto Align, Auto Settings = Auto Tone, Deghost Amount none/low/medium/high). \
             pano: overlapping photos → "<first>-Pano.dng" (projection spherical/cylindrical/perspective or auto, Boundary Warp 0–100, Fill Edges, Auto Crop as a crop on the result). \
             hdr-pano: brackets grouped automatically (by exposure pattern), each merged to HDR, then stitched → "<first>-HDR-Pano.dng". \
             Create Stack stacks the sources under the result. Returns the file, its size, the settings written and what the merge found (gains, alignment, projection, seams).
             """,
             properties: [
                "mode": prop("string", "hdr, pano or hdr-pano.", ["enum": ["hdr", "pano", "hdr-pano"]]),
                "photos": prop(["array", "string"], "The photos (RAW, JPEG, TIFF…), two or more.", ["items": ["type": "string"]]),
                "auto_align": prop("boolean", "HDR: Auto Align (default true)."),
                "auto_settings": prop("boolean", "Auto Settings: Auto Tone on the result (default true)."),
                "deghost": prop("string", "HDR: Deghost Amount (default none).", ["enum": ["none", "low", "medium", "high"]]),
                "create_stack": prop("boolean", "Create Stack (default false)."),
                "projection": prop("string", "Pano: auto (Auto Select Projection, default), spherical, cylindrical or perspective.", ["enum": ["auto", "spherical", "cylindrical", "perspective"]]),
                "boundary_warp": prop("number", "Pano: Boundary Warp 0–100 (default 0)."),
                "fill_edges": prop("boolean", "Pano: Fill Edges with content-aware fill (default false)."),
                "auto_crop": prop("boolean", "Pano: Auto Crop (default true): a crop on the result, as Lightroom's."),
                "output": prop("string", "Where to write the DNG (default beside the first photo, Lightroom's name)."),
                "preview": prop("string", "Also save an sRGB JPEG of the developed result here."),
             ],
             required: ["mode", "photos"], positionals: ["mode", "photos"], aliases: [:], run: merge),
        Tool(name: "photon_photo_merge_test_set", command: "photo-merge-test-set",
             summary: "Makes a test set for Photo Merge from one photo: kind bracket (JPEGs at the EVs, clipping, noise, a small handheld shift/turn per frame and a moving red ball, with EXIF) or pano (frames of a rotating camera looking at the photo as a wide view, with overlap, pitch/roll jitter and exposure drift). Writes into `folder`; returns the files and the ground truth.",
             properties: [
                "kind": prop("string", "bracket or pano.", ["enum": ["bracket", "pano"]]),
                "source": prop("string", "The photo to make it from, or “synthetic” for a drawn scene (scene_width × scene_height)."),
                "scene_width": prop("number", "synthetic: width (default 1800)."),
                "scene_height": prop("number", "synthetic: height (default 1200)."),
                "seed": prop("number", "synthetic: the scene's random seed (default 11)."),
                "folder": prop("string", "Folder for the files (made if missing)."),
                "evs": prop(["array", "string"], "bracket: EVs (default -2,0,2).", ["items": ["type": "number"]]),
                "max_edge": prop("number", "bracket: long edge in pixels (default 2048; 0 = the photo's size)."),
                "no_shift": prop("boolean", "bracket: no handheld movement."),
                "no_ball": prop("boolean", "bracket: no moving object."),
                "start_second": prop("number", "bracket: capture time of the first frame, seconds after 10:00 (default 0), so several brackets keep their order."),
                "frames": prop("number", "pano: frames (default 6)."),
                "rows": prop("number", "pano: rows (default 1)."),
                "total_fov": prop("number", "pano: the photo's field of view in degrees (default 110)."),
                "frame_fov": prop("number", "pano: each frame's horizontal field of view (default 32)."),
                "frame_width": prop("number", "pano: frame width (default 1200)."),
                "frame_height": prop("number", "pano: frame height (default 1600)."),
                "name": prop("string", "File name stem."),
             ],
             required: ["kind", "source", "folder"], positionals: ["kind", "source", "folder"], aliases: [:], run: testSet),
    ]

    static func optBool(_ a: Arguments, _ k: String, _ d: Bool) throws -> Bool { a.has(k) ? try a.bool(k) : d }

    static func merge(_ a: Arguments) throws -> ToolOutput {
        let mode = try a.string("mode").lowercased()
        guard let kind = PhotoMergeKind(rawValue: mode) else { throw AgentError.badArgument("mode is hdr, pano or hdr-pano, not “\(mode)”.") }
        let urls = try a.strings("photos").map { try PhotoRef.resolve($0).master }
        guard urls.count >= 2 else { throw AgentError.badArgument(PhotoMergeError.needTwo.localizedDescription) }
        var hdr = HDRMergeOptions()
        hdr.autoAlign = try optBool(a, "auto_align", true)
        hdr.autoSettings = try optBool(a, "auto_settings", true)
        hdr.createStack = try optBool(a, "create_stack", false)
        if let d = try a.optString("deghost") {
            guard let v = HDRMergeOptions.Deghost(rawValue: d.lowercased()) else { throw AgentError.badArgument("deghost is none, low, medium or high.") }
            hdr.deghost = v
        }
        var pano = PanoMergeOptions()
        pano.autoSettings = hdr.autoSettings
        pano.createStack = hdr.createStack
        if let p = try a.optString("projection")?.lowercased() {
            if p == "auto" { pano.autoSelectProjection = true } else {
                guard let v = PanoMergeOptions.Projection(rawValue: p) else { throw AgentError.badArgument("projection is auto, spherical, cylindrical or perspective.") }
                pano.autoSelectProjection = false; pano.projection = v
            }
        }
        if let b = try a.optDouble("boundary_warp") { pano.boundaryWarp = min(max(b, 0), 100) }
        pano.fillEdges = try optBool(a, "fill_edges", false)
        pano.autoCrop = try optBool(a, "auto_crop", true)
        let output = try a.optString("output").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let out: PhotoMerge.Output
        switch kind {
        case .hdr: out = try PhotoMerge.mergeHDR(urls, options: hdr, output: output)
        case .pano: out = try PhotoMerge.mergePano(urls, options: pano, output: output)
        case .hdrPano: out = try PhotoMerge.mergeHDRPano(urls, hdr: hdr, pano: pano, output: output)
        }
        if let p = try a.optString("preview") {
            let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            try PhotoMerge.writePreviewJPEG(out.url, to: url)
        }
        var report: [String: JSON] = [:]
        for (k, v) in out.report { report[k] = .string(v) }
        return ToolOutput(.object([
            "file": .string(out.url.path), "width": .number(Double(out.width)), "height": .number(Double(out.height)),
            "seconds": .number((out.seconds * 100).rounded() / 100),
            "exposure": .number(out.settings.light.exposure), "contrast": .number(out.settings.light.contrast),
            "highlights": .number(out.settings.light.highlights), "shadows": .number(out.settings.light.shadows),
            "whites": .number(out.settings.light.whites), "blacks": .number(out.settings.light.blacks),
            "crop": out.settings.crop.isFull ? .null : .object(["x": .number(out.settings.crop.x), "y": .number(out.settings.crop.y),
                                                                 "w": .number(out.settings.crop.w), "h": .number(out.settings.crop.h)]),
            "stacked": .bool(hdr.createStack),
            "report": .object(report),
        ]))
    }

    static func testSet(_ a: Arguments) throws -> ToolOutput {
        let kind = try a.string("kind").lowercased()
        var src = URL(fileURLWithPath: (try a.string("source") as NSString).expandingTildeInPath)
        let dir = URL(fileURLWithPath: (try a.string("folder") as NSString).expandingTildeInPath)
        if try a.string("source") == "synthetic" {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            src = dir.appendingPathComponent("scene.jpg")
            try PhotoMergeSynth.writeScene(to: src, width: try a.optInt("scene_width") ?? 1800, height: try a.optInt("scene_height") ?? 1200,
                                           seed: UInt64(try a.optInt("seed") ?? 11))
        }
        let name = try a.optString("name")
        switch kind {
        case "bracket":
            var evs: [Double] = [-2, 0, 2]
            if let v = a.raw["evs"], !v.isNull { evs = try a.numbers(v, "evs") }
            let edge = try a.optDouble("max_edge") ?? 2048
            let b = try PhotoMergeSynth.bracket(from: src, to: dir, name: name ?? "bracket", evs: evs, maxEdge: edge > 0 ? CGFloat(edge) : nil,
                                                shift: !(try a.bool("no_shift")), movingObject: !(try a.bool("no_ball")),
                                                startSecond: try a.optInt("start_second") ?? 0)
            return ToolOutput(.object([
                "files": .array(b.urls.map { .string($0.path) }), "evs": .array(b.evs.map { .number($0) }),
                "shifts": .array(b.transforms.map { t in let p = t.inverse().apply(0, 0); return .string(String(format: "%.1f,%.1f", p.x, p.y)) }),
            ]))
        case "pano":
            let p = try PhotoMergeSynth.panorama(from: src, to: dir, name: name ?? "pano", frames: try a.optInt("frames") ?? 6,
                                                 totalFOV: try a.optDouble("total_fov") ?? 110, frameFOV: try a.optDouble("frame_fov") ?? 32,
                                                 frameSize: CGSize(width: try a.optDouble("frame_width") ?? 1200, height: try a.optDouble("frame_height") ?? 1600),
                                                 rows: try a.optInt("rows") ?? 1)
            return ToolOutput(.object([
                "files": .array(p.urls.map { .string($0.path) }), "focal": .number(p.focal),
                "exposureDriftEV": .array(p.gainsEV.map { .number(($0 * 1000).rounded() / 1000) }),
            ]))
        default:
            throw AgentError.badArgument("kind is bracket or pano.")
        }
    }
}
