import Foundation
import Testing
@testable import PhotonCore

private func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("versions-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
private func touch(_ dir: URL, _ names: [String]) {
    for n in names { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([0])) }
}

// MARK: History labels

@Test func historyLabelsFromDiffs() {
    let a = EditSettings()
    var b = a; b.light.exposure = 0.35
    #expect(HistoryLabel.describe(from: a, to: b) == "Exposure +0.35")
    var c = b; c.light.contrast = -20
    #expect(HistoryLabel.describe(from: b, to: c) == "Contrast -20")
    var d = c; d.light.temperature = 12; d.light.tint = 4
    #expect(HistoryLabel.describe(from: c, to: d) == "Temperature, Tint")
    #expect(HistoryLabel.describe(from: d, to: EditSettings()) == "Reset All")

    var crop = c; crop.crop = CropRect(x: 0.1, y: 0.1, w: 0.8, h: 0.8)
    #expect(HistoryLabel.describe(from: c, to: crop) == "Crop")

    var curve = c; curve.toneCurve.rgb = [CurvePoint(0, 0), CurvePoint(128, 150), CurvePoint(255, 255)]
    #expect(HistoryLabel.describe(from: c, to: curve) == "Tone Curve")

    var hsl = c; hsl.hsl.saturation[ColorBand.blue.rawValue] = -40
    #expect(HistoryLabel.describe(from: c, to: hsl) == "Saturation Blue -40")

    var resetBasic = crop; resetBasic.light = LightParams()
    var withCurve = resetBasic; withCurve.toneCurve = curve.toneCurve
    #expect(HistoryLabel.describe(from: crop, to: resetBasic) == "Reset Basic")
    #expect(HistoryLabel.describe(from: crop, to: withCurve) == "Basic, Tone Curve")
    var param = c; param.toneCurve.highlights = 20
    #expect(HistoryLabel.describe(from: c, to: param) == "Curve Highlights +20")

    var turned = c; turned.quarterTurns = 1
    #expect(HistoryLabel.describe(from: c, to: turned) == "Rotate Right")
}

@Test func historyLabelsForLayersAndMasks() {
    let a = EditSettings()
    var b = a; b.layers = [Layer(.curves(Curves()))]
    #expect(HistoryLabel.describe(from: a, to: b) == "Add Layer: Curves")
    var c = b; c.layers[0].mask = Mask(base: 0, items: [MaskItem(.add, .sky)])
    #expect(HistoryLabel.describe(from: b, to: c) == "Mask: Sky")
    var d = c; d.layers[0].visible = false
    #expect(HistoryLabel.describe(from: c, to: d) == "Hide Layer: Curves")
    var e = d; e.layers[0].opacity = 0.5
    #expect(HistoryLabel.describe(from: d, to: e) == "Opacity: Curves 50%")
    #expect(HistoryLabel.describe(from: e, to: a) == "Reset All")
    var f = e; f.light.exposure = 1; f.layers = []
    #expect(HistoryLabel.describe(from: e, to: f) == "Delete Layer: Curves + 1 more")
}

@Test func historyLabelNamesAppliedPreset() {
    var base = EditSettings(); base.light.exposure = 0.4
    var look = EditSettings(); look.light.contrast = 30; look.light.saturation = -20
    let preset = Preset(name: "Moody", from: look, groups: [.light])
    let after = preset.apply(to: base)
    #expect(HistoryLabel.describe(from: base, to: after, presets: [preset]) == "Preset: Moody")
    #expect(HistoryLabel.describe(from: base, to: after) == "Contrast, Saturation")
}

// MARK: History stack

@Test func historyJumpKeepsLaterStepsAsRedo() {
    var h = EditHistory()
    var s = [EditSettings()]
    for i in 1...4 { var e = s.last!; e.light.exposure = Double(i) / 10; s.append(e) }
    for i in 1...4 { h.record(from: s[i - 1], to: s[i]) }
    var current = s[4]
    #expect(h.position == 4 && h.count == 5)
    #expect(h.steps(current: current).map(\.label) == ["Open", "Exposure +0.10", "Exposure +0.10", "Exposure +0.10", "Exposure +0.10"])

    current = h.jump(to: 1, from: current)
    #expect(current == s[1])
    #expect(h.position == 1 && h.redo.count == 3)
    let steps = h.steps(current: current)
    #expect(steps.count == 5)
    #expect(steps.filter(\.isCurrent).map(\.index) == [1])
    #expect(steps.filter(\.isUndone).map(\.index) == [2, 3, 4])
    #expect(steps.map(\.settings) == s)

    // redo walks forward again, step by step
    current = h.redo(from: current)!
    #expect(current == s[2])
    current = h.jump(to: 4, from: current)
    #expect(current == s[4] && !h.canRedo)

    // back to the start, then a new change drops the redo steps
    current = h.jump(to: 0, from: current)
    #expect(current == s[0] && h.redo.count == 4)
    var other = current; other.light.contrast = 10
    h.record(from: current, to: other, label: "Snapshot: Look A")
    #expect(!h.canRedo)
    #expect(h.steps(current: other).map(\.label) == ["Open", "Snapshot: Look A"])

    h.clear()
    #expect(h.isEmpty && h.steps(current: other).count == 1)
}

