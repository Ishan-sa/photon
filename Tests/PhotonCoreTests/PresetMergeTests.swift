import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Edit ▸ Presets: exporting, importing (which merges) and the Preset Manager's buttons, in libraries of
/// their own.
struct PresetMergeTests {
    static func folder() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-presets-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func tile(_ seed: Int, _ n: Int = 12) -> CGImage {
        let c = LayerRaster.rgbaContext(n, n)!
        for y in 0..<n { for x in 0..<n {
            c.setFillColor(red: CGFloat((x * 7 + seed * 31) % 255) / 255, green: CGFloat((y * 13 + seed * 17) % 255) / 255, blue: 0.5, alpha: 1)
            c.fill(CGRect(x: x, y: y, width: 1, height: 1))
        } }
        return c.makeImage()!
    }

    static func tip(_ seed: Int, deep: Bool = false) -> BrushTipImage {
        BrushTipImage(width: 9, height: 7, pixels: (0..<63).map { UInt16(($0 * 311 + seed * 977 + seed / 255 * $0) % 255) * 257 + (deep ? UInt16($0) : 0) }, deep: deep)!
    }

    static func square(_ s: CGFloat) -> VectorPath { .rectangle(CGRect(x: 0, y: 0, width: s, height: s)) }

    /// A home with something of its own in every library.
    static func filled(_ seed: Int = 0) throws -> PresetHome {
        let h = PresetHome(folder: folder())
        let paper = try h.patterns.add(name: "Weave", image: tile(seed), id: "weave-\(seed)")
        let t = tip(seed)
        BrushTips.add(t)
        var chalk = BrushSettings(tip: BrushTip(diameter: 40 + Double(seed), hardness: 1, spacing: 0.3, sample: t.id))
        chalk.texture = BrushTexture(PatternFill(patternID: paper.id, name: paper.name))
        try h.brushes.change { $0 = BrushSheet(groups: [BrushGroup("Dry", [BrushPreset("Chalk", chalk), BrushPreset("Soft", BrushSettings(tip: BrushTip(diameter: 12, hardness: 0, spacing: 0.25)))])],
                                               loose: [BrushPreset("Loner", BrushSettings(tip: BrushTip(diameter: 5, hardness: 0.5, spacing: 0.25)))]) }
        try h.swatches.change { $0 = SwatchSheet(groups: [SwatchGroup("Brand", [Swatch("Ink", RGB(0.1, 0.2, 0.3)), Swatch("Sand", RGB(0.9, 0.8, 0.6))])], loose: [Swatch("Odd", RGB(0.4, 0.1, 0.9))]) }
        try h.gradients.change { $0 = [GradientPreset("Dusk", GradientFill.two(RGB(0.1, 0, 0.3), RGB(1, 0.5, 0.2)), group: "Skies")] }
        try h.gradients.addGroup("Skies")
        try h.styles.add(StylePreset(name: "Woven", styles: [.patternOverlay(StylePatternOverlay(PatternFill(patternID: paper.id, name: paper.name)))]))
        try h.shapes.add(name: "Block", path: square(20))
        try h.crops.add(CropPreset("Story", .ratio(9, 16)))
        var toning = HDRToning(); toning.radius = 77
        try h.toning.save(HDRToningPreset(name: "Mine", toning: toning))
        try DocActionStore.save([DocAction(name: "Flat", steps: [DocActionStep(.flatten)])], to: h.actions)
        try h.tools.add(ToolPreset("Dry Brush", tool: "brush", ["brush": PresetValue(encoding: chalk), "size": .number(80)], foreground: RGB(1, 0, 0)))
        return h
    }

    static func names(_ h: PresetHome, _ k: PresetKind) -> [String] { PresetLibraries.items(k, in: h).filter { !$0.builtIn }.map(\.name) }
    static func empty() throws -> PresetHome {
        let h = PresetHome(folder: folder())
        try h.brushes.change { $0 = BrushSheet() }
        try h.swatches.change { $0 = SwatchSheet() }
        try DocActionStore.save([], to: h.actions)
        return h
    }

