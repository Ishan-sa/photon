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
        Tool(name: "photon_quick_develop", command: "quick-develop",
             summary: "Moves settings on several photos from where each one is (Lightroom's Quick Develop): change exposure=+0.33 makes every photo a third of a stop brighter and keeps their differences. Values stop at the end of their slider. For the same value on all use photon_auto_sync.",
             properties: [
                "photos": prop(["array", "string"], "The photos to change (paths, or virtual copy ids).", ["items": ["type": "string"]]),
                "change": prop(["array", "object", "string"], "key=±amount strings, or an object {key: amount}. Keys: \(QuickDevelop.Control.allCases.map(\.rawValue).joined(separator: ", ")). Lightroom's arrows are 1/3 and 1 stop for exposure, 5 and 20 for the rest.", ["items": ["type": "string"]]),
                "white_balance": prop("string", "asShot, auto, or a light source, which only RAWs take. Set before `change`.", ["enum": .array(WhiteBalanceMode.allCases.filter { $0 != .custom }.map { .string($0.rawValue) })]),
                "treatment": prop("string", "color or blackAndWhite.", ["enum": ["color", "blackAndWhite"]]),
                "ratio": prop("string", "Crop ratio: original, 3:2, 4:3, 16:9 or 1:1."),
                "auto_tone": prop("boolean", "Set each photo's tone sliders automatically first."),
             ], required: ["photos"], positionals: ["photos"], aliases: ["wb": "white_balance"], run: quickDevelop),
    ]

    static func quickDevelop(_ a: Arguments) throws -> ToolOutput {
        var seen = Set<URL>()
        let refs = try a.strings("photos").map(PhotoRef.resolve).filter { seen.insert($0.id).inserted }
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the photos to change.") }
        var steps: [(QuickDevelop.Control, Double)] = []
        func add(_ k: String, _ v: Double?) throws {
            let name = k.trimmingCharacters(in: .whitespaces)
            guard let c = QuickDevelop.Control(rawValue: name.lowercased()) else {
                throw AgentError.badArgument("“\(name)” isn't one of \(QuickDevelop.Control.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            guard let v, v.isFinite else { throw AgentError.badArgument("“\(name)” takes how far to move it, such as +5 or -5.") }
            steps.append((c, v))
        }
        if let v = a.raw["change"], !v.isNull {
            if let o = v.object { for (k, n) in o.sorted(by: { $0.key < $1.key }) { try add(k, n.number ?? n.string.flatMap { Double($0) }) } } else {
                for s in try a.strings("change").flatMap({ $0.split(whereSeparator: { ", ".contains($0) }).map(String.init) }) {
                    guard let eq = s.firstIndex(of: "=") else { throw AgentError.badArgument("“\(s)”: write key=+amount or key=-amount.") }
                    try add(String(s[..<eq]), Double(s[s.index(after: eq)...]))
                }
            }
        }
        var wb: WhiteBalanceMode?
        if let n = try a.optString("white_balance") {
            guard let m = WhiteBalanceMode(rawValue: n), m != .custom else {
                throw AgentError.badArgument("“white_balance” is one of \(WhiteBalanceMode.allCases.filter { $0 != .custom }.map(\.rawValue).joined(separator: ", ")).")
            }
            wb = m
        }
        var mono: Bool?
        if let t = try a.optString("treatment") {
            guard let v = ["color": false, "blackandwhite": true][t.lowercased()] else { throw AgentError.badArgument("“treatment” is color or blackAndWhite.") }
            mono = v
        }
        var ratio: CropRatio?
        if let r = try a.optString("ratio") {
            let named: [String: CropRatio] = ["original": .original, "3:2": .r3x2, "4:3": .r4x3, "16:9": .r16x9, "1:1": .r1x1]
            guard let v = named[r.lowercased().replacingOccurrences(of: "x", with: ":")] else { throw AgentError.badArgument("“ratio” is original, 3:2, 4:3, 16:9 or 1:1. crop takes any other.") }
            ratio = v
        }
        let auto = try a.bool("auto_tone")
        guard !steps.isEmpty || wb != nil || mono != nil || ratio != nil || auto else {
            throw AgentError.badArgument("Give what to change: change, white_balance, treatment, ratio or auto_tone.")
        }
        var rows: [JSON] = [], n = 0
        for ref in refs {
            try FileLock.hold(ref.master.deletingPathExtension(), kind: "tool", wait: 120) {
                let was = try ref.settings()
                var e = was
                let src = auto || wb != nil || ratio != nil ? try ref.source() : nil
                if let mono, e.light.isMonochrome != mono { e.light.setTreatment(monochrome: mono) }
                if let wb, let src {
                    if wb == .auto { e.light.takeWhiteBalance(from: AutoWhiteBalance.auto(src, light: e.light)) }
                    else { e = QuickDevelop.whiteBalance(e, wb, isRAW: src.asShotWhiteBalance != nil) }
                }
                if auto, let src { e = QuickDevelop.tone(e, from: AutoTone.estimate(src, e)) }
                for (c, by) in steps { e = QuickDevelop.nudge(e, c, by: by) }
                if let ratio, let src { e = QuickDevelop.crop(e, ratio, sourceSize: src.size) }
                let left = ref.item.isVideo ? e.videoNote : nil
                e = e.fitting(ref.master)
                if e != was { try ref.save(e); n += 1 }
                var row: [String: JSON] = ["photo": .string(ref.id.path), "changed": .bool(e != was)]
                if let left { row["videoNote"] = .string(left) }
                for (c, _) in steps { row[c.rawValue] = .number(QuickDevelop.value(e, c)) }
                rows.append(.object(row))
            }
        }
        return ToolOutput(["photos": .array(rows), "changed": .number(Double(n))])
    }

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
            try ref.checkVideo(out)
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
