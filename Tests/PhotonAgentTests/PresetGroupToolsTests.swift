import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite(.serialized) struct PresetGroupToolsTests {
    init() { _ = Sandbox.ready }

    @Test func groupsArePresetFolders() async throws {
        // its own store, for this test alone: others are saving presets at the same time
        let store = PresetStore(folder: Sandbox.dir().appendingPathComponent("Presets"))
        try await Operations.$presetStoreHere.withValue(store) { try await groups(in: store) }
    }

    private func groups(in store: PresetStore) async throws {
        let photo = Sandbox.photo(Sandbox.dir(), "a.jpg")
        var e = EditSettings(); e.light.contrast = 20
        try Sidecar.save(e, for: photo)
        _ = try await Tools.call("save_preset", ["photo": .string(photo.path), "name": "Punch"])
        _ = try await Tools.call("save_preset", ["photo": .string(photo.path), "name": "Soft", "folder": "Portraits"])
        func groups(_ out: ToolOutput) -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: (out.json["groups"]?.array ?? []).map { ($0["name"]?.string ?? "", ($0["presets"]?.array ?? []).compactMap(\.string)) })
        }
        var out = try await Tools.call("preset_group", [:])
        #expect(groups(out)["Portraits"] == ["Soft"] && groups(out)[PresetFolders.userPresets] == ["Punch"])
        _ = try await Tools.call("preset_group", ["action": "new", "group": "Travel"])
        _ = try await Tools.call("preset_group", ["action": "move", "group": "Travel", "preset": "Punch"])
        out = try await Tools.call("preset_group", ["action": "rename", "group": "travel", "to": "Trips"])
        #expect(groups(out)["Trips"] == ["Punch"] && groups(out)["Travel"] == nil)
        #expect(store.list().first { $0.name == "Punch" }?.folder == "Trips")
        out = try await Tools.call("preset_group", ["action": "hide", "group": .string(PresetFolders.builtIn)])
        #expect(out.json["groups"]?.array?.first?["hidden"] == true)
        // the groups file is never read as a preset
        #expect(store.list().count == 2)
        out = try await Tools.call("preset_group", ["action": "delete", "group": "Portraits"])
        #expect(groups(out)["Portraits"] == nil && store.list().map(\.name) == ["Punch"])
        await #expect(throws: AgentError.self) { try await Tools.call("preset_group", ["action": "delete", "group": .string(PresetFolders.builtIn)]) }
        let (t, a) = try CLI.parse(["preset-group", "move", "Trips", "--preset", "Punch"])
        #expect(t.name == "preset_group" && a["group"] == "Trips" && a["preset"] == "Punch")
    }
}
