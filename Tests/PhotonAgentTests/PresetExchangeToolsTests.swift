import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `compose-presets`, `menus` and `toolbar`: Edit ▸ Presets, Menus… and Toolbar… from the command line.
@Suite(.serialized, .sharedLibraries) struct PresetExchangeToolsTests {
    private let dir = Sandbox.dir()

    private func presets(_ args: JSON) async throws -> JSON { try await Sandbox.call("photon_compose_presets", args) }
    private func menus(_ args: JSON) async throws -> JSON { try await Sandbox.call("photon_menus", args) }
    private func bar(_ args: JSON) async throws -> JSON { try await Sandbox.call("photon_toolbar", args) }
    private func refusal(_ tool: String, _ args: JSON) async -> String {
        do { _ = try await Sandbox.call(tool, args); return "" } catch { return error.localizedDescription }
    }
    private func path(_ n: String) -> JSON { .string(dir.appendingPathComponent(n).path) }
    private func names(_ j: JSON, _ kind: String) -> [String] { j["presets"]?[kind]?.array?.filter { $0["built_in"] == nil }.compactMap { $0["name"]?.string } ?? [] }

    @Test func presetsGoOutAndComeBackWithoutTouchingWhatsThere() async throws {
        let tag = "XT \(UUID().uuidString.prefix(6))"
        func swatch(_ n: String) -> String { "\(tag) \(n)" }
        try SwatchLibrary.shared.change { $0.groups.append(SwatchGroup(tag, [Swatch(swatch("Ink"), RGB(0.1, 0.2, 0.3)), Swatch(swatch("Sand"), RGB(0.9, 0.8, 0.6))])) }
        try CustomShapeLibrary.shared.add(name: swatch("Block"), path: .rectangle(CGRect(x: 0, y: 0, width: 9, height: 9)))
        let mine: JSON = .string([swatch("Ink"), swatch("Sand"), swatch("Block")].joined(separator: ", "))
        let r = try await presets(["action": "export", "file": path("a.photonpresets"), "presets": mine])
        #expect(r["exported"]?["swatches"]?.number == 2 && r["exported"]?["shapes"]?.number == 1)

        // the same again: all there. Then one is gone and one is another colour
        var i = try await presets(["action": "import", "file": path("a.photonpresets")])
        #expect(i["added"]?.number == 0 && i["skipped"]?.number == 3)
        _ = try await presets(["action": "delete", "kind": "swatches", "presets": .string(swatch("Sand"))])
        try SwatchLibrary.shared.change { s in for g in s.groups.indices { for k in s.groups[g].swatches.indices where s.groups[g].swatches[k].name == swatch("Ink") { s.groups[g].swatches[k].color = RGB(1, 0, 0) } } }
        i = try await presets(["action": "import", "file": path("a.photonpresets")])
        #expect(i["added"]?.number == 2 && i["kinds"]?["swatches"]?["renamed"]?.array?.first?["to"]?.string == swatch("Ink 2"))
        let now = SwatchLibrary.shared.sheet.all.filter { $0.name.hasPrefix(tag) }
        #expect(now.map(\.name) == [swatch("Ink"), swatch("Ink 2"), swatch("Sand")] || now.map(\.name) == [swatch("Ink"), swatch("Sand"), swatch("Ink 2")], "\(now.map(\.name))")
        #expect(now.first { $0.name == swatch("Ink") }?.color == RGB(1, 0, 0))

        // a folder: a file each
        let f = try await presets(["action": "export", "file": path("out"), "kind": "swatches,shapes"])
        #expect(f["files"]?.array?.compactMap { $0.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == ["Swatches.ase", "Custom Shapes.photonpresets"])
        let seen = try await presets(["file": path("out"), "kind": "shapes"])
        #expect(names(seen, "shapes").contains(swatch("Block")))
    }

