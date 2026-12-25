import Foundation
import PhotonCore

/// Tethered Capture and Auto Import without a window.
///
///     photon-cli tether cameras
///     photon-cli tether capture --to ~/Pictures --session "Studio" --count 3
///     photon-cli tether receive --to ~/Pictures --session "Studio" --seconds 600     (the camera's own button)
///     photon-cli watch ~/Pictures/Incoming --to ~/Pictures --session "Studio" --seconds 600
///
/// Looking for cameras can make macOS ask for permission, so `tether` only runs for a person at a terminal:
/// photon-mcp, scripts and agents are refused, with the command to type.
enum TetherTools {
    /// Changed by the tests only.
    @MainActor static var makeSource: () -> any TetherCameraSource = { TetherHardware.source() }
    @MainActor static var isPerson: () -> Bool = { isatty(STDIN_FILENO) != 0 }
    /// Told to the person at the terminal while the command runs; the answer itself stays JSON.
    @MainActor static var say: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// The settings both share, as in the app's dialogs.
    private static let arrival: [String: JSON] = [
        "to": prop("string", "Destination folder. The session's folder is made in it."),
        "session": prop("string", "Session name: the folder the photos go in, inside `to`. Without it they go in `to` itself."),
        "naming": prop("string", "File naming template, as export's: {name} (default), {seq:3}, {date}, {text}, {folder} (the session's name)… e.g. \"{folder}-{seq:3}\"."),
        "start": prop("number", "Start number for {seq} (default 1)."),
        "text": prop("string", "Custom text for {text}."),
        "metadata_preset": prop("string", "A metadata preset's name (see photon_metadata_presets)."),
        "keywords": prop(["array", "string"], "Keywords to add, comma-separated or a list.", ["items": ["type": "string"]]),
        "preset": prop("string", "Develop settings: a preset's name or id, applied to each photo."),
        "subject_engine": SubjectTools.engineProp,
    ]

    static let all: [Tool] = [
        Tool(name: "photon_tether", command: "tether",
             summary: "Lightroom's Tethered Capture on a camera connected by USB. cameras: the ones macOS sees, whether macOS can trigger each, and the settings it reports. capture: takes `count` pictures and copies them into the session. receive: for `seconds`, copies in what's taken with the camera's own button. What was on the card before stays there, nothing is ever deleted from the camera, no file is replaced, and what didn't arrive is named under `missing`. Runs only for a person at a terminal, since macOS may ask for permission.",
             properties: arrival.merging([
                "action": prop("string", "cameras, capture or receive.", ["enum": ["cameras", "capture", "receive"]]),
                "camera": prop("string", "The camera's name or id, when several are connected."),
                "shot": prop("string", "Segment photos by shots: the shot's folder, inside the session's."),
                "count": prop("number", "capture: how many pictures (default 1)."),
                "interval": prop("number", "capture: seconds between pictures (default 1)."),
                "seconds": prop("number", "receive: how long (default 60, at most 86400)."),
                "wait": prop("number", "Seconds to wait for a camera to show up (default 8)."),
             ]) { a, _ in a }, required: ["action"], positionals: ["action"], aliases: [:], run: tether),
        Tool(name: "photon_watch_folder", command: "watch",
             summary: "Lightroom's Auto Import for a while: photos and clips saved into `folder` are moved into the destination once they've finished arriving (their size has settled and they open), with the naming, keywords, metadata and develop preset given. For a camera macOS can't trigger, have its maker's own program save into the folder. Subfolders are left alone, no file is replaced. The folder has to be empty to begin with, unless `existing` says to take what's in it too.",
             properties: arrival.merging([
                "folder": prop("string", "The folder to watch."),
                "seconds": prop("number", "How long (default 30, at most 86400)."),
                "existing": prop("boolean", "Take the photos already in the folder too."),
             ]) { a, _ in a }, required: ["folder", "to"], positionals: ["folder"], aliases: [:], run: watch),
        Tool(name: "photon_metadata_presets", command: "metadata-presets",
             summary: "Lightroom's metadata presets (texts and keywords under a name): lists them, or saves one (its other fields stay when it exists), or deletes one. photon_texts puts one on photos; photon_import, photon_tether and photon_watch_folder put one on photos coming in.",
             properties: [
                "save": prop("string", "Name of the preset to make or change."),
                "title": prop("string", "Title."), "caption": prop("string", "Caption."),
                "copyright": prop("string", "Copyright."), "creator": prop("string", "Creator."),
                "keywords": prop(["array", "string"], "Keywords, comma-separated or a list.", ["items": ["type": "string"]]),
                "delete": prop("string", "Name of the preset to delete."),
             ], required: [], positionals: [], aliases: [:], run: metadataPresets),
    ]

