import Foundation
import PhotonCore

/// Lightroom's Before state from the command line and MCP (Settings ▸ Copy After's Settings to
/// Before ⌥⇧⌘←, Copy Before's Settings to After ⌥⇧⌘→, Swap ⌥⇧⌘↑). Saved in the photo's sidecar,
/// where the app's Before / After views read it. (History steps live only in the app's session:
/// the app's History ▸ Copy History Step Settings to Before has no command-line form.)
///
///     photon-cli before a.jpg copy-after        (Before = the current settings)
///     photon-cli before a.jpg swap
///     photon-cli before a.jpg reset             (Before = the unedited photo again)
enum BeforeTools {
    static let actions = ["show", "copy-after", "copy-to-after", "swap", "reset"]

    static let all: [Tool] = [
        Tool(name: "photon_before", command: "before",
             summary: "A photo's Before state (what Before / After compares with): show it; copy-after sets it to the current settings (Lightroom's Copy After's Settings to Before); copy-to-after makes the current settings the Before's (Copy Before's Settings to After); swap exchanges them; reset makes Before the unedited photo again.",
             properties: [
                "photo": .object(["type": "string", "description": "Path to a photo, or a virtual copy's id."]),
                "action": .object(["type": "string", "description": .string("One of " + actions.joined(separator: ", ") + " (default show)."),
                                   "enum": .array(actions.map { .string($0) })]),
             ],
             required: ["photo"], positionals: ["photo", "action"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let ref = try PhotoRef.resolve(try a.string("photo"))
        let action = try a.optString("action")?.lowercased() ?? "show"
        let after = try ref.settings()
        let before = Sidecar.before(for: ref.id)
        switch action {
        case "show": break
        case "copy-after": try Sidecar.saveBefore(after, for: ref.id)
        case "copy-to-after": try ref.save(before ?? EditSettings())
        case "swap":
            try ref.save(before ?? EditSettings())
            try Sidecar.saveBefore(after, for: ref.id)
        case "reset": try Sidecar.saveBefore(nil, for: ref.id)
        default: throw AgentError.badArgument("The action is one of \(actions.joined(separator: ", ")), not “\(action)”.")
        }
        let now = Sidecar.before(for: ref.id)
        var extra: [String: JSON] = ["action": .string(action), "beforeIsDefault": .bool(now == nil)]
        if let now { extra["beforeExposure"] = .number(now.light.exposure) }
        return ToolOutput(Operations.result(ref, extra))
    }
}