    @Test func renameMoveAndWhatIsRefused() async throws {
        let tag = "RM \(UUID().uuidString.prefix(6))"
        for n in ["a", "b"] { try CustomShapeLibrary.shared.add(name: "\(tag) \(n)", path: .rectangle(CGRect(x: 0, y: 0, width: n == "a" ? 5 : 7, height: 9))) }
        var r = try await presets(["action": "rename", "kind": "shapes", "presets": .string("\(tag) a"), "to": .string("\(tag) c")])
        #expect(names(r, "shapes").contains("\(tag) c") && !names(r, "shapes").contains("\(tag) a"))
        r = try await presets(["action": "move", "kind": "shapes", "presets": .string("\(tag) b"), "before": .string("\(tag) c")])
        #expect(names(r, "shapes").filter { $0.hasPrefix(tag) } == ["\(tag) b", "\(tag) c"])
        #expect(await refusal("photon_compose_presets", ["action": "delete", "kind": "shapes", "presets": "Heart"]).contains("Photon's own"))
        #expect(await refusal("photon_compose_presets", ["action": "delete", "presets": "Heart"]).contains("needs `kind`"))
        #expect(await refusal("photon_compose_presets", ["action": "import", "file": path("none.photonpresets")]).contains("There's no file"))
        #expect(await refusal("photon_compose_presets", ["kind": "fonts"]).contains("isn't a kind of preset"))
        #expect(await refusal("photon_compose_presets", ["action": "swap"]).contains("not “swap”"))
    }

    @Test func toolPresetsAreMadeAndShown() async throws {
        let tag = "TP \(UUID().uuidString.prefix(6))"
        let o = try await presets(["action": "options", "tool": "Dodge Tool"])
        #expect(o["id"]?.string == "dodge" && o["options"]?.array?.compactMap { $0["key"]?.string } == ["size", "hardness", "opacity", "range"])
        let r = try await presets(["action": "add", "tool": "dodge", "to": .string("\(tag) Lift"), "set": "size=300,Range=Shadows"])
        #expect(r["preset"]?["options"] == ["size": 300, "range": "shadows"] && r["preset"]?["tool"]?.string == "dodge")
        let g = try await presets(["action": "add", "tool": "gradient", "to": .string("\(tag) Fade"), "set": ["gradient": "Foreground to Transparent", "reverse": true], "foreground": "#ff0000"])
        #expect(g["preset"]?["options"] == ["gradient": "foregroundToTransparent", "reverse": true] && g["preset"]?["foreground"]?.string == "#FF0000")
        // a brush by name brings its size; a size that's given wins
        let brush = try #require(BrushLibrary.shared.sheet.all.first)
        let b = try await presets(["action": "add", "tool": "brush", "to": .string("\(tag) Named"), "set": ["brush": .string(brush.name), "hardness": 40]])
        #expect(b["preset"]?["options"]?["size"]?.number == min(max(brush.brush.tip.diameter, 1), 5000) && b["preset"]?["options"]?["hardness"]?.number == 40)
        let l = try await presets(["kind": "tools", "presets": .string("\(tag) Lift")])
        #expect(l["presets"]?["tools"]?.array?.first?["options"]?["size"]?.number == 300)
        #expect(await refusal("photon_compose_presets", ["action": "add", "tool": "dodge", "set": "size=0"]).contains("size is 1…5000"))
        #expect(await refusal("photon_compose_presets", ["action": "add", "tool": "dodge", "set": "wet=1"]).contains("It has size"))
        #expect(await refusal("photon_compose_presets", ["action": "add", "tool": "hand", "set": "size=1"]).contains("no options"))
        #expect(await refusal("photon_compose_presets", ["action": "add", "tool": "dodge", "set": "size=1", "foreground": "#ff0000"]).contains("foreground"))
        _ = try await presets(["action": "delete", "kind": "tools", "presets": .string(["Lift", "Fade", "Named"].map { "\(tag) \($0)" }.joined(separator: ","))])
        #expect(!ToolPresetLibrary.shared.saved.contains { $0.name.hasPrefix(tag) })
    }

    /// Photoshop's .abr holds the patterns its brushes use: Import takes them along, and an export has them again.
    @Test func aBrushFileBringsItsPatternAlong() async throws {
        let tag = "PB \(UUID().uuidString.prefix(6))"
        let c = LayerRaster.rgbaContext(12, 12)!
        for x in 0..<12 { c.setFillColor(gray: CGFloat(x) / 12, alpha: 1); c.fill(CGRect(x: x, y: 0, width: 1, height: 12)) }
        let paper = try PatternLibrary.shared.add(name: "\(tag) Weave", image: c.makeImage()!, id: UUID().uuidString)
        var b = BrushSettings(tip: BrushTip(diameter: 30, hardness: 1, spacing: 0.3))
        b.texture = BrushTexture(PatternFill(patternID: paper.id, name: paper.name))
        try BrushLibrary.shared.change { $0.loose.append(BrushPreset("\(tag) Rough", b)) }
        for file in ["r.abr", "r.photonpresets"] {
            _ = try await presets(["action": "export", "file": path(file), "kind": "brushes", "presets": .string("\(tag) Rough")])
            _ = try await presets(["action": "delete", "kind": "brushes", "presets": .string("\(tag) Rough")])
            _ = try await presets(["action": "delete", "kind": "patterns", "presets": .string("\(tag) Weave")])
            let r = try await presets(["action": "import", "file": path(file)])
            #expect(r["kinds"]?["brushes"]?["added"]?.array?.count == 1, "\(file): \(r)")
            let back = try #require(BrushLibrary.shared.sheet.all.first { $0.name == "\(tag) Rough" })
            let id = try #require(back.brush.texture?.pattern.patternID)
            #expect(PatternLibrary.shared.entries.contains { $0.id == id && $0.name == "\(tag) Weave" }, "\(file)")
        }
    }

