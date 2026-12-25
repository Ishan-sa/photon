import Foundation
import PhotonCore

/// `doc video-timeline` / photon_doc_video_timeline: Window ▸ Timeline's video timeline, and Render Video.
enum DocVideoTimelineTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "create", "delete", "add-video", "add-audio", "remove-audio", "set", "time", "key", "split", "options", "to-frames", "from-frames", "render"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_video_timeline", command: "doc video-timeline",
             summary: "The video timeline (Photoshop's Window ▸ Timeline ▸ Create Video Timeline). Each layer has a bar, from start to end, in which it shows; keyframes for its transform, opacity and style; and a fade at either end. Video layers and audio tracks have clips. Times are seconds, brought to the nearest frame. The document shows the moment the playhead is at: time moves it, and then editing a layer with other commands (doc set, doc move…) makes a keyframe there for every property that has keyframes. So: key a layer's transform at 0, time 2, move the layer, render. action create: five seconds for every layer. add-video: file as a layer, from start. add-audio: file (or a clip's sound) on a track. set: a layer's (or an audio track's) start, end, fade_in, fade_out, volume, mute; move moves the bar to start without trimming it. key: a keyframe for property at at (default the playhead), with what the layer has there; remove, to and hold change one that's there; stop takes all of the property's away. split: Split at Playhead. options: frame_rate, work_start, work_end. to-frames, from-frames: Convert to Frame Animation, Convert to Video Timeline. render: an H.264 or HEVC movie at out (.mp4); works on a frame animation too. Every action answers with the timeline.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "file": prop("string", "add-video, add-audio: the clip or sound; it's copied into the document."),
                "layer": prop("string", "set, key, split: the layer (name, id or #row)."), "above": prop("string", "add-video: the layer it goes above (default on top)."),
                "audio": prop("string", "set, remove-audio: an audio track instead, by name, id or number from 1."),
                "start": prop("number", "set: where the bar begins (trims it, unless move). add-video, add-audio: where it goes (default the playhead)."),
                "end": prop("number", "set: where the bar ends. create: how long every bar is (default 5)."),
                "move": prop("boolean", "set: start moves the bar, keyframes and all."),
                "fade_in": prop("number", "set: the Fade at the beginning, seconds (0 = none)."), "fade_out": prop("number", "set: the Fade at the end, seconds."),
                "volume": prop("number", "set: a video layer's or audio track's volume, 0–100."), "mute": prop("boolean", "set: Mute Audio."),
                "at": prop("number", "time: where the playhead goes. key: which moment (default the playhead). split: where (default the playhead)."),
                "property": prop("string", "key: transform, opacity or style.", ["enum": ["transform", "opacity", "style"]]),
                "remove": prop("boolean", "key: delete the keyframe at at."), "stop": prop("boolean", "key: the stopwatch off, all of the property's keyframes gone."),
                "to": prop("number", "key: move the keyframe at at to this moment."), "hold": prop("boolean", "key: Hold Interpolation, no going over to the next keyframe (false: Linear)."),
                "frame_rate": prop("number", "options: frames a second, 1–60. render: the movie's (default the timeline's)."),
                "work_start": prop("number", "options: the work area's beginning."), "work_end": prop("number", "options: the work area's end (0 = the timeline's)."),
                "out": prop("string", "render: the movie's file."), "existing": ExportArguments.existingProp,
                "format": prop("string", "render: h264 (default) or hevc.", ["enum": ["h264", "hevc"]]), "quality": prop("string", "render: max, high (default), medium or low.", ["enum": ["max", "high", "medium", "low"]]),
                "width": prop("integer", "render: px (default the document's; the height follows when it isn't given)."), "height": prop("integer", "render: px."),
                "work_area": prop("boolean", "render: only the work area."), "sound": prop("boolean", "render: with sound (default true)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "layer"], aliases: ["output": "out"], run: run),
    ]

    static func describe(_ d: PhotonDocument) -> [String: JSON] {
        guard let v = d.video else { return ["timeline": .null] }
        func n(_ x: Double) -> JSON { .number((x * 10_000).rounded() / 10_000) }
        let layers = DocOperations.rows(d).compactMap { row -> JSON? in
            guard let k = v[row.layer.id] else { return nil }
            var o: [String: JSON] = ["layer": .string(row.layer.name), "id": .string(k.id.uuidString), "start": n(k.start), "end": n(k.end)]
            if k.fadeIn > 0 { o["fadeIn"] = n(k.fadeIn) }
            if k.fadeOut > 0 { o["fadeOut"] = n(k.fadeOut) }
            for p in VideoTimeline.Property.allCases where k.animates(p) {
                o[p.rawValue] = .array(k.times(p).map { t in k.holds(p, at: t) ? .object(["at": n(t), "hold": true]) : .object(["at": n(t)]) })
            }
            if let m = d.clip(of: k) {
                o["clip"] = .object(["from": n(m.sourceStart), "seconds": n(m.length), "sound": .bool(m.hasSound), "volume": n(m.volume * 100), "mute": .bool(m.mute)])
            }
            return .object(o)
        }
        let audio = v.audio.map { a -> JSON in
            .object(["name": .string(a.name), "id": .string(a.id.uuidString), "start": n(a.start), "end": n(a.end), "from": n(a.sourceStart), "seconds": n(a.length),
                     "fadeIn": n(a.fadeIn), "fadeOut": n(a.fadeOut), "volume": n(a.volume * 100), "mute": .bool(a.mute)])
        }
        return ["timeline": .object(["frameRate": n(v.frameRate), "time": n(v.time), "timecode": .string(v.timecode(v.time)), "seconds": n(v.duration), "frames": .number(Double(v.frameCount)),
                                     "workArea": .array([n(v.workArea.lowerBound), n(v.workArea.upperBound)]), "layers": .array(layers), "audio": .array(audio)])]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard actions.contains(action) else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        var d = try DocOperations.open(a)
        func time(_ k: String) throws -> Double? {
            let t = try a.optDouble(k)
            if let t { try Operations.checkRange(k, t, 0...VideoTimeline.longest) }
            return t
        }
        func done(save: Bool = true, _ more: [String: JSON] = [:], layer: UUID? = nil) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            return try DocOperations.result(d, describe(d.doc).merging(more) { $1 }, layer: layer)
        }
        func layer() throws -> DocLayer { try DocOperations.resolve(d.doc, try a.string("layer")) }
        func audio() throws -> Int {
            let r = try a.string("audio"), all = d.doc.video?.audio ?? []
            if let i = all.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(r) == .orderedSame }) ?? all.firstIndex(where: { $0.name.caseInsensitiveCompare(r) == .orderedSame }) { return i }
            if let n = Int(r), all.indices.contains(n - 1) { return n - 1 }
            throw AgentError.notFound("There's no audio track “\(r)”; the timeline has \(all.count).")
        }
        do {
            switch action {
            case "list": return try done(save: false)
            case "create": try d.doc.createVideoTimeline(seconds: max(0.1, time("end") ?? 5))
            case "from-frames":
                let lost = try d.doc.convertToVideoTimeline()
                return try done(lost.isEmpty ? [:] : ["warnings": .array(lost.map { .string($0) })])
            case "add-video":
                let above = try a.optString("above").map { try DocOperations.resolve(d.doc, $0).id }
                let id = try d.doc.addVideoLayer(Operations.path(try a.string("file")), above: above, start: time("start"), into: d.package)
                return try done(layer: id)
            case "render": return try render(a, d.doc, d.package) { try done(save: false, $0) }
            default: break
            }
            guard let v = d.doc.video else { throw VideoTimelineError.none }
            switch action {
            case "delete": d.doc.deleteVideoTimeline()
            case "to-frames": try d.doc.convertToFrameAnimation()
            case "add-audio": try d.doc.addAudio(Operations.path(try a.string("file")), start: time("start"), into: d.package)
            case "remove-audio":
                let i = try audio()
                d.doc.video!.audio.remove(at: i)
                d.doc.setTime(v.time)
            case "time":
                guard let t = try time("at") else { throw AgentError.badArgument("time needs at, seconds.") }
                d.doc.setTime(t)
            case "options":
                let rate = try a.optDouble("frame_rate"), from = try time("work_start"), to = try time("work_end")
                guard rate != nil || from != nil || to != nil else { throw AgentError.badArgument("options needs frame_rate, work_start or work_end.") }
                if let rate { try Operations.checkRange("frame_rate", rate, 1...60); try d.doc.setFrameRate(rate) }
                if let from { d.doc.video!.workStart = from == 0 ? nil : v.snap(from) }
                if let to { d.doc.video!.workEnd = to == 0 ? nil : v.snap(to) }
            case "split":
                let was = v.time, l = try layer()
                if let t = try time("at") { d.doc.setTime(t) }
                let id = try d.doc.splitAtPlayhead(l.id)
                d.doc.setTime(was)
                return try done(layer: id)
            case "set":
                // (found before: `set` has the document to itself)
                let track = a.has("audio") ? try audio() : nil, l = track == nil ? try layer() : nil
                try set(a, &d.doc, layer: l, audio: track, time: time)
            case "key":
                let l = try layer()
                guard let p = VideoTimeline.Property(rawValue: try a.string("property").lowercased()) else { throw AgentError.badArgument("property is transform, opacity or style.") }
                let at = try time("at") ?? v.time
                if a.has("stop"), try a.bool("stop") { try d.doc.setStopwatch(l.id, p, false) }
                else if a.has("remove"), try a.bool("remove") { try d.doc.editKeyframe(l.id, p, at: at) }
                else if a.has("to") || a.has("hold") { try d.doc.editKeyframe(l.id, p, at: at, to: time("to"), hold: a.has("hold") ? try a.bool("hold") : nil) }
                else {
                    d.doc.setTime(at)
                    try d.doc.addKeyframe(l.id, p)
                    d.doc.setTime(v.time)
                }
            default: break
            }
        } catch let e as VideoTimelineError { throw AgentError.badArgument(e.localizedDescription) } catch let e as VideoError { throw AgentError.badArgument(e.localizedDescription) }
        catch let e as FrameError { throw AgentError.badArgument(e.localizedDescription) }
        return try done()
    }

    private static func set(_ a: Arguments, _ d: inout PhotonDocument, layer: DocLayer?, audio: Int?, time: (String) throws -> Double?) throws {
        let volume = try a.optDouble("volume")
        if let volume { try Operations.checkRange("volume", volume, 0...100) }
        let mute = a.has("mute") ? try a.bool("mute") : nil, move = a.has("move") ? try a.bool("move") : false
        let start = try time("start"), end = try time("end"), fadeIn = try time("fade_in"), fadeOut = try time("fade_out")
        guard start != nil || end != nil || fadeIn != nil || fadeOut != nil || volume != nil || mute != nil else { throw AgentError.badArgument("set needs start, end, fade_in, fade_out, volume or mute.") }
        guard !move || start != nil && end == nil else { throw AgentError.badArgument("move goes with start alone.") }
        if let i = audio {
            let id = d.video!.audio[i].id
            if let start, move { try d.moveAudio(id, to: start) } else if start != nil || end != nil { try d.trimAudio(id, start: start, end: end) }
            if fadeIn != nil || fadeOut != nil { try d.setAudioFade(id, in: fadeIn, out: fadeOut) }
            if let volume { d.video!.audio[i].volume = volume / 100 }
            if let mute { d.video!.audio[i].mute = mute }
            return
        }
        guard let l = layer else { return }
        if let start, move { try d.moveBar(l.id, to: start) } else if start != nil || end != nil { try d.trimBar(l.id, start: start, end: end) }
        if fadeIn != nil || fadeOut != nil { try d.setFade(l.id, in: fadeIn, out: fadeOut) }
        if volume != nil || mute != nil {
            guard let i = d.video!.tracks.firstIndex(where: { $0.id == l.id }), d.clip(of: d.video!.tracks[i]) != nil else { throw AgentError.badArgument("“\(l.name)” isn't a video layer, so it has no sound.") }
            if let volume { d.video!.tracks[i].media!.volume = volume / 100 }
            if let mute { d.video!.tracks[i].media!.mute = mute }
        }
    }

    private static func render(_ a: Arguments, _ doc: PhotonDocument, _ package: DocumentPackage, done: ([String: JSON]) throws -> ToolOutput) throws -> ToolOutput {
        guard doc.video != nil || doc.animation != nil else { throw VideoTimelineError.none }
        var url = Operations.path(try a.string("out"))
        if url.pathExtension.isEmpty { url = url.appendingPathExtension("mp4") }
        guard url.pathExtension.lowercased() == "mp4" else { throw AgentError.badArgument("render writes an .mp4 file.") }
        var o = RenderVideoOptions()
        if let f = try a.optString("format")?.lowercased() { guard f == "h264" || f == "hevc" else { throw AgentError.badArgument("format is h264 or hevc, not “\(f)”.") }; o.format = f == "hevc" ? .hevc : .h264 }
        if let q = try a.optString("quality")?.lowercased() { guard let v = VideoExportOptions.Quality(rawValue: q) else { throw AgentError.badArgument("quality is max, high, medium or low, not “\(q)”.") }; o.quality = v }
        for (k, p) in [("width", \RenderVideoOptions.width), ("height", \.height)] as [(String, WritableKeyPath<RenderVideoOptions, Int?>)] {
            if let n = try a.optInt(k) { guard (2...16384).contains(n) else { throw AgentError.badArgument("\(k) is 2 to 16384 px.") }; o[keyPath: p] = n }
        }
        if let r = try a.optDouble("frame_rate") { try Operations.checkRange("frame_rate", r, 1...60); o.frameRate = r }
        if a.has("work_area") { o.workArea = try a.bool("work_area") }
        if a.has("sound") { o.sound = try a.bool("sound") }
        if let p = o.problem(doc) { throw AgentError.badArgument(p) }
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
        guard let to = ExportArguments.place(url, try ExportArguments.existing(a)) else {
            return try done(["skipped": true, "path": .string(url.path), "note": "A file with this name is already there, so nothing was saved."])
        }
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        var made: VideoExporter.Output?
        do { try SafeFiles.replacing(to) { made = try VideoTimelineExporter.write(doc, package: package, o, to: $0) } } catch { throw AgentError.badArgument(error.localizedDescription) }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: to.path))?[.size] as? NSNumber)?.doubleValue ?? 0
        return try done(["path": .string(to.path), "bytes": .number(bytes), "width": .number(Double(made?.size.width ?? 0)), "height": .number(Double(made?.size.height ?? 0)),
                         "frames": .number(Double(made?.frames ?? 0)), "seconds": .number(made?.duration ?? 0), "format": .string(o.format.rawValue)])
    }
}
