import Foundation
import PhotonCore

/// Lightroom's Auto Sync from the command line and MCP: one change made on several photos at once.
/// (Sync Settings, one photo's settings put on others, is sync_settings.)
///
///     photon-cli auto-sync a.ARW b.ARW c.ARW --set exposure=0.3
enum SyncTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_auto_sync", command: "auto-sync",
             summary: "Makes one change on several photos (Lightroom's Auto Sync): only the settings in `set` change, each to the same value; everything else on each photo stays. A value that's wrong for any of them changes none. To send one photo's settings to others use sync_settings.",
             properties: [
                "photos": prop(["array", "string"], "The photos to change (paths, or virtual copy ids).", ["items": ["type": "string"]]),
                "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}, as set_settings takes them.", ["items": ["type": "string"]]),
             ], required: ["photos", "set"], positionals: ["photos"], aliases: [:], run: autoSync),
    ]

    static func autoSync(_ a: Arguments) throws -> ToolOutput {
        var seen = Set<URL>()
        let refs = try a.strings("photos").map(PhotoRef.resolve).filter { seen.insert($0.id).inserted }
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the photos to change.") }
        let sets = try Operations.assignments(a)
        guard !sets.isEmpty else { throw AgentError.badArgument("Give what to change with “set”: key=value.") }
        func changed(_ ref: PhotoRef) throws -> (EditSettings, Bool) {
            let e = try ref.settings()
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
            return (out, out != e)
        }
        for ref in refs { _ = try changed(ref) }            // all of them checked before any is saved
        var rows: [JSON] = [], n = 0
        for ref in refs {
            try FileLock.hold(ref.master.deletingPathExtension(), kind: "tool", wait: 120) {
                let (e, new) = try changed(ref)
                if new { try ref.save(e); n += 1 }
                rows.append(.object(["photo": .string(ref.id.path), "changed": .bool(new)]))
            }
        }
        return ToolOutput(["photos": .array(rows), "changed": .number(Double(n))])
    }
}
