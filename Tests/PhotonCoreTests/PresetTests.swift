import Testing
import Foundation
@testable import PhotonCore

/// A photo's settings with something set in every group, plus crop, transform, guides and a turn.
private func busySettings() -> EditSettings {
    var e = EditSettings()
    e.light.exposure = 0.7; e.light.contrast = 20; e.light.highlights = -40; e.light.shadows = 35
    e.light.temperature = 12; e.light.tint = -6; e.light.clarity = 15; e.light.vibrance = 10
    e.hsl.saturation[ColorBand.blue.rawValue] = -30
    e.detail.sharpenAmount = 60; e.detail.noiseLuminance = 20
    e.lens.distortion = 10; e.lens.removeChromaticAberration = true
    e.effects.vignetteAmount = -20; e.effects.grainAmount = 15
    e.layers = [Layer(.exposure(ExposureAdjust())),
                Layer(.retouch(Retouch(strokes: [RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.02, hardness: 0.5, flow: 1, opacity: 1), dx: 0.1, dy: 0)])))]
    e.transform.vertical = 12
    e.guides = [Guide(x1: 0, y1: 0, x2: 0, y2: 100)]
    e.crop = CropRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5)
    e.quarterTurns = 1
    return e
}

private func roundTrip(_ p: Preset) throws -> Preset {
    try JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(p))
}

private func tempFolder() -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "photon-presets-\(UUID().uuidString)", directoryHint: .isDirectory)
    return u
}

@Test func presetRoundTrip() throws {
    let p = Preset(name: "Everything", from: busySettings(), groups: Set(PresetGroup.allCases))
    let q = try roundTrip(p)
    #expect(q == p)
    #expect(q.groups == Set(PresetGroup.allCases))
    #expect(q.values.light.exposure == 0.7 && q.values.light.temperature == 12)
    #expect(q.values.layers.count == 1)   // the Retouch layer never goes into a preset
}

@Test func presetOnlyStoresIncludedGroups() throws {
    let p = Preset(name: "HSL", from: busySettings(), groups: [.hsl])
    #expect(p.values.light.isDefault && p.values.detail.isDefault && p.values.layers.isEmpty)
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
    #expect(json["hsl"] != nil)
    #expect(json["light"] == nil && json["detail"] == nil && json["layers"] == nil && json["crop"] == nil)
}

@Test func whiteBalanceOnlyLeavesExposureAlone() {
    let p = Preset(name: "WB", from: busySettings(), groups: [.whiteBalance])
    var target = EditSettings()
    target.light.exposure = -1.2; target.light.contrast = 5
    let out = p.apply(to: target)
    #expect(out.light.temperature == 12 && out.light.tint == -6)
    #expect(out.light.exposure == -1.2 && out.light.contrast == 5)
    #expect(out.hsl.isDefault && out.detail.isDefault && out.effects.isDefault && out.layers.isEmpty)
}

@Test func lightGroupKeepsWhiteBalanceAndExposure() {
    let p = Preset(name: "Light", from: busySettings(), groups: [.light])
    var target = EditSettings()
    target.light.exposure = 0.3; target.light.temperature = -20; target.light.tint = 4
    let out = p.apply(to: target)
    #expect(out.light.contrast == 20 && out.light.highlights == -40 && out.light.clarity == 15)
    #expect(out.light.exposure == 0.3 && out.light.temperature == -20 && out.light.tint == 4)
    // with Exposure included, exposure travels too
    let q = Preset(name: "Light+EV", from: busySettings(), groups: [.light, .exposure])
    #expect(q.apply(to: target).light.exposure == 0.7)
}

@Test func eachGroupCopiesOnlyItself() {
    let src = busySettings()
    for g in PresetGroup.allCases {
        let out = Preset(name: g.label, from: src, groups: [g]).apply(to: EditSettings())
        #expect((out.hsl == src.hsl) == (g == .hsl), "\(g)")
        #expect((out.detail == src.detail) == (g == .detail), "\(g)")
        #expect((out.lens == src.lens) == (g == .lens), "\(g)")
        #expect((out.effects == src.effects) == (g == .effects), "\(g)")
        #expect(!out.layers.isEmpty == (g == .layers), "\(g)")
    }
}

@Test func layersGetFreshIdsAndRetouchIsDropped() {
    let src = busySettings()
    let p = Preset(name: "Layers", from: src, groups: [.layers])
    var target = EditSettings()
    let ownRetouch = Layer(.retouch(Retouch()))
    target.layers = [ownRetouch, Layer(.invert)]
    let out = p.apply(to: target)
    // the target keeps its own Retouch layer; its other layers are replaced by the preset's
    #expect(out.layers.count == 2)
    #expect(out.layers[0] == ownRetouch)
    #expect(out.layers[1].adjustment == src.layers[0].adjustment)
    #expect(out.layers[1].id != src.layers[0].id)
    // applying twice gives new ids each time
    #expect(p.apply(to: target).layers[1].id != out.layers[1].id)
}

@Test func photoSpecificSettingsAreNeverTouched() {
    let p = Preset(name: "All", from: busySettings(), groups: Set(PresetGroup.allCases))
    var target = EditSettings()
    target.transform.horizontal = -7
    target.guides = [Guide(x1: 1, y1: 2, x2: 3, y2: 4)]
    target.crop = CropRect(x: 0.2, y: 0, w: 0.8, h: 1, ratio: .r3x2)
    target.quarterTurns = 3
    let out = p.apply(to: target)
    #expect(out.transform == target.transform)
    #expect(out.guides == target.guides)
    #expect(out.crop == target.crop)
    #expect(out.quarterTurns == 3)
}