    // MARK: Settings

    private static func options(_ a: Arguments) throws -> (ArrivalOptions, ArrivalRecipe) {
        guard let to = try a.optString("to") else { throw AgentError.badArgument("Say where the photos go: `to` (--to <folder>).") }
        var o = ArrivalOptions(destination: Operations.path(to), session: try a.optString("session") ?? "")
        o.naming = FileNameTemplate(try a.optString("naming") ?? "{name}", text: try a.optString("text") ?? "", start: try a.optInt("start") ?? 1)
        o.keywords = try words(a)
        let develop = try a.optString("preset").map(Operations.findPreset)
        o.developPreset = develop?.id
        if let m = try a.optString("metadata_preset") {
            guard let p = MetadataPresetStore().named(m) else { throw AgentError.notFound("There's no metadata preset “\(m)” (photon_metadata_presets lists them).") }
            o.metadataPreset = p.name
        }
        if let p = o.naming.problem { throw AgentError.badArgument(p) }
        var r = o.recipe(presets: [])
        r.develop = develop
        return (o, r)
    }

    private static func words(_ a: Arguments) throws -> [String] { try a.strings("keywords").flatMap(LibraryMetadata.parseKeywords) }

    private static func seconds(_ a: Arguments, _ standard: Double) throws -> Double {
        let s = try a.optDouble("seconds") ?? standard
        guard s > 0, s <= 86400 else { throw AgentError.badArgument("`seconds` is between 0 and 86400.") }
        return s
    }

    /// The photos as JSON. A preset with layers masked to the subject gets its masks here, as preset apply does.
    private static func photos(_ l: [ArrivedPhoto], _ r: ArrivalRecipe, _ a: Arguments) async throws -> [JSON] {
        let engine = try SubjectTools.choice(a, "subject_engine")
        var out: [JSON] = []
        for p in l {
            var o: [String: JSON] = ["photo": .string(p.url.path), "original": .string(p.original)]
            if let j = p.partner { o["partner"] = .string(j.path) }
            if let n = p.note { o["note"] = .string(n) }
            if p.isNewFrame, r.develop != nil {
                do {
                    let ref = try PhotoRef.resolve(p.url.path)
                    for (k, v) in try await SubjectTools.prepareLayers(ref, before: EditSettings(), after: try ref.settings(), engine: engine) { o[k] = v }
                } catch { o["developNote"] = .string(error.localizedDescription) }       // the photo is in; only its mask isn't
            }
            out.append(.object(o))
        }
        return out
    }

    // MARK: The camera

