import CoreGraphics
import Foundation
import PhotonCore

/// Photos-mode commands the app had and the tools didn't: Copy / Paste / Sync Settings, crop
/// shapes, Auto Straighten, healing and cloning, layer order, snapshots' and presets' own menus,
/// the Quick Collection's Save and Clear, and Move to Trash.
enum PhotoParityTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let photo = prop("string", "Path to a photo, or a virtual copy's id (photo.ARW.copy-1).")
    private static let groups = PresetGroup.allCases.map(\.rawValue).joined(separator: ", ")

    static let all: [Tool] = [
        Tool(name: "sync_settings", command: "sync-settings",
             summary: "Copies one photo's develop settings to others: Sync Settings, Copy / Paste Settings and Paste Settings from Previous. All of them, except what belongs to one photo (crop, guides, 90° turns, Remove fills), or only some `groups`. Upright's mode is worked out for each photo from its own lines. Each photo's result is reported; ones that already match are left alone.",
             properties: [
                "from": prop("string", "The photo to copy from (or a virtual copy's id)."), "to": prop(["array", "string"], "The photos to change.", ["items": ["type": "string"]]),
                "groups": prop(["array", "string"], "Only these: \(groups).", ["items": ["type": "string"]]),
             ], required: ["from", "to"], positionals: ["from", "to"], aliases: ["group": "groups"], run: sync),
        Tool(name: "crop_photo", command: "crop",
             summary: "Crops a photo (non-destructive, like the Crop tool). ratio gives the largest crop of that shape, centred on the crop it has; rect sets it exactly; swap turns it between landscape and portrait; reset removes it. To level the photo use auto_straighten.",
             properties: [
                "photo": photo,
                "ratio": prop("string", "original, 3:2, 4:3, 16:9 or 1:1 (portrait on a portrait photo), or any width:height such as 4:5 or 9:16."),
                "rect": prop(["array", "string"], "x,y,w,h as fractions (0–1) of the whole photo (render_preview after reset shows it).", ["items": ["type": "number"]]),
                "swap": prop("boolean", "Portrait ↔ landscape (X in the Crop tool)."), "reset": prop("boolean", "No crop."),
             ], required: ["photo"], positionals: ["photo", "ratio"], aliases: [:], run: crop),
        Tool(name: "auto_straighten", command: "auto-straighten",
             summary: "Levels a photo: from its strongest horizontal and vertical edges (the Crop tool's Auto), or from a `line` drawn along something that should be level or upright (its Straighten tool). Sets transform.rotate and returns it. Says so, and changes nothing, when it finds no clear edges.",
             properties: ["photo": photo, "line": prop(["array", "string"], "x1,y1,x2,y2 as fractions (0–1) of the edited view (render_preview).", ["items": ["type": "number"]])],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: straighten),
        Tool(name: "retouch_photo", command: "retouch",
             summary: "Heals or clones along brush strokes, on a Retouch layer (new, or `layer`), like the Healing Brush and Clone Stamp: heal without a source picks a matching area nearby (spot healing). To take out larger things use remove_object. Coordinates are fractions (0–1) of the edited view.",
             properties: [
                "photo": photo, "tool": prop("string", "heal (default) or clone.", ["enum": ["heal", "clone"]]),
                "strokes": prop("array", "{points: [[x, y], …], size (diameter as a fraction of the view's width), hardness (0–1, default 1)}. One point is a dab.", ["items": ["type": "object"]]),
                "source": prop(["array", "string"], "x,y to copy from, matched to the first point of the first stroke. clone needs it.", ["items": ["type": "number"]]),
                "opacity": prop("number", "0–1 (default 1)."), "layer": prop(["string", "number"], "An existing Retouch layer to add to."),
             ], required: ["photo", "strokes"], positionals: ["photo"], aliases: ["stroke": "strokes"], run: retouch),
        Tool(name: "arrange_layer", command: "arrange-layer",
             summary: "Reorders or copies a photo's adjustment layer: up, down, top, bottom, duplicate (the copy goes just above, mask and all) or duplicate-inverted (the copy with its mask inverted, to work on the rest of the picture).",
             properties: [
                "photo": photo, "layer": prop(["string", "number"], "Layer index (0 = bottom), id, or unique name."),
                "action": prop("string", "up, down, top, bottom, duplicate or duplicate-inverted.", ["enum": ["up", "down", "top", "bottom", "duplicate", "duplicate-inverted"]]),
             ], required: ["photo", "layer", "action"], positionals: ["photo", "layer", "action"], aliases: [:], run: arrange),
        Tool(name: "update_snapshot", command: "update-snapshot",
             summary: "Renames a snapshot, or puts the photo's current settings in it (Update with Current Settings).",
             properties: [
                "photo": photo, "snapshot": prop(["string", "number"], "Snapshot index, id or name."), "name": prop("string", "The new name."),
                "current_settings": prop("boolean", "Replace its settings with the photo's current ones."),
             ], required: ["photo", "snapshot"], positionals: ["photo", "snapshot", "name"], aliases: [:], run: updateSnapshot),
        Tool(name: "update_preset", command: "update-preset",
             summary: "Changes a user preset: a new name, the settings of a photo (Update with Current Settings: same groups), or a copy of its file saved elsewhere (Export).",
             properties: [
                "preset": prop("string", "Preset name (any case) or id."), "name": prop("string", "The new name."),
                "from_photo": prop("string", "Take the settings of this photo."), "export_to": prop("string", "Save a copy of the preset here (.json). A file that's there is kept, unless replace."),
                "replace": prop("boolean", "export_to: replace the file."),
             ], required: ["preset"], positionals: ["preset", "name"], aliases: [:], run: updatePreset),
        Tool(name: "photon_trash_photos", command: "trash-photos",
             summary: "Moves photos to the Trash as the app's Remove Photo ▸ Move to Trash does: the file, the other half of a RAW+JPEG pair, its edits, virtual copies and Remove fills, and takes them out of collections. They can be put back from the Trash. Without confirm it only lists what would go. For a virtual copy use remove_copy.",
             properties: ["photos": prop(["array", "string"], "Photo files.", ["items": ["type": "string"]]), "confirm": prop("boolean", "Really move them.")],
             required: ["photos"], positionals: ["photos"], aliases: [:], run: trash),
        Tool(name: "photon_quick_collection_all", command: "quick-collection-all",
             summary: "A folder's whole Quick Collection: list what's in it, save it as a collection (Save Quick Collection…; clear empties it afterwards) or clear it.",
             properties: [
                "folder": prop("string", "The photos' folder."), "action": prop("string", "list (default), save or clear.", ["enum": ["list", "save", "clear"]]),
                "name": prop("string", "save: the new collection's name."), "clear": prop("boolean", "save: clear the Quick Collection afterwards."),
             ], required: ["folder"], positionals: ["folder", "action", "name"], aliases: [:], run: quick),
    ]

    // MARK: Sync

    static func sync(_ a: Arguments) throws -> ToolOutput {
        let from = try PhotoRef.resolve(try a.string("from")), source = try from.settings()
        var names = Set<PresetGroup>()
        for g in try a.strings("groups").flatMap({ $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }) {
            guard let v = PresetGroup.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(g) == .orderedSame }) else { throw AgentError.badArgument("No group “\(g)”. Use \(groups).") }
            names.insert(v)
        }
        let targets = try a.strings("to").map(PhotoRef.resolve)        // all of them checked before any changes
        guard !targets.isEmpty else { throw AgentError.badArgument("Name the photos to change.") }
        let preset = names.isEmpty ? nil : Preset(name: "", from: source, groups: names)
        var rows: [JSON] = [], changed = 0, seen: Set<URL> = [from.id]
        for t in targets where seen.insert(t.id).inserted {
            var o: [String: JSON] = ["photo": .string(t.id.path)]
            do {
                try FileLock.hold(t.master.deletingPathExtension(), kind: "tool", wait: 120) {
                    let before = try t.settings()
                    // a merged HDR's Exposure stops at ±5 on other photos; Upright's mode is worked out from each photo's own lines
                    let made = preset.map { $0.apply(to: before) } ?? source.pasting(onto: before)
                    var after = made.fitting(t.master)
                    if t.item.isVideo, let n = made.videoNote { o["videoNote"] = .string(n) }
                    if after.isPending {
                        after = after.resolved(try t.source())
                        if after.transform.upright.noLines { o["upright"] = "no strong lines found" }
                    }
                    // layers are pasted with new ids each time, so compare them without
                    let same = same(before, after)
                    if !same { try t.save(after); changed += 1 }
                    o["changed"] = .bool(!same)
                }
            } catch { o["error"] = .string(error.localizedDescription) }
            if let n = t.note { o["note"] = .string(n) }
            rows.append(.object(o))
        }
        guard !rows.isEmpty else { throw AgentError.badArgument("“to” is only the photo itself: name other photos.") }
        return ToolOutput(["from": .string(from.id.path), "groups": names.isEmpty ? "all" : .array(names.map(\.rawValue).sorted().map { .string($0) }),
                           "changed": .number(Double(changed)), "photos": .array(rows)])
    }

    private static func same(_ a: EditSettings, _ b: EditSettings) -> Bool {
        guard a.layers.count == b.layers.count else { return false }
        var c = b
        for i in c.layers.indices { c.layers[i].id = a.layers[i].id }
        return a == c
    }

    // MARK: Crop and straighten

    static func crop(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo")), src = try ref.source()
        var e = try ref.settings()
        let size = e.workingSize(src.size)
        let ways = ["ratio", "rect"].filter { a.has($0) } + (try a.bool("swap") ? ["swap"] : []) + (try a.bool("reset") ? ["reset"] : [])
        guard ways.count == 1 else { throw AgentError.badArgument(ways.isEmpty ? "Give a ratio, a rect, swap or reset." : "Give one of \(ways.joined(separator: ", ")).") }
        switch ways[0] {
        case "reset": e.crop = CropRect()
        case "swap": e.crop = CropKeys.swapOrientation(e.crop, imageSize: size)
        case "rect":
            let n = try a.numbers(a.raw["rect"] ?? .null, "rect")
            guard n.count == 4, n[2] > 0, n[3] > 0, n[0] >= 0, n[1] >= 0, n[0] + n[2] <= 1.0001, n[1] + n[3] <= 1.0001 else {
                throw AgentError.badArgument("“rect” is x,y,w,h as fractions of the photo, inside 0…1.")
            }
            e.crop.x = n[0]; e.crop.y = n[1]; e.crop.w = min(n[2], 1 - n[0]); e.crop.h = min(n[3], 1 - n[1]); e.crop.ratio = .free
        default:
            let r = try a.string("ratio").lowercased().trimmingCharacters(in: .whitespaces)
            let named: [String: CropRatio] = ["original": .original, "3:2": .r3x2, "4:3": .r4x3, "16:9": .r16x9, "1:1": .r1x1, "square": .r1x1]
            if let v = named[r.replacingOccurrences(of: "x", with: ":")] { e.crop = CropKeys.applyRatio(e.crop, ratio: v, imageSize: size) } else {
                let p = r.split(whereSeparator: { ":x/".contains($0) }).compactMap { Double($0) }
                guard p.count == 2, p[0] > 0, p[1] > 0, (0.05...20).contains(p[0] / p[1]) else { throw AgentError.badArgument("“ratio” is original, 3:2, 4:3, 16:9, 1:1 or width:height such as 4:5.") }
                e.crop = CropKeys.fitted(e.crop, aspect: p[0] / p[1], imageSize: size)
                e.crop.ratio = .free
            }
        }
        try Operations.validate(e, hdr: true)
        try ref.save(e)
        let out = Pipeline.outputSize(src, e)
        return ToolOutput(Operations.result(ref, ["crop": try JSON(encoding: e.crop), "outputWidth": .number(Double(out.width)), "outputHeight": .number(Double(out.height))]))
    }

    static func straighten(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo")), src = try ref.source()
        var e = try ref.settings()
        let before = e.transform.rotate
        if let v = a.raw["line"], !v.isNull {
            let n = try a.numbers(v, "line"), size = Pipeline.outputSize(src, e)
            guard n.count == 4 else { throw AgentError.badArgument("“line” is x1,y1,x2,y2, fractions of the edited view.") }
            let p = CGPoint(x: n[0] * size.width, y: n[1] * size.height), q = CGPoint(x: n[2] * size.width, y: n[3] * size.height)
            guard hypot(q.x - p.x, q.y - p.y) > 8 else { throw AgentError.badArgument("The line is too short: draw it along the whole edge.") }
            e.transform.rotate = AutoStraighten.rotation(leveling: p, q, from: before)
        } else {
            guard let tilt = AutoStraighten.estimate(Upright.toLevel(src, e)) else {
                return ToolOutput(Operations.result(ref, ["straightened": false, "rotate": .number(before), "reason": "No clear horizon or verticals to level: give a line."]))
            }
            e.transform.rotate = max(-45, min(45, -tilt))
        }
        try ref.save(e)
        return ToolOutput(Operations.result(ref, ["straightened": true, "rotate": DocOperations.r2(e.transform.rotate), "before": DocOperations.r2(before)]))
    }

    // MARK: Retouch

    static func retouch(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo")), src = try ref.source()
        var e = try ref.settings()
        let tool = (try a.optString("tool") ?? "heal").lowercased()
        guard ["heal", "clone"].contains(tool) else { throw AgentError.badArgument("“tool” is heal or clone.") }
        let opacity = try a.optDouble("opacity") ?? 1
        try Operations.checkRange("opacity", opacity, 0.01...1)
        let s = e.workingSize(src.size)
        var strokes = try Operations.strokes(a, crop: e.crop, width: Double(s.width), height: Double(s.height))
        guard !strokes.isEmpty, let first = strokes[0].points.first else { throw AgentError.badArgument("Give strokes: {points: [[x, y], …], size}.") }
        guard strokes.allSatisfy({ $0.points.contains { (0...1).contains($0.x) && (0...1).contains($0.y) } }) else { throw AgentError.badArgument("A stroke is off the photo: points are fractions (0–1) of the edited view.") }
        guard strokes.allSatisfy({ $0.size <= 1 }) else { throw AgentError.badArgument("A stroke's size is a fraction of the view's width (0.02 is 2%).") }
        for i in strokes.indices { strokes[i].opacity = opacity }
        var offset = CGPoint.zero
        if let v = a.raw["source"], !v.isNull {
            let n = try a.numbers(v, "source")
            guard n.count == 2, (0...1).contains(n[0]), (0...1).contains(n[1]) else { throw AgentError.badArgument("“source” is x,y, fractions (0–1) of the edited view.") }
            let q = Operations.uncrop(n[0], n[1], e.crop)
            offset = CGPoint(x: q.x - first.x, y: q.y - first.y)
            guard hypot(offset.x, offset.y) > 0.001 else { throw AgentError.badArgument("“source” is where the stroke starts, so nothing would change: pick another place to copy from.") }
        } else if tool == "clone" { throw AgentError.badArgument("clone needs “source”: x,y to copy from.") }
        let at: Int
        if let name = try a.optString("layer") {
            at = try Operations.layerIndex(e, name)
            guard case .retouch = e.layers[at].adjustment else { throw AgentError.badArgument("Layer “\(name)” isn't a Retouch layer.") }
        } else {
            e.layers.append(Layer(.retouch(Retouch())))
            at = e.layers.count - 1
        }
        guard case .retouch(var r) = e.layers[at].adjustment else { throw AgentError.badArgument("Layer changed.") }
        var below = e
        below.layers = Array(e.layers.prefix(at))
        below.crop = CropRect()
        for s in strokes {
            var off = offset
            let finds = off == .zero
            if finds { off = SpotHeal.bestOffset(for: s, in: Pipeline.render(src, below, maxDimension: 1024)) }      // spot healing
            r.strokes.append(RetouchStroke(heal: tool == "heal", stroke: s, dx: off.x, dy: off.y, finds: finds))
        }
        e.layers[at].adjustment = .retouch(r)
        try ref.save(e)
        return ToolOutput(Operations.adding(["strokesAdded": .number(Double(strokes.count))], to: try Operations.layersResult(ref, e, at)))
    }

    // MARK: Layers, snapshots, presets

    static func arrange(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        var e = try ref.settings()
        let i = try Operations.layerIndex(e, try a.string("layer")), last = e.layers.count - 1
        let action = try a.string("action").lowercased().replacingOccurrences(of: "_", with: "-")
        var to = i
        switch action {
        case "up", "down", "top", "bottom":
            to = ["up": i + 1, "down": i - 1, "top": last, "bottom": 0][action] ?? i
            guard to != i, (0...last).contains(to) else { throw AgentError.badArgument("“\(e.layers[i].name)” is at the \(i == 0 ? "bottom" : "top") already.") }
            e.layers.insert(e.layers.remove(at: i), at: to)
        case "duplicate", "duplicate-inverted":
            var copy = e.layers[i]
            copy.id = UUID()
            copy.name += " copy"
            if action == "duplicate-inverted" {
                guard copy.mask != nil else { throw AgentError.badArgument("“\(e.layers[i].name)” has no mask to invert.") }
                copy.mask?.invert.toggle()
            }
            to = i + 1
            e.layers.insert(copy, at: to)
        default: throw AgentError.badArgument("“action” is up, down, top, bottom, duplicate or duplicate-inverted.")
        }
        try ref.save(e)
        return ToolOutput(try Operations.layersResult(ref, e, to))
    }

    static func updateSnapshot(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo")), current = try ref.settings()
        var list = Sidecar.snapshots(for: ref.id)
        let i = try Operations.snapshotIndex(list, try a.string("snapshot"))
        let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines), update = try a.bool("current_settings")
        guard !name.isEmpty || update else { throw AgentError.badArgument("Give a new name, or current_settings to update it.") }
        if !name.isEmpty { list[i].name = name }
        if update { list[i].settings = current }
        try Sidecar.save(current, snapshots: list, for: ref.id)
        return ToolOutput(Operations.result(ref, ["snapshot": Operations.snapshotJSON(list[i], index: i, current: current)]))
    }

    static func updatePreset(_ a: Arguments) throws -> ToolOutput {
        let store = Operations.presetStore
        var p = try Operations.findPreset(try a.string("preset"))
        guard !p.isBuiltIn else { throw AgentError.badArgument("“\(p.name)” is built into Photon and can't be changed. Save your own with save_preset.") }
        let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || a.has("from_photo") || a.has("export_to") else { throw AgentError.badArgument("Give a new name, from_photo or export_to.") }
        var o: [String: JSON] = [:]
        if a.has("from_photo") {
            let ref = try PhotoRef.resolve(try a.string("from_photo"))
            p = Preset(name: p.name, from: try ref.settings(), groups: p.groups, id: p.id, folder: p.folder)
            try store.update(p)
            o["updatedFrom"] = .string(ref.id.path)
        }
        if !name.isEmpty {
            guard !(Preset.builtIns + store.list()).contains(where: { $0.id != p.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw AgentError.badArgument("There's already a preset “\(name)”.") }
            p = try store.rename(p.id, to: name)
        }
        if let out = try a.optString("export_to") {
            var url = Operations.path(out)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), dir.boolValue { url = url.appendingPathComponent(PresetStore.fileName(for: p.name)) }
            if url.pathExtension.lowercased() != "json" { url = url.appendingPathExtension("json") }
            guard let file = store.url(of: p.id) else { throw AgentError.notFound("“\(p.name)” has no file.") }
            guard !SafeFiles.same(file, url) else { throw AgentError.badArgument("That's the preset's own file.") }
            if FileManager.default.fileExists(atPath: url.path) {
                guard try a.bool("replace") else { throw AgentError.badArgument("\(url.path) already exists; choose another name, or pass replace.") }
                // only ever a preset over a preset: a photo's edits are .json too
                guard (try? JSONDecoder().decode(Preset.self, from: Data(contentsOf: url))) != nil, !url.lastPathComponent.lowercased().hasSuffix(".photon.json") else {
                    throw AgentError.badArgument("\(url.path) isn't a preset, so it won't be replaced.")
                }
            }
            try SafeFiles.replacing(url) { try FileManager.default.copyItem(at: file, to: $0) }
            o["exported"] = .string(url.path)
        }
        o["preset"] = ["name": .string(p.name), "id": .string(p.id.uuidString), "groups": .array(p.groups.map(\.rawValue).sorted().map { .string($0) })]
        return ToolOutput(.object(o))
    }

    // MARK: Trash

    static func trash(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the photos.") }
        if let c = refs.first(where: { $0.item.isVirtualCopy }) { throw AgentError.badArgument("\(c.id.lastPathComponent) is a virtual copy: remove_copy takes it away and leaves the photo.") }
        var seen = Set<URL>()
        let list = refs.filter { seen.insert($0.master).inserted }, confirm = try a.bool("confirm")
        var rows: [JSON] = [], gone: [URL] = [], failure: String?
        for r in list {
            let files = PhotoScanner.files(of: r.item), copies = VirtualCopy.indices(of: r.master).map { VirtualCopy.id(for: r.master, index: $0) }
            var moved: [URL] = []
            if confirm, failure == nil {
                for f in files {
                    // never deleted outright: where there's no Trash it stops
                    do { try FileManager.default.trashItem(at: f, resultingItemURL: nil); moved.append(f) } catch {
                        failure = "Couldn't move \(f.lastPathComponent) to the Trash: \(error.localizedDescription) Nothing after it was moved."
                        break
                    }
                }
                if moved.contains(r.master) { gone += [r.id] + copies }
            }
            let names = (confirm ? moved : files).map { JSON.string($0.lastPathComponent) }
            rows.append(["photo": .string(r.master.path), "files": .array(names), "trashed": .bool(confirm && moved.count == files.count)])
        }
        if !gone.isEmpty {
            try CollectionTools.store.update { $0.removeEverywhere(gone) }
            try PublishTools.store.update { $0.removeEverywhere(gone) }
        }
        var o: [String: JSON] = ["photos": .array(rows), "trashed": .number(Double(rows.filter { $0["trashed"] == true }.count))]
        if let failure { o["error"] = .string(failure) }
        if !confirm { o["note"] = "Nothing was moved. These files would go to the Trash: pass confirm to do it." }
        return ToolOutput(.object(o))
    }

    // MARK: Quick Collection

    static func quick(_ a: Arguments) throws -> ToolOutput {
        let folder = Operations.path(try a.string("folder"))
        let action = (try a.optString("action") ?? "list").lowercased()
        guard ["list", "save", "clear"].contains(action) else { throw AgentError.badArgument("“action” is list, save or clear.") }
        let quick = try PhotoScanner.scan(folder, virtualCopies: true).compactMap { try? PhotoRef.resolve($0.id.path) }.filter { RatingTools.current($0).0.quick }
        var o: [String: JSON] = ["folder": .string(folder.path), "count": .number(Double(quick.count)), "photos": .array(quick.map { .string($0.id.path) })]
        if action == "save" {
            let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw AgentError.badArgument("save needs the new collection's name.") }
            guard !quick.isEmpty else { throw AgentError.badArgument("The Quick Collection is empty in \(folder.lastPathComponent).") }
            try CollectionTools.store.update { _ = try $0.create(name, kind: .collection, photos: quick.map(\.id)) }
            o["saved"] = .string(name)
        }
        if try action == "clear" || (action == "save" && a.bool("clear")) {
            _ = try LibraryExtrasTools.save(quick) { $0.quick = false }
            o["cleared"] = true
        }
        return ToolOutput(.object(o))
    }
}
