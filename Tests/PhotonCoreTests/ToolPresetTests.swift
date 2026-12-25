import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Window ▸ Tool Presets: what a tool's options are, and presets of them.
struct ToolPresetTests {
    @Test func everyOptionTakesItsOwnStandard() {
        #expect(Set(ToolSettings.table.keys).isSubset(of: ToolBarLayout.allTools))
        #expect(ToolSettings.colored.allSatisfy { ToolSettings.table[$0] != nil })
        for (t, all) in ToolSettings.table {
            #expect(Set(all.map(\.key)).count == all.count, "\(t) has an option twice")
            for s in all where s.key != "character" && s.key != "paragraph" {
                #expect(s.standard.flatMap(s.fitted) == s.standard && s.standard != nil, "\(t).\(s.key)")
            }
        }
    }

    @Test func valuesAreHeldToTheirRange() {
        let f = ToolSettings.fitted(["size": .number(9999), "hardness": .number(-4), "opacity": .text("half"), "range": .text("SHADOWS"), "weather": .flag(true)], for: "dodge")
        #expect(f == ["size": .number(5000), "hardness": .number(0), "range": .text("shadows")])
        #expect(ToolSettings.fitted(["size": .number(3)], for: "hand").isEmpty)
    }

    @Test func valuesSurviveJSON() throws {
        let v: [String: PresetValue] = ["a": .flag(true), "b": .number(1), "c": .text("x"), "d": .list([.null, .number(0.5)]), "e": .object(["f": .flag(false)])]
        #expect(try JSONDecoder().decode([String: PresetValue].self, from: JSONEncoder().encode(v)) == v)
        let b = BrushSettings(tip: BrushTip(diameter: 33, hardness: 0.25, spacing: 0.4))
        #expect(PresetValue(encoding: b).decoded(BrushSettings.self) == b)
        for g in [GradientChoice.foregroundToBackground, .foregroundToTransparent, .fixed(name: "Dusk", GradientPreset.builtIn()[3].gradient)] {
            #expect(ToolGradient.choice(ToolGradient.value(g)) == g)
        }
    }

    @Test func theLibraryNamesReadsAndLeavesOutWhatItCannotRead() throws {
        let f = PresetMergeTests.folder().appendingPathComponent("Tool Presets.json"), lib = ToolPresetLibrary(file: f)
        #expect(lib.saved.isEmpty)
        let a = try lib.add(ToolPreset(" Mine ", tool: "lasso", ["feather": .number(3)]))
        let b = try lib.add(ToolPreset("mine", tool: "dodge", ["size": .number(9)]))
        #expect(a.name == "Mine" && b.name == "mine 2" && lib.saved == [a, b])
        #expect(throws: PresetProblem.self) { try lib.add(ToolPreset("  ", tool: "lasso", [:])) }
        #expect(ToolPreset.suggestedName("lasso", among: ["Lasso Tool 1"]) == "Lasso Tool 2")
        // one for a tool of a later Photon
        var list = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [[String: Any]]
        list[0]["tool"] = "teleport"
        try JSONSerialization.data(withJSONObject: list).write(to: f)
        #expect(lib.saved == [b])
    }

    @Test func photonsOwnAreWhole() {
        #expect(Set(ToolPreset.builtIn.map(\.id)).count == ToolPreset.builtIn.count)
        for p in ToolPreset.builtIn { #expect(!p.settings.isEmpty && ToolSettings.fitted(p.settings, for: p.tool) == p.settings, "\(p.name)") }
    }

    /// The brush inside brings its tip and its pattern, and follows the pattern to a new id.
    @Test func aToolPresetTakesItsBrushAlong() throws {
        let a = try PresetMergeTests.filled(3), b = try PresetMergeTests.empty(), f = PresetMergeTests.folder().appendingPathComponent("T.photonpresets")
        try b.patterns.add(name: "Other", image: PresetMergeTests.tile(90), id: "weave-3")
        try PresetFile.write(PresetSet.library([.tools], in: a), to: f)
        let m = try PresetFile.read(f).merge(into: b)
        #expect(m[.tools].added == ["Dry Brush"] && m.notes.isEmpty)
        let p = try #require(b.tools.saved.first), s = try #require(p.brush)
        #expect(p.settings["size"] == .number(80) && p.foreground == RGB(1, 0, 0))
        #expect(FileManager.default.fileExists(atPath: b.brushes.tips.appendingPathComponent(s.tip.sample!).path))
        let id = try #require(s.texture?.pattern.patternID)
        #expect(id != "weave-3" && b.patterns.entries.contains { $0.id == id })
    }
}