@Test func historyIgnoresNoOpChanges() {
    var h = EditHistory()
    h.record(from: EditSettings(), to: EditSettings())
    #expect(h.isEmpty)
}

// MARK: Snapshots in the sidecar

@Test func snapshotsRoundTripInSidecar() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    var s = EditSettings(); s.light.exposure = 0.5
    var look = EditSettings(); look.light.contrast = 40; look.layers = [Layer(.invert)]
    let snap = Snapshot(name: "Look A", settings: look, date: Date(timeIntervalSince1970: 1_800_000_000))
    try Sidecar.save(s, snapshots: [snap], for: photo)

    #expect(try Sidecar.load(for: photo) == s)
    let back = Sidecar.snapshots(for: photo)
    #expect(back == [snap])

    // the file is still the settings at the top level, plus a snapshots array
    let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: Sidecar.url(for: photo))) as! [String: Any]
    #expect((obj["light"] as? [String: Any])?["exposure"] as? Double == 0.5)
    #expect((obj["snapshots"] as? [Any])?.count == 1)

    // other readers (agents, photon-cli, the change tracker) ignore the snapshots
    #expect(try JSONDecoder().decode(EditSettings.self, from: Data(contentsOf: Sidecar.url(for: photo))) == s)

    // a plain save (an agent's) keeps the snapshots
    var s2 = s; s2.light.exposure = 1
    try Sidecar.save(s2, for: photo)
    #expect(Sidecar.snapshots(for: photo) == [snap])
    #expect(try Sidecar.load(for: photo) == s2)

    // default settings with snapshots: the file stays
    try Sidecar.save(EditSettings(), for: photo)
    #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
    #expect(try Sidecar.load(for: photo) == EditSettings())
    // and goes when the last snapshot does
    try Sidecar.save(EditSettings(), snapshots: [], for: photo)
    #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
}

@Test func oldSidecarsStillLoad() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    try Data(#"{"version":1,"light":{"exposure":0.25}}"#.utf8).write(to: Sidecar.url(for: photo))
    var want = EditSettings(); want.light.exposure = 0.25
    #expect(try Sidecar.load(for: photo) == want)
    #expect(Sidecar.snapshots(for: photo).isEmpty)

    // a damaged snapshot is skipped, the others and the settings still load
    let json = #"{"light":{"exposure":0.25},"snapshots":[{"name":"broken"},{"name":"ok","settings":{"light":{"contrast":5}}}]}"#
    try Data(json.utf8).write(to: Sidecar.url(for: photo))
    #expect(try Sidecar.load(for: photo) == want)
    #expect(Sidecar.snapshots(for: photo).map(\.name) == ["ok"])
}

// MARK: Virtual copies

@Test func virtualCopyIDsAndSidecarPaths() {
    let master = URL(fileURLWithPath: "/photos/DSC01.ARW")
    let id = VirtualCopy.id(for: master, index: 2)
    #expect(id.path == "/photos/DSC01.ARW.copy-2")
    #expect(Sidecar.url(for: id).lastPathComponent == "DSC01.ARW.copy-2.photon.json")
    #expect(VirtualCopy.sidecarURL(for: master, index: 2).path == "/photos/DSC01.ARW.copy-2.photon.json")
    let p = VirtualCopy.parse(id)
    #expect(p?.master == master && p?.index == 2)
    #expect(VirtualCopy.parse(master) == nil)
    #expect(VirtualCopy.parse(URL(fileURLWithPath: "/photos/notes.txt.copy-1")) == nil)
    #expect(VirtualCopy.parse(URL(fileURLWithPath: "/photos/a.jpg.copy-01")) == nil)
    #expect(VirtualCopy.master(of: id) == master)

    let item = PhotoItem(master: master).virtualCopy(2)
    #expect(item.id == id && item.isVirtualCopy && item.copyLabel == "Copy 2")
    #expect(PhotoItem(master: master).id == master)
    #expect(PhotoItem(master: master).copyLabel == nil)
}

