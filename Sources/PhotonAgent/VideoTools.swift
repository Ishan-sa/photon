import Foundation
import PhotonCore

/// The Loupe's playback bar from the command line and MCP: a clip's facts, its trim and poster frame, Capture Frame.
/// Its settings are `set-settings`, `apply-preset`, `sync-settings` and `auto-tone`, as a photo's, and it exports
/// with `export` (video, video_quality). Nothing changes the clip's file.
///
///     photon-cli video clip.mov
///     photon-cli video clip.mov trim --start 2.5 --end 0:14.5
///     photon-cli video clip.mov poster --at 3
///     photon-cli video clip.mov capture --at 3
enum VideoTools {
    static let actions = ["info", "trim", "poster", "capture"]

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_video", command: "video",
             summary: "A video clip (.mov, .mp4, .m4v, .avi, .mts, .m2ts): info (length, size, frame rate, codec, audio, capture date, trim, poster frame); trim to start…end, or reset; poster sets the frame its thumbnail shows; capture saves the frame at a time as a JPEG beside the clip, stacked with it, with the clip's settings. The clip's own file is never changed.",
             properties: [
                "photo": prop("string", "Path to the clip, or a virtual copy's id."),
                "action": prop("string", "One of \(actions.joined(separator: ", ")) (default info).", ["enum": .array(actions.map { .string($0) })]),
                "start": prop(["number", "string"], "trim: where it begins, in seconds or as m:ss.s (default: as it is)."),
                "end": prop(["number", "string"], "trim: where it ends."),
                "at": prop(["number", "string"], "poster, capture: which frame, in seconds or as m:ss.s from the clip's beginning. capture without it takes the poster frame."),
                "reset": prop("boolean", "trim: all of the clip again. poster: the first frame again."),
             ],
             required: ["photo"], positionals: ["photo", "action"], aliases: ["clip": "photo"], run: run),
    ]

    /// Commands that only make sense on a photo, by command: asked for a clip, they say so before they start.
    static let photosOnly: Set<String> = [
        "add-layer", "arrange-layer", "auto-straighten", "crop", "enhance", "hdr", "lens-blur", "people", "remove", "remove-layer", "retouch",
        "rotate", "save-xmp", "straighten", "subject-mask", "update-layer", "upright", "visualize-spots",
    ]

    /// Seconds given as a number, "12.5" or "1:02.5".
    static func seconds(_ v: JSON?, _ name: String) throws -> Double? {
        guard let v, !v.isNull else { return nil }
        if let n = v.number, n.isFinite, n >= 0 { return n }
        let parts = (v.string ?? "").split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0.map { $0 >= 0 && $0.isFinite } ?? false }) else {
            throw AgentError.badArgument("“\(name)” is a time in seconds, or m:ss.s such as 1:02.5.")
        }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        guard ref.item.isVideo else { throw AgentError.badArgument("\(ref.id.lastPathComponent) isn't a video.") }
        let action = try a.optString("action")?.lowercased() ?? "info"
        guard actions.contains(action) else { throw AgentError.badArgument("The action is one of \(actions.joined(separator: ", ")), not “\(action)”.") }
        let info = VideoInfo.read(ref.master)
        if action != "info", let p = info.problem { throw AgentError.badArgument(p) }
        func inside(_ name: String) throws -> Double? {
            guard let t = try seconds(a.raw[name], name) else { return nil }
            guard t <= info.duration + 0.001 else { throw AgentError.badArgument("“\(name)” is \(t) s, and the clip is \(rounded(info.duration)) s long.") }
            return min(t, info.duration)
        }
        var extra: [String: JSON] = ["action": .string(action)]
        switch action {
        case "trim":
            let start = try inside("start"), end = try inside("end"), reset = try a.bool("reset")
            guard reset != (start != nil || end != nil) else { throw AgentError.badArgument("Give start and/or end, or reset.") }
            var e = try ref.settings()
            let r = e.clip.range(duration: info.duration), from = start ?? r.lowerBound, to = end ?? r.upperBound
            guard reset || to - from >= min(VideoEdits.shortest, info.duration) else { throw AgentError.badArgument("The end has to be at least \(VideoEdits.shortest) s after the start.") }
            e.setTrim(start: reset ? nil : from, end: reset ? nil : to, duration: info.duration)
            try ref.save(e)
        case "poster":
            let at = try inside("at"), reset = try a.bool("reset")
            guard reset != (at != nil) else { throw AgentError.badArgument("Give at (a time), or reset.") }
            var e = try ref.settings()
            e.clip.poster = at
            try ref.save(e)
        case "capture":
            let e = try ref.settings()
            let made = try VideoCapture.capture(ref.id, at: try inside("at") ?? e.clip.posterTime(duration: info.duration), settings: e)
            extra["captured"] = .string(made.photo.path)
            extra["at"] = .number(rounded(made.seconds))
        default: break
        }
        extra["video"] = json(info, try ref.settings().clip)
        return ToolOutput(Operations.result(ref, extra))
    }

    static func rounded(_ s: Double) -> Double { (s * 1000).rounded() / 1000 }

    static func json(_ i: VideoInfo, _ e: VideoEdits) -> JSON {
        if let p = i.problem { return .object(["playable": false, "problem": .string(p)]) }
        let r = e.range(duration: i.duration)
        var o: [String: JSON] = [
            "playable": true, "duration": .number(rounded(i.duration)), "length": .string(VideoInfo.clock(i.duration)),
            "width": .number(Double(i.size.width)), "height": .number(Double(i.size.height)), "frameRate": .number(rounded(i.frameRate)),
            "bitRate": .number(i.bitRate.rounded()), "hdr": .bool(i.isHDR), "audio": .string(i.audio ?? "none"),
            "trimmed": .bool(e.isTrimmed), "start": .number(rounded(r.lowerBound)), "end": .number(rounded(r.upperBound)),
            "kept": .number(rounded(r.upperBound - r.lowerBound)), "poster": .number(rounded(e.posterTime(duration: i.duration))),
        ]
        if let c = i.codec { o["codec"] = .string(c) }
        if let d = i.captureDate { o["captureDate"] = .string(ISO8601DateFormatter().string(from: d)) }
        if let c = i.camera { o["camera"] = .string(c) }
        return .object(o)
    }
}
