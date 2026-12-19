import Foundation
import PhotonCore

/// The Presets panel's groups (Lightroom's preset folders) from the command line and MCP, in the
/// same presets folder the app reads.
///
///     photon-cli preset-group list
///     photon-cli preset-group new "Portraits"
///     photon-cli preset-group move "Portraits" --preset "Warm skin"
///     photon-cli preset-group rename "Portraits" --to "People"
///     photon-cli preset-group hide "Photon Presets"        (Manage Presets: uncheck it)
///     photon-cli preset-group delete "People"              (and the presets in it)
enum PresetGroupTools {
    static let actions = ["list", "new", "rename", "delete", "move", "hide", "show"]

    static let all: [Tool] = [
        Tool(name: "preset_group", command: "preset-group",
             summary: "Preset groups (folders) in the Presets panel, as Lightroom's: list them (with each one's presets and whether Manage Presets hides it); new makes an empty group; rename renames one (its presets move with it); delete removes a group and the presets in it; move files a user preset in a group; hide / show take a group (built-in \"\(PresetFolders.builtIn)\" too) out of the panel or put it back. Presets without a group are in \"\(PresetFolders.userPresets)\".",
             properties: [
                "action": .object(["type": "string", "description": .string("One of " + actions.joined(separator: ", ") + " (default list)."),
                                   "enum": .array(actions.map { .string($0) })]),
                "group": .object(["type": "string", "description": "The group's name."]),
                "to": .object(["type": "string", "description": "rename: the new name."]),
                "preset": .object(["type": "string", "description": "move: the preset (name or id)."]),
             ],
             required: [], positionals: ["action", "group"], aliases: ["name": "group", "folder": "group"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let store = Operations.presetStore
        let action = try a.optString("action")?.lowercased() ?? "list"
        func group() throws -> String {
            let g = try a.optString("group")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !g.isEmpty else { throw AgentError.badArgument("Name the group.") }
            return g
        }
        func existing(_ g: String) throws -> String {
            let names = [PresetFolders.builtIn] + store.folders().names
            guard let n = names.first(where: { $0.caseInsensitiveCompare(g) == .orderedSame }) else {
                throw AgentError.notFound("No preset group “\(g)”. There are: \(names.joined(separator: ", ")).")
            }
            return n
        }
        switch action {
        case "list": break
        case "new": try store.newFolder(try group())
        case "rename":
            let g = try existing(try group())
            guard g != PresetFolders.builtIn, g != PresetFolders.userPresets else { throw AgentError.badArgument("“\(g)” can't be renamed.") }
            guard let to = try a.optString("to"), !to.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("Give the new name (to).") }
            try store.renameFolder(g, to: to)
        case "delete":
            let g = try existing(try group())
            guard g != PresetFolders.builtIn else { throw AgentError.badArgument("Photon's built-in presets can't be deleted; hide the group instead.") }
            try store.deleteFolder(g)
        case "move":
            let p = try Operations.findPreset(try a.string("preset"))
            guard !p.isBuiltIn else { throw AgentError.badArgument("“\(p.name)” is built into Photon and stays in \(PresetFolders.builtIn).") }
            try store.move(p.id, toFolder: try group())
        case "hide", "show":
            try store.setFolder(try existing(try group()), hidden: action == "hide")
        default: throw AgentError.badArgument("The action is one of \(actions.joined(separator: ", ")), not “\(action)”.")
        }
        let f = store.folders(), presets = store.list()
        var list: [JSON] = [.object(["name": .string(PresetFolders.builtIn), "builtIn": true, "hidden": .bool(f.hidden.contains(PresetFolders.builtIn)),
                                     "presets": .array(Preset.builtIns.map { .string($0.name) })])]
        for n in f.names {
            list.append(.object(["name": .string(n), "builtIn": false, "hidden": .bool(f.hidden.contains(n)),
                                 "presets": .array(presets.filter { ($0.folder ?? PresetFolders.userPresets) == n }.map { .string($0.name) })]))
        }
        return ToolOutput(["action": .string(action), "groups": .array(list)])
    }
}
