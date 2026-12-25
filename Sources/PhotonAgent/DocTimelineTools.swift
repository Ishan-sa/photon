import Foundation
import PhotonCore

/// `doc timeline` / photon_doc_timeline: Window ▸ Timeline's frame animation.
enum DocTimelineTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "create", "delete-animation", "new", "delete", "select", "set", "options", "copy", "move", "reverse", "tween", "from-layers", "to-layers", "match", "export"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_timeline", command: "doc timeline",
             summary: "Frame animation (Photoshop's Window ▸ Timeline). Each frame keeps which layers show, where they are, and their opacity, blending and styles; pixels, text and masks are the same in all of them. The document always shows the current frame, and editing its layers (doc set, doc move…) changes that frame: so new, edit the layers, new, edit again; or from-layers for a frame per layer. action create: the first frame, from the layers as they are. new: a copy of each of frames, after the last of them (the first copy becomes the current frame). select: show a frame. set: delay and disposal of frames. options: loops, Optimize Animation, Propagate Frame 1 and the layer options. copy: frames again, before or after frame at, or replacing it. move: frames to place to. reverse: frames, or all. tween: frames between two, with position, opacity and effects going evenly from one to the other. to-layers: Flatten Frames Into Layers. match: layers in every frame as they are in this one. delete, delete-animation. export: gif, png (animated PNG) or heics at out; doc save-for-web has a GIF's other settings. Every action answers with the frames.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "frames": prop(["string", "array", "integer"], "Which frames, from 1: 3, 2-5, 1,4 or all (default the current one; reverse: all).", ["items": ["type": ["string", "integer"]]]),
                "delay": prop("number", "new, set, from-layers: how long the frames show, seconds (0–240; 0 = No delay)."),
                "disposal": prop("string", "set: what happens to a frame before the next is drawn: automatic, doNotDispose or dispose.", ["enum": ["automatic", "doNotDispose", "dispose"]]),
                "loops": prop("integer", "options: how many times it plays; 0 = Forever."),
                "bounding_box": prop("boolean", "options: Optimize Animation, Bounding Box."), "redundant_pixels": prop("boolean", "options: Optimize Animation, Redundant Pixel Removal."),
                "propagate_frame1": prop("boolean", "options: a change in frame 1 goes into the others."),
                "new_layers_in_all_frames": prop("boolean", "options: New Layers Visible in All Frames."), "new_layer_per_frame": prop("boolean", "options: Create New Layer for Each New Frame."),
                "to": prop("integer", "move: the frames' new place, from 1."),
                "at": prop("integer", "copy: the frame they go next to (default the last of them)."),
                "paste": prop("string", "copy: after (default), before or replace.", ["enum": ["after", "before", "replace"]]),
                "with": prop("string", "tween: selection (default with two frames or more), next, previous or first (from the last frame back to the first).", ["enum": ["selection", "next", "previous", "first"]]),
                "count": prop("integer", "tween: frames to add (default 5). With three frames or more selected, the ones between are made again."),
                "parameters": prop(["string", "array"], "tween: position, opacity, effects (default all). match: position, visibility, appearance (default all).", ["items": ["type": "string"]]),
                "layers": prop(["string", "array"], "tween: only these layers (default all). match: which layers.", ["items": ["type": "string"]]),
                "out": prop("string", "export: the file."), "existing": ExportArguments.existingProp,
                "format": prop("string", "export: gif, png or heics (default from out's extension, else gif).", ["enum": ["gif", "png", "heics"]]),
                "percent": prop("number", "export: size, % (default 100)."), "quality": prop("number", "export: HEICS quality 0–100 (default 80)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "frames"], aliases: ["frame": "frames", "layer": "layers"], run: run),
    ]

    /// Frame numbers: 3, "2-5", "1,4", "all".
    static func frames(_ a: Arguments, _ an: FrameAnimation) throws -> [Int]? {
        guard a.has("frames") else { return nil }
        // over MCP they can be numbers
        let given = a.raw["frames"].map { $0.array ?? [$0] } ?? []
        let words = try given.map { v -> String in
            if let s = v.string { return s }
            guard let n = v.number, let i = Int(exactly: n) else { throw AgentError.badArgument("frames is like 3, 2-5, 1,4 or all.") }
            return String(i)
        }.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        var out: [Int] = []
        for w in words {
            if w.lowercased() == "all" { return Array(an.frames.indices) }
            let ends = w.replacingOccurrences(of: "–", with: "-").split(separator: "-").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard ends.count == 1 || ends.count == 2, let x = ends[0], let y = ends.last! else { throw AgentError.badArgument("frames is like 3, 2-5, 1,4 or all, not “\(w)”.") }
            for n in [x, y] where !an.frames.indices.contains(n - 1) { throw AgentError.notFound("There's no frame \(n); the animation has \(an.frames.count).") }
            out += Array(min(x, y)...max(x, y)).map { $0 - 1 }
        }
        guard !out.isEmpty else { throw AgentError.badArgument("frames is empty.") }
        return Array(Set(out)).sorted()
    }

    static func describe(_ d: PhotonDocument) -> [String: JSON] {
        guard let a = d.animation else { return ["frames": .array([])] }
        let frames = a.frames.enumerated().map { i, f -> JSON in
            let hidden = d.allLayers.filter { l in f.layers.first { $0.id == l.id }.map { !$0.visible } ?? !l.visible }.map { JSON.string($0.name) }
            var o: [String: JSON] = ["frame": .number(Double(i + 1)), "delay": .number(f.delay), "current": .bool(f.id == a.current)]
            if f.disposal != .automatic { o["disposal"] = .string(f.disposal.rawValue) }
            if !hidden.isEmpty { o["hiddenLayers"] = .array(hidden) }
            return .object(o)
        }
        return ["frames": .array(frames), "current": .number(Double(a.currentIndex + 1)), "loops": .number(Double(a.loops)), "looping": .string(a.loopsLabel), "seconds": .number(a.duration),
                "propagateFrame1": .bool(a.propagateFrame1), "newLayersInAllFrames": .bool(a.newLayersInAllFrames), "newLayerPerFrame": .bool(a.newLayerPerFrame),
                "boundingBox": .bool(a.boundingBox), "redundantPixels": .bool(a.redundantPixels)]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard actions.contains(action) else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        var d = try DocOperations.open(a)
        func done(save: Bool = true, _ more: [String: JSON] = [:]) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            return try DocOperations.result(d, describe(d.doc).merging(more) { $1 })
        }
        if action == "list" { return try done(save: false) }
        if d.doc.canvas.isFlat { throw AgentError.badArgument(VideoTimelineError.mode(d.doc.canvas.modeName).localizedDescription) }
        if action == "create" {
            guard d.doc.animation == nil else { throw AgentError.badArgument("The document has a frame animation already (action list).") }
            guard !d.doc.layers.isEmpty else { throw AgentError.badArgument(FrameError.oneLayer.localizedDescription) }
            d.doc.createFrameAnimation()
            return try done()
        }
        // from-layers is where many start
        if action == "from-layers", d.doc.animation == nil { d.doc.createFrameAnimation() }
        guard let an = d.doc.animation else { throw AgentError.badArgument("The document has no frame animation (action create, or from-layers).") }
        let picked = try frames(a, an), at = picked ?? [an.currentIndex], ids = Set(at.map { an.frames[$0].id })
        let delay = try a.optDouble("delay")
        if let delay { try Operations.checkRange("delay", delay, 0...240) }
        func words(_ k: String, _ known: [String]) throws -> Set<String>? {
            guard a.has(k) else { return nil }
            let w = try a.strings(k).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
            for x in w where !known.contains(x) { throw AgentError.badArgument("\(k) are \(known.joined(separator: ", ")), not “\(x)”.") }
            return Set(w)
        }
        func layers() throws -> Set<UUID>? { a.has("layers") ? Set(try a.strings("layers").map { try DocOperations.resolve(d.doc, $0).id }) : nil }

        do {
            switch action {
            case "delete-animation": d.doc.deleteFrameAnimation()
            case "new":
                let made = try d.doc.newFrames(from: ids)
                if let delay { for i in d.doc.animation!.frames.indices where made.contains(d.doc.animation!.frames[i].id) { d.doc.animation!.frames[i].delay = FrameAnimation.valid(delay: delay) } }
            case "delete":
                guard ids.count < an.frames.count else { throw AgentError.badArgument("An animation keeps at least one frame (delete-animation takes it all away).") }
                try d.doc.deleteFrames(ids)
            case "select":
                guard at.count == 1, picked != nil else { throw AgentError.badArgument("select needs one frame.") }
                try d.doc.selectFrame(an.frames[at[0]].id)
            case "set":
                let how = try a.optString("disposal").map { s in
                    guard let v = FrameAnimation.Disposal.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else { throw AgentError.badArgument("disposal is automatic, doNotDispose or dispose, not “\(s)”.") }
                    return v
                }
                guard delay != nil || how != nil else { throw AgentError.badArgument("set needs delay or disposal.") }
                for i in at {
                    if let delay { d.doc.animation!.frames[i].delay = FrameAnimation.valid(delay: delay) }
                    if let how { d.doc.animation!.frames[i].disposal = how }
                }
            case "options":
                var n = an
                if let l = try a.optInt("loops") { guard (0...9999).contains(l) else { throw AgentError.badArgument("loops is 0 (Forever) to 9999.") }; n.loops = l }
                for (k, p) in [("bounding_box", \FrameAnimation.boundingBox), ("redundant_pixels", \.redundantPixels), ("propagate_frame1", \.propagateFrame1),
                               ("new_layers_in_all_frames", \.newLayersInAllFrames), ("new_layer_per_frame", \.newLayerPerFrame)] as [(String, WritableKeyPath<FrameAnimation, Bool>)] where a.has(k) { n[keyPath: p] = try a.bool(k) }
                guard n != an || a.has("loops") else { throw AgentError.badArgument("options needs loops, bounding_box, redundant_pixels, propagate_frame1, new_layers_in_all_frames or new_layer_per_frame.") }
                d.doc.animation = n
            case "copy":
                let to = try a.optInt("at") ?? (at.last! + 1)
                guard an.frames.indices.contains(to - 1) else { throw AgentError.notFound("There's no frame \(to); the animation has \(an.frames.count).") }
                let how: PhotonDocument.FramePaste
                switch try a.optString("paste")?.lowercased() ?? "after" {
                case "after": how = .after
                case "before": how = .before
                case "replace": how = .replace
                case let s: throw AgentError.badArgument("paste is after, before or replace, not “\(s)”.")
                }
                try d.doc.pasteFrames(at.map { an.frames[$0] }, how, at: [an.frames[to - 1].id])
            case "move":
                guard let to = try a.optInt("to"), (1...an.frames.count).contains(to) else { throw AgentError.badArgument("move needs to, the new place: 1 to \(an.frames.count).") }
                // the place counts without the frames being moved
                let rest = an.frames.indices.filter { !at.contains($0) }
                try d.doc.moveFrames(ids, to: to - 1 < rest.count ? rest[to - 1] : an.frames.count)
            case "reverse": try d.doc.reverseFrames(picked == nil ? [] : ids)
            case "tween":
                var o = TweenOptions()
                if let n = try a.optInt("count") { guard (1...999).contains(n) else { throw AgentError.badArgument("count is 1 to 999.") }; o.count = n }
                if let p = try words("parameters", ["position", "opacity", "effects"]) { o.position = p.contains("position"); o.opacity = p.contains("opacity"); o.effects = p.contains("effects") }
                o.layers = try layers()
                let choices = an.tweenChoices(ids)
                switch try a.optString("with")?.lowercased() {
                case nil: o.with = choices.first ?? .selection
                case "selection": o.with = .selection
                case "next": o.with = .nextFrame
                case "previous": o.with = .previousFrame
                case "first": o.with = .firstFrame
                case let s?: throw AgentError.badArgument("with is selection, next, previous or first, not “\(s)”.")
                }
                let made = Set(try d.doc.tween(ids, o))
                let n = d.doc.animation!.frames.enumerated().filter { made.contains($0.element.id) }.map { JSON.number(Double($0.offset + 1)) }
                return try done(save: true, ["tweened": .array(n)])
            case "from-layers":
                if let delay { d.doc.animation!.frames[an.currentIndex].delay = FrameAnimation.valid(delay: delay) }
                try d.doc.makeFramesFromLayers()
                if let delay { for i in d.doc.animation!.frames.indices { d.doc.animation!.frames[i].delay = FrameAnimation.valid(delay: delay) } }
            case "to-layers": try d.doc.flattenFramesIntoLayers(renderer: DocumentRenderer(package: d.package))
            case "match":
                guard let l = try layers() else { throw AgentError.badArgument("match needs layers.") }
                var p: LayerComp.Parts = []
                for w in try words("parameters", ["position", "visibility", "appearance"]) ?? ["position", "visibility", "appearance"] { p.insert(w == "position" ? .position : w == "visibility" ? .visibility : .appearance) }
                try d.doc.matchLayers(l, p)
            default: return try export(a, d.doc, d.package, d.url) { try done(save: false, $0) }
            }
        } catch let e as FrameError { throw AgentError.badArgument(e.localizedDescription) }
        return try done()
    }

    private static func export(_ a: Arguments, _ doc: PhotonDocument, _ package: DocumentPackage, _ docURL: URL, done: ([String: JSON]) throws -> ToolOutput) throws -> ToolOutput {
        var url = Operations.path(try a.string("out"))
        let ext = url.pathExtension.lowercased()
        let format = try a.optString("format")?.lowercased() ?? (["gif", "png", "apng", "heics"].contains(ext) ? (ext == "apng" ? "png" : ext) : "gif")
        guard ["gif", "png", "heics"].contains(format) else { throw AgentError.badArgument("format is gif, png or heics, not “\(format)”.") }
        guard doc.animation!.frames.count > 1 else { throw AgentError.badArgument("The animation has one frame, so there's nothing to play (doc export writes a picture).") }
        if ext.isEmpty { url = url.appendingPathExtension(format) }
        let percent = try a.optDouble("percent") ?? 100
        try Operations.checkRange("percent", percent, 1...1000)
        let quality = try a.optDouble("quality") ?? 80
        try Operations.checkRange("quality", quality, 0...100)
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
        guard let to = ExportArguments.place(url, try ExportArguments.existing(a)) else {
            return try done(["skipped": true, "path": .string(url.path), "note": "A file with this name is already there, so nothing was saved."])
        }
        do {
            guard let an = try WebAnimation.of(doc, renderer: DocumentRenderer(package: package), colorSpace: .sRGB, percent: percent) else { throw FrameError.none }
            var s = WebSettings.preset(format == "gif" ? "GIF 128 Dithered" : "PNG-24")!
            if format == "gif" { s.colors = 256 } else { s.animated = true }
            let data = format == "heics" ? try WebOptimize.heics(an, quality: quality / 100) : try WebOptimize.encode(an, s, gray: doc.canvas.isGray).data
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: to, options: .atomic)
            var o: [String: JSON] = ["path": .string(to.path), "bytes": .number(Double(data.count)), "format": .string(format)]
            if format == "heics", doc.animation!.loops != 0 { o["note"] = "macOS doesn't keep Looping in an HEICS file." }
            return try done(o)
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
    }
}