    // MARK: One file

    @Test func aFileCarriesEverythingToAnotherMac() throws {
        let a = try Self.filled(), b = try Self.empty(), f = Self.folder().appendingPathComponent("All.photonpresets")
        try PresetFile.write(.library(in: a), to: f)
        let m = try PresetFile.read(f).merge(into: b)
        #expect(m.notes.isEmpty)
        for k in PresetKind.allCases {
            #expect(Self.names(b, k) == Self.names(a, k), "\(k)")
            #expect(m[k].added.count == Self.names(a, k).count)
            #expect(m[k].skipped.isEmpty && m[k].renamed.isEmpty)
        }
        // the tip and the tile came along
        let chalk = b.brushes.sheet.all.first { $0.name == "Chalk" }!
        #expect(FileManager.default.fileExists(atPath: b.brushes.tips.appendingPathComponent(chalk.brush.tip.sample!).path))
        #expect(chalk.brush.texture?.pattern.patternID == "weave-0")
        #expect(b.patterns.preset(b.patterns.entries[0])!.looksLike(a.patterns.preset(a.patterns.entries[0])!))
        #expect(b.brushes.sheet.groups.map(\.name) == ["Dry"] && b.brushes.sheet.loose.map(\.name) == ["Loner"])
        #expect(b.gradients.groups == ["Skies"])
    }