@Test func scanFindsVirtualCopiesNextToTheirPhoto() throws {
    let d = tempDir()
    touch(d, ["a.ARW", "a.jpg", "b.jpg", "a.ARW.photon.json", "a.ARW.copy-2.photon.json", "a.ARW.copy-1.photon.json",
              "gone.jpg.copy-1.photon.json", "b.jpg.copy-x.photon.json"])
    #expect(try PhotoScanner.scan(d).map(\.id.lastPathComponent) == ["a.ARW", "b.jpg"])
    let items = try PhotoScanner.scan(d, virtualCopies: true)
    #expect(items.map(\.id.lastPathComponent) == ["a.ARW", "a.ARW.copy-1", "a.ARW.copy-2", "b.jpg"])
    #expect(items[1].master.lastPathComponent == "a.ARW" && items[1].companion?.lastPathComponent == "a.jpg")
    #expect(items[2].copyIndex == 2)
    #expect(VirtualCopy.indices(of: d.appendingPathComponent("a.ARW")) == [1, 2])
}

@Test func virtualCopySidecarsAreIndependentAndKeptWhenUnedited() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    let copy = VirtualCopy.id(for: photo, index: 1)
    var m = EditSettings(); m.light.exposure = 1
    var c = EditSettings(); c.light.exposure = -1
    try Sidecar.save(m, for: photo)
    try Sidecar.save(c, for: copy)
    #expect(try Sidecar.load(for: photo) == m)
    #expect(try Sidecar.load(for: copy) == c)
    // an unedited copy still exists (its sidecar is all there is of it)
    try Sidecar.save(EditSettings(), for: copy)
    #expect(FileManager.default.fileExists(atPath: VirtualCopy.sidecarURL(for: photo, index: 1).path))
    #expect(try PhotoScanner.scan(d, virtualCopies: true).count == 2)
    // the change tracker follows a copy's own sidecar
    var t = SidecarTracker()
    t.record(EditSettings(), for: copy)
    try Sidecar.save(c, for: copy)
    #expect(t.changes().map(\.photo) == [copy])
}

@Test func exportNamesCopiesDistinctly() {
    let master = URL(fileURLWithPath: "/p/DSC01.ARW")
    var o = ExportOptions()
    let items = [PhotoItem(master: master), PhotoItem(master: master).virtualCopy(1), PhotoItem(master: master).virtualCopy(2)]
    #expect(ExportNaming.names(for: items, options: o) == ["DSC01.jpg", "DSC01-copy-1.jpg", "DSC01-copy-2.jpg"])
    o.suffix = "-edit"; o.format = .png
    #expect(ExportNaming.outputName(for: items[1], options: o) == "DSC01-copy-1-edit.png")
    #expect(ExportNaming.names(for: [items[1], items[1]], options: o) == ["DSC01-copy-1-edit.png", "DSC01-copy-1-edit 2.png"])
}

@Test func fillsInUseCoverCopiesAndSnapshots() throws {
    let d = tempDir(); touch(d, ["a.jpg"])
    let photo = d.appendingPathComponent("a.jpg")
    func withFill(_ f: String) -> EditSettings {
        var r = Retouch(); r.fills = [FillPatch(file: f, x: 0, y: 0, w: 0.1, h: 0.1, engine: "content-aware")]
        var e = EditSettings(); e.layers = [Layer(.retouch(r))]; return e
    }
    try Sidecar.save(withFill("master.png"), snapshots: [Snapshot(name: "s", settings: withFill("snap.png"))], for: photo)
    try Sidecar.save(withFill("copy.png"), for: VirtualCopy.id(for: photo, index: 1))
    #expect(Sidecar.fillsInUse(for: photo) == ["master.png", "snap.png", "copy.png"])
    #expect(Sidecar.fillsInUse(for: VirtualCopy.id(for: photo, index: 1)) == ["master.png", "snap.png", "copy.png"])
    // an unreadable copy means "don't know": nothing may be cleaned up
    try Data("{ nope".utf8).write(to: VirtualCopy.sidecarURL(for: photo, index: 1))
    #expect(Sidecar.fillsInUse(for: photo) == nil)
}
