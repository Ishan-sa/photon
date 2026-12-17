import Foundation
import PhotonCore

/// Lightroom's group resets (⌥ turns "Tone" into "Reset Tone") from the command line and MCP.
///
///     photon-cli reset-group a.jpg tone
///     photon-cli reset-group a.jpg "noise reduction"
enum ResetGroupTools {
    private static let groups = DevelopGroup.allCases.map(\.rawValue)

    static let all: [Tool] = [
        Tool(name: "reset_group", command: "reset-group",
             summary: "Resets one group of a Develop panel to its defaults and leaves the rest of the photo's edits alone, like Lightroom's ⌥-click on a group label (Reset Tone, Reset Presence…): "
                + DevelopGroup.allCases.map { "\($0.rawValue) (\($0.label))" }.joined(separator: ", ") + ".",
             properties: [
                "photo": .object(["type": "string", "description": "Path to a photo, or a virtual copy's id."]),
                "group": .object(["type": "string", "description": .string("The group: " + groups.joined(separator: ", ") + " (labels like \"Noise Reduction\" work too)."),
                                  "enum": .array(groups.map { .string($0) })]),
             ],
             required: ["photo", "group"], positionals: ["photo", "group"], aliases: [:], run: reset),
    ]

    static func reset(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let name = try a.string("group")
        guard let group = DevelopGroup.named(name) else {
            throw AgentError.badArgument("No group “\(name)”. Groups: \(groups.joined(separator: ", ")).")
        }
        let before = try ref.settings()
        let after = group.resetting(before)
        if after != before { try ref.save(after) }
        return ToolOutput(Operations.result(ref, ["group": .string(group.rawValue), "changed": .bool(after != before)]))
    }
}
