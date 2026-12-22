import Foundation
import PhotonCore

/// Lightroom's Upright (the Transform panel's Auto, Level, Vertical, Full) from the command line and
/// MCP: finds the photo's own lines (door frames, windows, wall corners) and straightens it.
///
///     photon-cli upright room.ARW vertical
///     photon-cli upright *.ARW auto                  (each from its own lines)
///     photon-cli upright room.ARW auto --keep-crop   (⌥-click: the crop and Transform sliders stay)
///     photon-cli upright room.ARW update             (again, after the lens corrections changed)
///     photon-cli upright room.ARW off
enum UprightTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let modes = ["off", "auto", "guided", "level", "vertical", "full", "update"]

    static let all: [Tool] = [
        Tool(name: "photon_upright", command: "upright",
             summary: "Straightens photos by their own lines (Lightroom's Upright): vertical makes door frames, windows and wall corners upright; level only turns the photo; full also squares up the wall ahead; auto balances the three (verticals upright, a wall that nearly faces the camera squared up); guided uses the guides saved with the photo (straighten adds them); off takes it away; update works it out again after the lens corrections changed. Furniture, stairs and plants are ignored. A photo without strong lines is left as it is, and says so (noLines). The crop and the Transform sliders start over unless keep_crop.",
             properties: [
                "photos": prop(["array", "string"], "Photos (paths, or virtual copy ids like photo.ARW.copy-1). Each is worked out by itself.", ["items": ["type": "string"]]),
                "mode": prop("string", modes.joined(separator: ", ") + ".", ["enum": .array(modes.map { .string($0) })]),
                "keep_crop": prop("boolean", "Keep the crop and the Transform sliders as they are (Lightroom's ⌥-click)."),
                "constrain_crop": prop("boolean", "Constrain Crop: true keeps empty corners out of the picture, false shows them. Default: as it is."),
             ], required: ["photos"], positionals: ["photos"], aliases: [:], run: upright),
    ]

    static func upright(_ a: Arguments) throws -> ToolOutput {
        let (refs, name) = try RatingTools.targets(a, key: "mode") { modes.contains($0.lowercased()) }
        let word = name.lowercased()
        guard modes.contains(word) else { throw AgentError.badArgument("The mode is \(modes.joined(separator: ", ")), not “\(name)”.") }
        let keep = try a.bool("keep_crop")
        var out: [JSON] = []
        for ref in refs {
            try FileLock.hold(ref.master.deletingPathExtension(), kind: "tool", wait: 120) {
                let src = try ref.source()
                var e = try ref.settings()
                let mode = word == "update" ? e.transform.upright.mode : UprightMode(rawValue: word)!
                if word == "update", mode == .off { throw AgentError.badArgument("\(ref.id.lastPathComponent) has no Upright to update.") }
                if mode == .guided, e.guides.count < 2 {
                    throw AgentError.badArgument("Guided needs two or more guides on \(ref.id.lastPathComponent): straighten adds them.")
                }
                if a.has("constrain_crop") { e.transform.constrainCrop = try a.bool("constrain_crop") }
                e = Upright.choose(mode, e, src, keepingCrop: keep || word == "update")
                try ref.save(e)
                var o: [String: JSON] = ["photo": .string(ref.id.path), "mode": .string(mode.rawValue), "noLines": .bool(e.transform.upright.noLines)]
                if let t = Upright.turned(e, width: Double(e.workingSize(src.size).width), height: Double(e.workingSize(src.size).height)) {
                    o["rotatedBy"] = .number((t.rotation * 100).rounded() / 100)
                    o["keepsShare"] = .number((t.kept * 1000).rounded() / 1000)
                }
                if e.transform.upright.noLines { o["note"] = "No strong lines found: the photo is as it was. Draw guides with straighten instead." }
                if let n = ref.note { o["note"] = .string(n) }
                out.append(.object(o))
            }
        }
        return ToolOutput(["photos": .array(out)])
    }
}