    @MainActor private static func tether(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action")
        guard ["cameras", "capture", "receive"].contains(action) else { throw AgentError.badArgument("The action is cameras, capture or receive, not “\(action)”.") }
        guard isPerson() else {
            throw AgentError.badArgument("macOS may ask for permission to use the camera, so this only runs for a person in a terminal: photon-cli tether \(action)\(action == "cameras" ? "" : " --to <folder>"). photon_watch_folder works without that, on a folder the camera's own program saves into.")
        }
        let wait = try a.optDouble("wait") ?? 8
        let set = action == "cameras" ? nil : try options(a)
        let source = makeSource()
        do { try source.start() } catch { throw AgentError.badArgument(error.localizedDescription) }
        defer { source.stop() }
        if action == "cameras" { return try await list(source, wait) }
        var (o, r) = set!
        if let s = try a.optString("shot") {
            o.segmentByShots = true; o.shot = s
            if o.folder == o.sessionFolder { throw AgentError.badArgument("Give the shot a name.") }
        }
        let count = try a.optInt("count") ?? 1, interval = try a.optDouble("interval") ?? 1
        if action == "capture", !(1...10000).contains(count) || interval < 0 { throw AgentError.badArgument("`count` is 1 to 10000, and `interval` isn't below 0.") }
        let length = action == "receive" ? try seconds(a, 60) : 0

        let wanted = try a.optString("camera")
        func match() -> [any TetherCamera] {
            source.cameras.filter { c in wanted.map { c.id == $0 || c.name.localizedCaseInsensitiveCompare($0) == .orderedSame } ?? true }
        }
        await until(wait) { !match().isEmpty }
        if wanted == nil { await until(min(wait, 0.5)) { false } }              // a second one may show a moment later
        let found = match()
        guard let camera = found.first else {
            throw AgentError.notFound((wanted.map { "“\($0)” isn't connected." + (source.cameras.isEmpty ? "" : " Connected: \(source.cameras.map(\.name).joined(separator: ", ")).") } ?? "No camera was found.") + " " + help)
        }
        guard found.count == 1 else { throw AgentError.badArgument("Several cameras are connected: \(found.map(\.name).joined(separator: ", ")). Name one with `camera`.") }

        let s = TetherSession(camera: camera, options: o, recipe: r)
        s.start()
        await until(120) { s.state != .connecting }
        guard s.state == .ready else {
            _ = await s.end()
            throw AgentError.badArgument("\(camera.name) didn't open. " + help)
        }
        s.onArrived = { say("\($0.original) → \($0.url.path)") }
        s.onProblem = { say($0) }
        var trouble: String?
        if action == "capture" {
            guard s.canTrigger else {
                _ = await s.end()
                throw AgentError.badArgument("macOS can't trigger \(camera.name). Take the pictures with its own button while `photon-cli tether receive` runs, or have its maker's program save into a folder that `photon-cli watch` watches. " + help)
            }
            for i in 0..<count {
                if i > 0 { await until(interval) { s.state != .ready } }
                do { try await s.takePicture() } catch { trouble = error.localizedDescription; break }
            }
            // the picture shows up on the card a moment after the shutter
            await until(20) { s.frames + s.missing.count + s.problems.count >= count || s.state != .ready || trouble != nil }
        } else {
            say("\(camera.name) is ready: take pictures with its own button for the next \(length.formatted(.number.precision(.fractionLength(0...1)))) seconds.")
            await until(length) { s.state != .ready }
        }
        await s.settle()
        let arrived = s.arrived, left = s.leftOnCard
        let e = await s.end()
        var out: [String: JSON] = ["camera": .string(camera.name), "folder": .string(e.folder.path), "photos": .array(try await photos(arrived, r, a)),
                                   "missing": .array(e.missing.map { .string($0) }), "problems": .array(e.problems.map { .string($0) }), "leftOnCard": .number(Double(left))]
        if let trouble { out["stopped"] = .string(trouble) }
        if !e.missing.isEmpty { out["note"] = "The missing ones are still on the camera's card." }
        return ToolOutput(.object(out))
    }

    private static let help = "On a Sony, turn on PC Remote and set the USB connection mode to PC Remote; quit Photos, Image Capture and the camera maker's program, since only one can use the camera."

