import Foundation
import PhotonCore

/// Lightroom's Sync Settings and Auto Sync from the command line and MCP.
///
///     photon-cli sync b.ARW c.ARW --from a.ARW                        (everything ⌥⌘S syncs)
///     photon-cli sync b.ARW c.ARW --from a.ARW --groups light,detail  (⇧⌘S with those ticked)
///     photon-cli sync a.ARW b.ARW c.ARW --set exposure=0.3            (Auto Sync: one change on all)
enum SyncTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let extras = ["transform", "crop"]
    private static var groupNames: [String] { PresetGroup.allCases.map(\.rawValue) + extras }

    static let all: [Tool] = [
        Tool(name: "photon_sync_settings", command: "sync",
             summary: "Puts one photo's develop settings on others (Lightroom's Sync Settings): give `from`, and the groups to send (default: everything but crop, guides and 90° turns). Or, without `from`, makes one change to all of them at once (Auto Sync): `set` with set_settings' keys, e.g. exposure=0.3; every other setting on each photo stays. Upright's mode is worked out for each photo from its own lines; Remove's fills stay with their photo; Exposure beyond ±5 (a merged HDR's) stops at 5 on other photos.",
             properties: [
                "photos": prop(["array", "string"], "The photos to change (paths, or virtual copy ids).", ["items": ["type": "string"]]),
                "from": prop("string", "The photo whose settings are sent."),
                "groups": prop(["array", "string"], "With from: only these: \(groupNames.joined(separator: ", ")).", ["items": ["type": "string"]]),
                "set": prop(["array", "object", "string"], "Without from: key=value strings, or an object {key: value}, as set_settings takes them.", ["items": ["type": "string"]]),
             ], required: ["photos"], positionals: ["photos"], aliases: ["group": "groups"], run: sync),
    ]

    static func sync(_ a: Arguments) throws -> ToolOutput {
        let refs = try a.strings("photos").map(PhotoRef.resolve)
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the photos to change.") }
        let change: (PhotoRef, EditSettings) throws -> EditSettings
        if let from = try a.optString("from") {
            guard !a.has("set") else { throw AgentError.badArgument("Give either from (one photo's settings) or set (one change), not both.") }
            let source = try PhotoRef.resolve(from), s = try source.settings()
            guard a.has("groups") else {
                return try save(refs.filter { $0.id != source.id }) { _, e in s.pasting(onto: e) }
            }
            let names = try a.strings("groups").flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            var groups = Set<PresetGroup>(), more = Set<String>()
            for n in names {
                if let g = PresetGroup.allCases.first(where: { $0.rawValue.lowercased() == n.lowercased() }) { groups.insert(g) }
                else if extras.contains(n.lowercased()) { more.insert(n.lowercased()) }
                else { throw AgentError.badArgument("There's no group “\(n)” (\(groupNames.joined(separator: ", "))).") }
            }
            let preset = Preset(name: "", from: s, groups: groups)
            change = { _, e in
                var out = preset.apply(to: e)
                if more.contains("transform") {
                    // its Upright mode, worked out for this photo
                    out.transform = s.transform
                    let mode = s.transform.upright.mode
                    out.transform.upright = mode == e.transform.upright.mode || mode == .guided ? e.transform.upright : UprightCorrection(mode: mode)
                }
                if more.contains("crop") { out.crop = s.crop }
                return out
            }
            return try save(refs.filter { $0.id != source.id }, change)
        }
        let sets = try Operations.assignments(a)
        guard !sets.isEmpty else { throw AgentError.badArgument("Give from (a photo to take the settings of) or set (key=value, on every photo).") }
        // the same values on each, checked before any is saved
        change = { ref, e in
            var tree = try Operations.filled(try JSON(encoding: e)), leaves: [[String]] = []
            for (k, v) in sets {
                let p = try Operations.settingPath(k)
                tree = try tree.setting(p, to: v)
                if v.object == nil && v.array == nil { leaves.append(p) }
            }
            try Operations.checkRanges(tree)
            try Operations.checkDevelopRanges(tree)
            let out = try Operations.decodeSettings(tree, checking: leaves)
            try Operations.validate(out, hdr: abs(out.light.exposure) > 5 && LinearDNG.isMerged(ref.master))
            return out
        }
        return try save(refs, change)
    }

    /// Works every photo's new settings out first (a mistake saves none of them), then saves them.
    private static func save(_ refs: [PhotoRef], _ body: (PhotoRef, EditSettings) throws -> EditSettings) throws -> ToolOutput {
        guard !refs.isEmpty else { throw AgentError.badArgument("Name at least one other photo.") }
        var made: [(PhotoRef, EditSettings, Bool)] = []
        for ref in refs {
            let e = try ref.settings()
            var new = try body(ref, e).fitting(ref.master)
            if new.transform.upright.isPending { new = Upright.resolved(new, try ref.source()) }
            made.append((ref, new, new != e))
        }
        for (ref, e, changed) in made where changed { try ref.save(e) }
        return ToolOutput(["photos": .array(made.map { ref, e, changed in
            var o: [String: JSON] = ["photo": .string(ref.id.path), "changed": .bool(changed)]
            if e.transform.upright.noLines { o["note"] = "Upright found no strong lines on this photo." }
            return .object(o)
        }), "changed": .number(Double(made.filter(\.2).count))])
    }
}