    @Test func importingTwiceChangesNothing() throws {
        let a = try Self.filled(), b = try Self.empty()
        let s = PresetSet.library(in: a)
        try s.merge(into: b)
        let before = PresetSet.library(in: b)
        let again = try s.merge(into: b)
        #expect(again.added == 0)
        for k in PresetKind.allCases { #expect(again[k].skipped.count == Self.names(a, k).count, "\(k)") }
        let after = PresetSet.library(in: b)
        #expect(after.brushes == before.brushes && after.swatches == before.swatches && after.gradients == before.gradients && after.styles == before.styles)
        #expect(after.shapes == before.shapes && after.crops == before.crops && after.toning == before.toning && after.actions == before.actions && after.tools == before.tools)
        #expect(after.patterns.map(\.id) == before.patterns.map(\.id))
        // into the library it came from, too
        #expect(try s.merge(into: a).added == 0)
    }

    /// They're made anew each time until the first change is saved.
    @Test func theActionsPhotonStartsWithAreSkippedToo() throws {
        let a = PresetHome(folder: Self.folder()), f = Self.folder().appendingPathComponent("A.photonpresets")
        try PresetFile.write(.library([.actions], in: a), to: f)
        let m = try PresetFile.read(f).merge(into: PresetHome(folder: Self.folder()))
        #expect(m.added == 0 && m.skipped == DocActionStore.defaults.count, "\(m.summary)")
    }

    @Test func oneWithATakenNameIsKeptBesideAndOnlyOnce() throws {
        let mine = try Self.filled(0), theirs = try Self.filled(1)
        // the same names, other contents
        try theirs.swatches.change { $0.groups[0].swatches[0].color = RGB(0.7, 0, 0) }
        try theirs.gradients.change { $0[0].gradient = .two(.black, RGB(0, 1, 0)) }
        try theirs.shapes.change { $0[0].path = Self.square(33) }
        try theirs.crops.change { $0[0].spec = .ratio(4, 9) }
        try theirs.toning.change { $0[0].toning.radius = 12 }
        try DocActionStore.update(theirs.actions) { $0[0].steps.append(DocActionStep(.flatten)) }
        let had = PresetSet.library(in: mine), s = PresetSet.library(in: theirs)
        let m = try s.merge(into: mine)
        #expect(Self.names(mine, .brushes) == ["Chalk", "Soft", "Chalk 2", "Loner"])
        #expect(m[.brushes].renamed == [.init(from: "Chalk", to: "Chalk 2")] && m[.brushes].skipped == ["Soft", "Loner"])
        #expect(Self.names(mine, .swatches) == ["Ink", "Sand", "Ink 2", "Odd"])
        #expect(Self.names(mine, .gradients) == ["Dusk", "Dusk 2"])
        #expect(Self.names(mine, .styles) == ["Woven", "Woven 2"])
        #expect(Self.names(mine, .patterns) == ["Weave", "Weave 2"])
        #expect(Self.names(mine, .shapes) == ["Block", "Block 2"])
        #expect(Self.names(mine, .crops) == ["Story", "Story 2"])
        #expect(Self.names(mine, .toning) == ["Mine", "Mine 2"])
        #expect(Self.names(mine, .actions) == ["Flat", "Flat 2"])
        // what was there is as it was
        let now = PresetSet.library(in: mine)
        #expect(now.brushes.groups[0].brushes.prefix(2) == had.brushes.groups[0].brushes[...])
        #expect(now.gradients[0] == had.gradients[0] && now.styles[0] == had.styles[0] && now.shapes[0] == had.shapes[0] && now.crops[0] == had.crops[0])
        #expect(now.patterns[0].looksLike(had.patterns[0]))
        // and a second time there's nothing new: "Chalk 2" is their Chalk
        #expect(try s.merge(into: mine).added == 0)
    }

    @Test func aPatternIdThatsTakenByAnotherPictureIsChangedInWhatUsesIt() throws {
        let mine = try Self.filled(0), theirs = try Self.filled(1)
        // their Weave under the id mine has
        try theirs.patterns.remove("weave-1")
        try theirs.patterns.add(name: "Other", image: Self.tile(9), id: "weave-0")
        func use(_ p: inout BrushPreset) { p.brush.texture?.pattern = PatternFill(patternID: "weave-0", name: "Other") }
        try theirs.brushes.change { use(&$0.groups[0].brushes[0]) }
        try theirs.styles.change { $0[0].styles = [.patternOverlay(StylePatternOverlay(PatternFill(patternID: "weave-0", name: "Other")))] }
        try PresetSet.library(in: theirs).merge(into: mine)
        let new = mine.patterns.entries.first { $0.name == "Other" }!
        #expect(new.id != "weave-0")
        #expect(mine.brushes.sheet.all.first { $0.name == "Chalk 2" }?.brush.texture?.pattern.patternID == new.id)
        #expect(PatternReferences.ids(in: mine.styles.saved.last!) == [new.id])
        #expect(PatternReferences.ids(in: mine.styles.saved.first!) == ["weave-0"])
        #expect(try PresetSet.library(in: theirs).merge(into: mine).added == 0)
    }

    @Test func aStyleBringsItsPatternWhenPatternsArentChosen() throws {
        let a = try Self.filled(), b = try Self.empty(), f = Self.folder().appendingPathComponent("Styles.photonpresets")
        let s = PresetSet.library(in: a).only([.styles])
        #expect(s.kinds == [.styles])
        try PresetFile.write(s, to: f)
        let m = try PresetFile.read(f).merge(into: b)
        #expect(m.lines.map(\.kind) == [.styles, .patterns] && Self.names(b, .patterns) == ["Weave"])
        #expect(Self.names(b, .brushes).isEmpty)
    }

    @Test func photonsOwnAreSkippedAndCanBeExported() throws {
        let b = try Self.empty(), f = Self.folder().appendingPathComponent("Built-in.photonpresets")
        let own = PresetSet.builtIn()
        #expect(own.kinds == [.gradients, .styles, .patterns, .shapes, .crops, .toning, .tools])
        try PresetFile.write(own, to: f)
        let m = try PresetFile.read(f).merge(into: b)
        #expect(m.added == 0 && m[.gradients].skipped.count == own.gradients.count && m[.patterns].skipped.count == own.patterns.count)
    }

    // MARK: Photoshop's formats and folders

    @Test func photoshopsFilesAreSkippedWhenThereAlready() throws {
        let a = try Self.filled(), dir = Self.folder()
        // a deep tip rounds on its way through .abr
        let deep = Self.tip(5, deep: true)
        BrushTips.add(deep)
        try a.brushes.change {
            $0.groups[0].brushes[0].brush.texture = nil                      // (the texture's file is the app's library's: photon-cli's tests have that)
            $0.loose.append(BrushPreset("Deep", BrushSettings(tip: BrushTip(diameter: 33.3, hardness: 1, spacing: 0.17, angle: 12.345, sample: deep.id))))
        }
        let s = PresetSet.library(in: a)
        for (k, x) in [(PresetKind.brushes, "abr"), (.gradients, "grd"), (.swatches, "ase"), (.swatches, "aco")] {
            let f = dir.appendingPathComponent("Set.\(x)")
            try PresetFile.write(s.only([k]), to: f)
            let r = try PresetFile.read(f, grouped: false)
            #expect(r.items(k).count == s.items(k).count)
            if x != "aco" { #expect(try r.merge(into: a).added == 0, "\(x)") }          // an .aco has no groups: its colours come in loose
        }
        let b = try Self.empty(), f = dir.appendingPathComponent("Set.abr")
        #expect(try PresetLibraries.load(.brushes, from: f, into: b)[.brushes].added.count == 4)
        #expect(b.brushes.sheet.groups.map(\.name) == ["Set", "Dry"])
        #expect(try PresetLibraries.load(.brushes, from: f, into: b).added == 0)
    }

    @Test func aFolderHasAFileForEachKindAndNeverOverwrites() throws {
        let a = try Self.filled(), b = try Self.empty(), dir = Self.folder()
        try a.brushes.change { $0.groups[0].brushes[0].brush.texture = nil }
        try Data("mine".utf8).write(to: dir.appendingPathComponent("Brushes.abr"))
        let files = try PresetFile.write(.library(in: a), toFolder: dir)
        #expect(files.map(\.lastPathComponent) == ["Brushes-2.abr", "Swatches.ase", "Gradients.grd", "Styles.photonpresets", "Patterns.photonpresets", "Custom Shapes.photonpresets",
                                                    "Crop Tool Presets.photonpresets", "HDR Toning.photonpresets", "Actions.photonpresets", "Tools.photonpresets"])
        #expect(try Data(contentsOf: dir.appendingPathComponent("Brushes.abr")) == Data("mine".utf8))
        let s = try PresetFile.read(dir)
        #expect(s.notes.count == 1)                                          // the damaged one is told about, and the rest read
        try s.merge(into: b)
        for k in PresetKind.allCases { #expect(Self.names(b, k) == Self.names(a, k), "\(k)") }
        #expect(b.brushes.sheet.loose.map(\.name) == ["Loner"])
    }

    @Test func aFileOnlyTakesItsKind() throws {
        let s = PresetSet.library(in: try Self.filled()), dir = Self.folder()
        #expect(throws: PresetProblem.self) { try PresetFile.write(s, to: dir.appendingPathComponent("a.abr")) }
        #expect(throws: PresetProblem.self) { try PresetFile.write(s.only([.shapes]), to: dir.appendingPathComponent("a.grd")) }
        #expect(throws: PresetProblem.self) { try PresetFile.write(s, to: dir.appendingPathComponent("a.zip")) }
        #expect(throws: PresetProblem.self) { try PresetFile.write(PresetSet(), to: dir.appendingPathComponent("a.photonpresets")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func damagedAndNewerFilesAreRefusedAndOddOnesReadInPart() throws {
        func read(_ s: String) throws -> PresetSet { try PresetFile.read(Data(s.utf8), name: "x.photonpresets") }
        #expect(throws: PresetProblem.self) { try read("nonsense") }
        #expect(throws: PresetProblem.self) { try read(#"{"format":"other","version":1}"#) }
        #expect(throws: PresetProblem.self) { try read(#"{"format":"photon-presets","version":9,"crops":[]}"#) }
        #expect(throws: PresetProblem.self) { try read(#"{"format":"photon-presets","version":1}"#) }
        let ok = try PresetFile.data(PresetSet.library(in: try Self.filled()).only([.crops, .patterns]))
        var o = try JSONSerialization.jsonObject(with: ok) as! [String: Any]
        o["crops"] = (o["crops"] as! [Any]) + ["not a preset"]
        o["patterns"] = (o["patterns"] as! [Any]) + [["id": "../../out", "name": "Evil", "files": ["png": PNGWriter.data(Self.tile(3))!.base64EncodedString()]], ["id": "x"]]
        let s = try PresetFile.read(JSONSerialization.data(withJSONObject: o), name: "x")
        #expect(s.crops.count == 1 && s.patterns.count == 2 && s.notes.count == 1)
        // an id that isn't a file name gets one that is
        let b = try Self.empty()
        try s.merge(into: b)
        #expect(b.patterns.entries.allSatisfy { !$0.file.contains("/") && FileManager.default.fileExists(atPath: b.patterns.folder.appendingPathComponent($0.file).path) })
        #expect(b.patterns.entries.map(\.name) == ["Weave", "Evil"])
    }

    @Test func aBrushFileWithHundredsOfTipsKeepsThemAll() throws {
        let sheet = BrushSheet(loose: (0..<300).map { i in
            let t = Self.tip(1000 + i)
            return BrushPreset("B\(i)", BrushSettings(tip: BrushTip(diameter: 9, hardness: 1, spacing: 0.25, sample: t.id)))
        })
        let dir = Self.folder()
        for i in 0..<300 { try BrushTips.save(Self.tip(1000 + i), in: dir) }
        BrushTips.look(in: dir)
        let f = dir.appendingPathComponent("Many.abr")
        try BrushFile.write(sheet, to: f)
        let ids = Set(sheet.all.flatMap(\.brush.samples))
        #expect(ids.count == 300)
        for merge in [true, false] {
            let b = try Self.empty()
            if merge { try PresetFile.read(f).merge(into: b) } else { try b.brushes.importFile(f) }
            #expect(ids.allSatisfy { FileManager.default.fileExists(atPath: b.brushes.tips.appendingPathComponent($0).path) })
        }
    }

    // MARK: The Preset Manager's buttons

    @Test func renameDeleteAndReorderInEveryLibrary() throws {
        let h = try Self.filled()
        // two more of each kind
        for i in 1...2 {
            var s = PresetSet.library(in: h)
            for g in s.brushes.groups.indices { s.brushes.groups[g].brushes = [BrushPreset("N\(i)", BrushSettings(tip: BrushTip(diameter: 60 + Double(i), hardness: 1, spacing: 0.25)))] }
            s.brushes.loose = []
            s.swatches = SwatchSheet(groups: [SwatchGroup("Brand", [Swatch("N\(i)", RGB(Double(i) / 9, 0, 0))])])
            s.gradients = [GradientPreset("N\(i)", .two(RGB(Double(i) / 9, 0, 0), .white), group: "Skies")]
            s.styles = [StylePreset(name: "N\(i)", styles: [], fill: Double(i) / 9)]
            s.patterns = [PresetPattern(id: "n\(i)", name: "N\(i)", image: Self.tile(50 + i))]
            s.shapes = [CustomShape(name: "N\(i)", path: Self.square(CGFloat(60 + i)))]
            s.crops = [CropPreset("N\(i)", .ratio(Double(i + 20), 9))]
            var t = HDRToning(); t.radius = 20 + Double(i)
            s.toning = [HDRToningPreset(name: "N\(i)", toning: t)]
            s.actions = [DocAction(name: "N\(i)", steps: (0...i).map { _ in DocActionStep(.flatten) })]
            s.tools = [ToolPreset("N\(i)", tool: "brush", ["size": .number(Double(i))])]
            try s.merge(into: h)
        }
        for k in PresetKind.allCases {
            func mine() -> [PresetItem] { PresetLibraries.items(k, in: h).filter { !$0.builtIn } }
            let first = mine(), a = first[0], n1 = first.first { $0.name == "N1" }!, n2 = first.first { $0.name == "N2" }!
            if k.hasOrder {
                try PresetLibraries.move(k, [n1.id, n2.id], before: a.id, in: h)
                #expect(mine().prefix(3).map(\.name) == ["N1", "N2", a.name], "\(k)")
                #expect(mine()[0].group == a.group)
                try PresetLibraries.nudge(k, [n1.id], up: false, in: h)
                #expect(mine().prefix(3).map(\.name) == ["N2", "N1", a.name], "\(k)")
                try PresetLibraries.nudge(k, [n2.id], up: true, in: h)                  // already first
                try PresetLibraries.nudge(k, [n1.id], up: true, in: h)
                #expect(mine().prefix(2).map(\.name) == ["N1", "N2"], "\(k)")
                try PresetLibraries.move(k, [n1.id], before: nil, in: h)
                #expect(mine().filter { $0.group == a.group }.last?.name == "N1", "\(k)")
            } else { #expect(throws: PresetProblem.self) { try PresetLibraries.move(k, [n1.id], before: a.id, in: h) } }
            try PresetLibraries.rename(k, n1.id, to: " Renamed ", in: h)
            #expect(mine().contains { $0.name == "Renamed" } && !mine().contains { $0.name == "N1" }, "\(k)")
            if k.uniqueNames { #expect(throws: PresetProblem.self) { try PresetLibraries.rename(k, n2.id, to: "renamed", in: h) } }
            #expect(throws: PresetProblem.self) { try PresetLibraries.rename(k, n2.id, to: "  ", in: h) }
            let count = mine().count
            try PresetLibraries.delete(k, [n2.id, a.id], in: h)
            #expect(mine().count == count - 2 && !mine().contains { $0.name == "N2" }, "\(k)")
            #expect(throws: PresetProblem.self) { try PresetLibraries.delete(k, [n2.id], in: h) }
            if let own = PresetLibraries.items(k, in: h).first(where: \.builtIn) {
                #expect(throws: PresetProblem.self) { try PresetLibraries.delete(k, [own.id], in: h) }
                #expect(throws: PresetProblem.self) { try PresetLibraries.rename(k, own.id, to: "x", in: h) }
            }
        }
    }

    @Test func theActionsPhotonStartsWithCanBeRenamedBeforeAnythingIsSaved() throws {
        let h = PresetHome(folder: Self.folder()), a = PresetLibraries.items(.actions, in: h)
        #expect(a.count == 3)
        try PresetLibraries.rename(.actions, a[1].id, to: "Mapped", in: h)
        #expect(PresetLibraries.items(.actions, in: h).map(\.name) == [a[0].name, "Mapped", a[2].name])
    }

    @Test func aSetOfChosenPresetsHasMineAndPhotons() throws {
        let h = try Self.filled(), all = PresetLibraries.items(.gradients, in: h)
        let own = all.first(where: \.builtIn)!, s = PresetLibraries.set([.gradients: [all[0].id, own.id]], in: h)
        #expect(s.gradients.map(\.name) == ["Dusk", own.name] && s.kinds == [.gradients])
    }

    @Test func twoProgramsImportingAtOnceLoseNothing() async throws {
        let b = try Self.empty()
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<6 { g.addTask {
                var s = PresetSet()
                s.crops = [CropPreset("Same", .ratio(Double(i + 1), 7))]
                s.gradients = [GradientPreset("G\(i)", .two(RGB(Double(i) / 7, 0, 0), .white))]
                try s.merge(into: b)
            } }
            try await g.waitForAll()
        }
        #expect(b.crops.saved.count == 6 && Set(b.crops.saved.map(\.name)).count == 6 && b.gradients.saved.count == 6)
    }
}

private extension GradientFill {
    static func two(_ a: RGB, _ b: RGB) -> GradientFill { var g = GradientFill(); g.stops = [GradientStop(0, a), GradientStop(1, b)]; return g }
}