    @MainActor private static func list(_ source: any TetherCameraSource, _ wait: Double) async throws -> ToolOutput {
        await until(wait) { !source.cameras.isEmpty }
        if !source.cameras.isEmpty { await until(min(wait, 1)) { false } }
        // what it can do and is set to is known once it's open
        for c in source.cameras {
            var ready = false
            c.onEvent = { e in switch e { case .ready, .gone, .failed: ready = true; default: break } }
            c.connect()
            await until(20) { ready }
        }
        let l: [JSON] = source.cameras.map { c in
            var o: [String: JSON] = ["name": .string(c.name), "id": .string(c.id), "canTrigger": .bool(c.canTrigger)]
            if !c.settings.isEmpty { o["settings"] = .object(Dictionary(uniqueKeysWithValues: c.settings.shown.map { ($0.name, .string($0.value)) })) }
            return .object(o)
        }
        for c in source.cameras { c.onEvent = nil; c.disconnect() }
        var out: [String: JSON] = ["cameras": .array(l)]
        if l.isEmpty { out["note"] = .string("No camera was found. " + help) }
        else if l.contains(where: { $0["canTrigger"]?.bool == false }) {
            out["note"] = .string("macOS can't trigger every one of these: use `photon-cli tether receive` with the camera's own button, or `photon-cli watch` on a folder its maker's program saves into. " + help)
        }
        return ToolOutput(.object(out))
    }

    /// Waits until `done` or `seconds` have passed. ImageCaptureCore may deliver on the main run loop, which a
    /// command line tool doesn't run by itself, so it gets a moment each time round.
    @MainActor private static func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            turnRunLoop()
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
    @MainActor private static func turnRunLoop() { CFRunLoopRunInMode(.defaultMode, 0.01, true) }

    // MARK: The folder

    private static func watch(_ a: Arguments) async throws -> ToolOutput {
        let folder = Operations.path(try a.string("folder")), length = try seconds(a, 30)
        let (o, r) = try options(a)
        let w: FolderWatch
        do { w = try FolderWatch(folder: folder, options: o, recipe: r) } catch { throw AgentError.badArgument(error.localizedDescription) }
        let there = FolderWatch.photos(in: folder).count
        if there > 0, !(try a.bool("existing")) {
            throw AgentError.badArgument("“\(folder.lastPathComponent)” already has \(there) photo\(there == 1 ? "" : "s") in it, which would be moved out. Watch an empty folder, or pass `existing` (--existing) to take them too.")
        }
        var arrived: [ArrivedPhoto] = [], problems: [ArrivalProblem] = [], waiting = 0
        let end = Date().addingTimeInterval(length)
        while true {
            let s = await w.scan()
            arrived += s.arrived; problems += s.problems; waiting = s.waiting
            let left = end.timeIntervalSinceNow
            if left <= 0 || Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(min(1, left)))
        }
        await w.close()
        var out: [String: JSON] = ["folder": .string(folder.path), "destination": .string(o.folder.path), "photos": .array(try await photos(arrived, r, a)),
                                   "problems": .array(problems.map { .string($0.words) }), "stillArriving": .number(Double(waiting))]
        if waiting > 0 { out["note"] = "Files that hadn't finished arriving are still in the watched folder." }
        return ToolOutput(.object(out))
    }

    // MARK: Metadata presets

    private static func metadataPresets(_ a: Arguments) throws -> ToolOutput {
        let store = MetadataPresetStore()
        if let n = try a.optString("delete") {
            guard store.named(n) != nil else { throw AgentError.notFound("There's no metadata preset “\(n)”.") }
            try store.delete(n)
        } else if let n = try a.optString("save") {
            var p = store.named(n) ?? MetadataPreset(name: n)
            for (k, path) in [("title", \PhotoTexts.title), ("caption", \.caption), ("copyright", \.copyright), ("creator", \.creator)] as [(String, WritableKeyPath<PhotoTexts, String?>)] {
                if let v = try a.optString(k) { p.texts[keyPath: path] = v.isEmpty ? nil : v }
            }
            if a.has("keywords") { p.keywords = try words(a) }
            try store.save(p)
        }
        return ToolOutput(["presets": .array(store.list().map { p in
            var o: [String: JSON] = ["name": .string(p.name), "keywords": .array(p.keywords.map { .string($0) })]
            o["title"] = p.texts.title.map { .string($0) }; o["caption"] = p.texts.caption.map { .string($0) }
            o["copyright"] = p.texts.copyright.map { .string($0) }; o["creator"] = p.texts.creator.map { .string($0) }
            return .object(o)
        })])
    }
}