    @Test func menusHideColourAndSave() async throws {
        try? FileManager.default.removeItem(at: MenuLayout.store().folder)
        var r = try await menus([:])
        #expect(r["set"]?.string == "Photon Defaults" && r["commands"]?.array?.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: MenuLayout.store().folder.path))      // looking writes nothing
        r = try await menus(["action": "hide", "command": "Edit ▸ Purge"])
        #expect(r["modified"]?.bool == true && r["commands"]?.array?.count == 4)
        _ = try await menus(["action": "color", "command": "edit > fill", "color": "purple"])
        r = try await menus([:])
        #expect(r["commands"]?.array?.count == 5 && r["commands"]?.array?.first { $0["id"]?.string == "edit.fill" }?["color"]?.string == "violet")
        _ = try await menus(["action": "save", "command": "Short"])
        r = try await menus(["action": "reset"])
        #expect(r["set"]?.string == "Photon Defaults" && r["modified"]?.bool == false && MenuLayout.store().current().value == .defaults)
        r = try await menus(["action": "use", "command": "short"])
        #expect(r["set"]?.string == "Short" && MenuLayout.store().current().value.hidden.count == 4)
        _ = try await menus(["action": "show", "command": "purge.all"])
        #expect(MenuLayout.store().current().value.hidden.count == 3)
        #expect(await refusal("photon_menus", ["action": "save", "command": "Photon Defaults"]).contains("Photon's own set"))
        #expect(await refusal("photon_menus", ["action": "hide", "command": "Edit ▸ Nothing"]).contains("no menu command"))
        #expect(await refusal("photon_menus", ["action": "color", "command": "edit.fill", "color": "teal"]).contains("isn't a menu colour"))
        _ = try await menus(["action": "export", "command": path("m.json")])
        _ = try await menus(["action": "reset"])
        r = try await menus(["action": "load", "command": path("m.json")])
        #expect(r["set"]?.string == "Short 2" && MenuLayout.store().current().value.hidden.count == 3)
    }

    @Test func theToolBarIsArranged() async throws {
        try? FileManager.default.removeItem(at: ToolBarLayout.store().folder)
        var r = try await bar(["action": "extras", "tools": "Note Tool, count"])
        #expect(r["extras"]?.array?.flatMap { $0.array ?? [] }.compactMap(\.string) == ["Note Tool", "Count Tool"])
        r = try await bar(["action": "group", "tools": "pencil", "with": "eraser", "before": "eraser"])
        #expect(ToolBarLayout.store().current().value.toolbar.contains { $0.prefix(2) == ["pencil", "eraser"] })
        r = try await bar(["action": "group", "tools": "pencil"])
        #expect(ToolBarLayout.store().current().value.toolbar.contains(["pencil"]))
        r = try await bar(["action": "widgets", "tools": "colors"])
        #expect(r["widgets"]?.array?.compactMap(\.string) == ["colors"])
        r = try await bar(["action": "shortcuts", "tools": "off"])
        #expect(r["extra_shortcuts"]?.string == "off")
        _ = try await bar(["action": "save", "tools": "Lean"])
        r = try await bar(["action": "clear"])
        #expect(r["toolbar"]?.array?.isEmpty == true)
        r = try await bar(["action": "toolbar", "tools": "brush"])
        #expect(ToolBarLayout.store().current().value.toolbar == [["brush"]])
        r = try await bar(["action": "reset"])
        #expect(ToolBarLayout.store().current().value == .defaults && r["sets"]?.array?.compactMap(\.string) == ["Photon Defaults", "Lean"])
        #expect(await refusal("photon_toolbar", ["action": "extras", "tools": "hammer"]).contains("There's no tool"))
        #expect(await refusal("photon_toolbar", ["action": "toolbar", "tools": "note", "before": "nothing"]).contains("There's no tool"))
    }
}