@Test func isAppliedTracksTheLook() {
    let p = Preset(name: "Look", from: busySettings(), groups: [.light, .hsl, .layers])
    var e = EditSettings()
    #expect(!p.isApplied(to: e))
    e = p.apply(to: e)
    #expect(p.isApplied(to: e))
    e.light.exposure = 1   // exposure isn't part of this preset
    #expect(p.isApplied(to: e))
    e.light.contrast += 1
    #expect(!p.isApplied(to: e))
}

@Test func lenientDecoding() throws {
    let json = """
    {"name": "Hand made", "groups": ["light", "curves", "effects"],
     "light": {"contrast": 30, "clarity": "lots"}, "effects": {"grainAmount": 20},
     "hsl": {"hue": [10]}}
    """
    let p = try JSONDecoder().decode(Preset.self, from: Data(json.utf8))
    #expect(p.name == "Hand made")
    #expect(p.groups == [.light, .effects])                // unknown group skipped
    #expect(p.values.light.contrast == 30 && p.values.light.clarity == 0)
    #expect(p.values.effects.grainAmount == 20 && p.values.effects.grainSize == 25)
    #expect(p.values.hsl.isDefault)                        // not an included group
    // no group list: include whatever has values
    let q = try JSONDecoder().decode(Preset.self, from: Data(#"{"hsl": {"saturation": [0,0,0,0,0,-50]}}"#.utf8))
    #expect(q.groups == [.hsl] && q.name == "Untitled")
    #expect(q.values.hsl.saturation[ColorBand.blue.rawValue] == -50)
}

@Test func builtInsDecodeAndAreNotDefault() throws {
    #expect(Preset.builtIns.count == 6)
    #expect(Set(Preset.builtIns.map(\.id)).count == 6)
    for p in Preset.builtIns {
        #expect(try roundTrip(p) == p, "\(p.name)")
        #expect(p.isBuiltIn)
        #expect(!p.groups.contains(.whiteBalance) && !p.groups.contains(.exposure) && !p.groups.contains(.layers))
        let out = p.apply(to: EditSettings())
        #expect(!out.isDefault, "\(p.name)")
        #expect(!out.light.toneIsDefault, "\(p.name)")
        #expect(out.light.exposure == 0 && out.light.temperature == 0)
    }
    #expect(Preset.builtIns.filter { $0.values.light.saturation == -100 }.count == 2)
}

@Test func storeCRUD() throws {
    let dir = tempFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = PresetStore(folder: dir)
    #expect(store.list().isEmpty)   // folder doesn't exist yet

    let b = Preset(name: "beta", from: busySettings(), groups: [.light])
    let a = Preset(name: "Alpha", from: busySettings(), groups: [.hsl, .detail])
    let urlB = try store.save(b)
    try store.save(a)
    #expect(urlB.lastPathComponent == "beta.json")
    #expect(store.list().map(\.name) == ["Alpha", "beta"])
    #expect(store.list()[0] == a)

    // update
    var a2 = Preset(name: "Alpha", from: EditSettings(), groups: [.hsl], id: a.id)
    try store.update(a2)
    #expect(store.list().first { $0.id == a.id }?.groups == [.hsl])
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)

    // rename moves the file
    let renamed = try store.rename(a.id, to: "  Zulu  ")
    #expect(renamed.name == "Zulu")
    #expect(store.list().map(\.name) == ["beta", "Zulu"])
    #expect(FileManager.default.fileExists(atPath: dir.appending(path: "Zulu.json").path))
    #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "Alpha.json").path))

    // same name twice gets its own file
    let c = Preset(name: "beta", from: EditSettings(), groups: [.effects])
    #expect(try store.save(c).lastPathComponent == "beta 2.json")
    #expect(store.list().count == 3)

    // delete
    try store.delete(b.id)
    #expect(store.list().map(\.id).contains(b.id) == false)
    #expect(store.list().count == 2)

    // update of a deleted preset fails
    a2.id = b.id
    #expect(throws: PresetStore.StoreError.self) { try store.update(a2) }
}

@Test func storeSkipsUnreadableFiles() throws {
    let dir = tempFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = PresetStore(folder: dir)
    try store.save(Preset(name: "Good", from: busySettings(), groups: [.light]))
    try Data("{ not json".utf8).write(to: dir.appending(path: "Broken.json"))
    try Data("[1, 2, 3]".utf8).write(to: dir.appending(path: "Array.json"))
    try Data("hello".utf8).write(to: dir.appending(path: "notes.txt"))
    #expect(store.list().map(\.name) == ["Good"])
    // a new preset never overwrites the unreadable file that already has its name
    #expect(try store.save(Preset(name: "Broken", from: EditSettings(), groups: [.hsl])).lastPathComponent == "Broken 2.json")
}

@Test func fileNamesAreSafe() {
    #expect(PresetStore.fileName(for: "Moody") == "Moody.json")
    #expect(PresetStore.fileName(for: "B&W / Film: 400?") == "B&W - Film- 400-.json")
    #expect(PresetStore.fileName(for: "../../etc/passwd") == "-..-etc-passwd.json")
    #expect(PresetStore.fileName(for: ".hidden") == "hidden.json")
    #expect(PresetStore.fileName(for: "   ") == "Preset.json")
    #expect(PresetStore.fileName(for: "line\nbreak\ttab") == "line-break-tab.json")
    #expect(PresetStore.fileName(for: String(repeating: "x", count: 300)).count == 85)
    for name in ["a/b", "..", "\\x", "c:d"] {
        #expect(!PresetStore.fileName(for: name).contains("/"))
        #expect(!PresetStore.fileName(for: name).hasPrefix("."))
    }
}
