import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `shortcuts`: Compose's keys and sets, as Edit ▸ Keyboard Shortcuts… changes them.
@Suite(.serialized) struct ShortcutToolsTests {
    init() throws {
        _ = Sandbox.ready
        try? FileManager.default.removeItem(at: PSShortcutStore.defaultFolder)       // the tests' own folder
    }

    private func call(_ args: JSON) async throws -> JSON { try await Sandbox.call("photon_shortcuts", args) }
    private func keys(_ id: String) -> [String] { PSKeymap(changes: PSShortcutStore().current().changes).keys(id).map(\.symbol) }

    private func refusal(_ args: JSON) async -> String {
        do { _ = try await call(args); return "" } catch { return error.localizedDescription }
    }

    @Test func listing() async throws {
        let r = try await call([:])
        #expect(r["set"]?.string == "Photon Defaults" && r["modified"]?.bool == false)
        let all = try #require(r["shortcuts"]?.array)
        #expect(all.count > 100 && all.allSatisfy { $0["keys"]?.array?.isEmpty == false })
        let hits = try #require(try await call(["search": "flatten"])["shortcuts"]?.array)
        #expect(hits.compactMap { $0["id"]?.string } == ["file.flattenEffects", "file.flattenMasks", "layer.flatten"])            // a search finds the ones without a key
        #expect(try await call(["search": "⇧⌘N"])["shortcuts"]?.array?.contains { $0["id"]?.string == "layer.newDialog" } == true)
        #expect(!FileManager.default.fileExists(atPath: PSShortcutStore.defaultFolder.path))   // looking writes nothing
    }

    @Test func settingAKey() async throws {
        let r = try await call(["action": "set", "command": "Layer > Flatten Image", "key": "ctrl+cmd+f9"])
        #expect(r["shortcut"]?["keys"]?.array?.compactMap(\.string) == ["⌃⌘F9"] && r["set"]?.string == "Photon Defaults (modified)")
        #expect(keys("layer.flatten") == ["⌃⌘F9"])
        _ = try await call(["action": "add", "command": "layer.flatten", "key": "ctrl+cmd+9"])
        #expect(keys("layer.flatten") == ["⌃⌘F9", "⌃⌘9"])
        _ = try await call(["action": "remove", "command": "Flatten Image", "key": "⌃⌘F9"])
        #expect(keys("layer.flatten") == ["⌃⌘9"])
        _ = try await call(["action": "default", "command": "Flatten Image"])
        #expect(keys("layer.flatten").isEmpty)
    }

    @Test func conflictsAreReportedAndNotApplied() async throws {
        let why = await refusal(["action": "set", "command": "layer.flatten", "key": "cmd+x"])
        #expect(why.contains("⌘X is already in use by Edit ▸ Cut") && why.contains("Nothing was changed"))
        #expect(keys("layer.flatten").isEmpty && keys("edit.cut").first == "⌘X")
        let r = try await call(["action": "set", "command": "layer.flatten", "key": "cmd+x", "replace": true])
        #expect(r["removed_from"]?.array?.first?["id"]?.string == "edit.cut")
        #expect(keys("layer.flatten") == ["⌘X"] && !keys("edit.cut").contains("⌘X"))
        // tools: another group's letter is a conflict, the group's own isn't
        #expect(await refusal(["action": "set", "command": "Brush Tool", "key": "m"]).contains("Marquee"))
        _ = try await call(["action": "set", "command": "Pencil", "key": "b"])
        #expect(keys("tool:pencil") == ["B"] && keys("tool:brush") == ["B"])
    }

    @Test func refusedKeys() async throws {
        #expect(await refusal(["action": "set", "command": "layer.flatten", "key": "f"]).contains("must include ⌘"))
        #expect(await refusal(["action": "set", "command": "layer.flatten", "key": "cmd+space"]).contains("macOS keeps"))
        #expect(await refusal(["action": "set", "command": "tool:brush", "key": "cmd+b"]).contains("single letter"))
        #expect(await refusal(["action": "set", "command": "layer.flatten", "key": "banana"]).contains("isn't a key"))
        #expect(await refusal(["action": "set", "command": "No Such Thing", "key": "cmd+b"]).contains("no command"))
        #expect(await refusal(["action": "set", "command": "Reveal All", "key": "cmd+f2"]).contains("several commands"))
        #expect(await refusal(["action": "bake"]).contains("bake"))
        #expect(PSShortcutStore().current().changes.isEmpty)
    }

    @Test func setsAndTheSummary() async throws {
        _ = try await call(["action": "set", "command": "layer.flatten", "key": "ctrl+cmd+9"])
        var r = try await call(["action": "save", "name": "Agent Keys"])
        #expect(r["set"]?.string == "Agent Keys" && r["modified"]?.bool == false)
        _ = try await call(["action": "remove", "command": "layer.flatten"])
        r = try await call(["action": "reset"])
        #expect(keys("layer.flatten") == ["⌃⌘9"])
        r = try await call(["action": "use", "name": "photon defaults"])
        #expect(r["set"]?.string == "Photon Defaults" && keys("layer.flatten").isEmpty)
        #expect(await refusal(["action": "save", "name": "agent keys"]).contains("already a set"))
        #expect(await refusal(["action": "save"]).contains("Photon's own"))
        #expect(await refusal(["action": "delete", "name": "Photon Defaults"]).contains("stays"))
        #expect(await refusal(["action": "use", "name": "Nobody's"]).contains("There are"))
        #expect(try await call(["action": "sets"])["sets"]?.array?.compactMap(\.string) == ["Photon Defaults", "Agent Keys"])
        let out = Sandbox.dir().appendingPathComponent("keys.html")
        _ = try await call(["action": "summarize", "out": .string(out.path)])
        #expect(try String(contentsOf: out, encoding: .utf8).contains("Flatten Image"))
        r = try await call(["action": "delete", "name": "Agent Keys"])
        #expect(r["sets"]?.array?.count == 1)
    }

    @Test func fromTheCommandLine() async throws {
        let t = try #require(Tools.all.first { $0.command == "shortcuts" })
        #expect(t.name == "photon_shortcuts" && t.positionals == ["action", "command", "key"])
    }
}
