import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

struct DocumentLayerOpsTests {
    typealias Ops = DocumentLayerOps

    /// Top → bottom: Group 1 [Curves 1, Layer 2], Layer 1, Background.
    func sample() -> PhotonDocument {
        let canvas = DocCanvas(width: 400, height: 300)
        var doc = PhotonDocument(canvas: canvas)
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        func paint(_ n: String) -> DocLayer { DocLayer(.paint(PaintContent(width: 400, height: 300, transform: .centred(in: canvas))), name: n) }
        doc.layers = [
            bg,
            paint("Layer 1"),
            DocLayer(.group(GroupContent(children: [paint("Layer 2"), DocLayer(.adjustment(.invert), name: "Curves 1")])), name: "Group 1"),
        ]
        return doc
    }

    func id(_ name: String, _ doc: PhotonDocument) -> UUID { doc.allLayers.first { $0.name == name }!.id }
    func order(_ doc: PhotonDocument) -> [String] { Ops.displayOrder(doc).map { doc.layer($0)!.name } }

    @Test func displayOrderIsTopToBottomWithGroupsBeforeChildren() {
        #expect(order(sample()) == ["Group 1", "Curves 1", "Layer 2", "Layer 1", "Background"])
    }

    @Test func topmostDropsChildrenOfSelectedGroups() {
        let doc = sample()
        let t = Ops.topmost([id("Layer 2", doc), id("Group 1", doc), id("Layer 1", doc)], in: doc)
        #expect(t.map { doc.layer($0)!.name } == ["Group 1", "Layer 1"])
    }

    @Test func newLayersGoAboveTheActiveOneOrInsideAnActiveGroup() {
        var doc = sample()
        let a = Ops.makePixelLayer(in: doc)
        #expect(a.name == "Layer 3")
        Ops.insertNew(a, active: id("Layer 1", doc), in: &doc)
        #expect(order(doc) == ["Group 1", "Curves 1", "Layer 2", "Layer 3", "Layer 1", "Background"])

        // Inside a group: above the active child.
        let adj = Ops.makeAdjustmentLayer(.curves, in: doc)
        #expect(adj.name == "Curves 2")
        #expect(adj.mask == LayerMask(Mask()))
        Ops.insertNew(adj, active: id("Layer 2", doc), in: &doc)
        #expect(doc.location(of: adj.id)?.parent == id("Group 1", doc))
        #expect(order(doc).prefix(4) == ["Group 1", "Curves 1", "Curves 2", "Layer 2"])

        // An active group takes it at its top.
        let fill = Ops.makeFillLayer(.solid(RGB(1, 0, 0)), in: doc)
        #expect(fill.name == "Color Fill 1")
        Ops.insertNew(fill, active: id("Group 1", doc), in: &doc)
        #expect(order(doc).prefix(2) == ["Group 1", "Color Fill 1"])

        // Above a Background, never below it.
        let b = Ops.makePixelLayer(in: doc)
        Ops.insertNew(b, active: id("Background", doc), in: &doc)
        #expect(doc.layers[0].isBackground && doc.layers[1].id == b.id)
    }

    @Test func duplicateMakesDeepCopiesWithNewIDs() {
        var doc = sample()
        let copies = Ops.duplicate([id("Group 1", doc)], in: &doc)
        #expect(copies.count == 1)
        let copy = doc.layer(copies[0])!
        #expect(copy.name == "Group 1 copy")
        #expect(copy.children.map(\.name) == ["Layer 2", "Curves 1"])
        let original = doc.layer(id("Group 1", doc))!
        #expect(Set(copy.children.map(\.id)).isDisjoint(with: original.children.map(\.id)))
        #expect(order(doc).first == "Group 1 copy")
        // A second copy of the same name numbers itself; a Background's copy is a normal layer.
        let again = Ops.duplicate([id("Group 1", doc)], in: &doc)
        #expect(doc.layer(again[0])!.name == "Group 1 copy 2")
        let bgCopy = Ops.duplicate([id("Background", doc)], in: &doc)
        let bc = doc.layer(bgCopy[0])!
        #expect(bc.name == "Background copy" && !bc.isBackground)
        #expect(doc.layers[0].isBackground && doc.layers[1].id == bc.id)
    }

    @Test func deleteSelectsTheLayerBelowAndNeverDeletesEverything() {
        var doc = sample()
        let next = Ops.delete([id("Layer 1", doc)], in: &doc)
        #expect(next.map { doc.layer($0)!.name } == "Background")
        #expect(!order(doc).contains("Layer 1"))
        // Deleting a group removes its contents too.
        Ops.delete([id("Group 1", doc)], in: &doc)
        #expect(order(doc) == ["Background"])
        // The last layer stays.
        #expect(!Ops.canDelete([id("Background", doc)], in: doc))
        #expect(Ops.delete([id("Background", doc)], in: &doc) == nil)
        #expect(doc.layers.count == 1)
    }

    @Test func groupWrapsSelectionAtTheTopmostPosition() {
        var doc = sample()
        // Across parents: Layer 2 (inside Group 1) and Layer 1 (top level). The topmost is Layer 2.
        let g = Ops.group([id("Layer 1", doc), id("Layer 2", doc), id("Background", doc)], in: &doc)!
        let group = doc.layer(g)!
        #expect(group.name == "Group 2")
        #expect(group.children.map(\.name) == ["Layer 1", "Layer 2"])   // bottom → top kept
        #expect(doc.location(of: g)?.parent == id("Group 1", doc))
        #expect(doc.layers.first?.isBackground == true)                  // Background never joins
        #expect(order(doc) == ["Group 1", "Curves 1", "Group 2", "Layer 2", "Layer 1", "Background"])

        let freed = Ops.ungroup([g], in: &doc)
        #expect(freed.count == 2)
        #expect(order(doc) == ["Group 1", "Curves 1", "Layer 2", "Layer 1", "Background"])
        #expect(doc.layer(g) == nil)
    }

    @Test func arrangeStaysInTheGroupAndAboveTheBackground() {
        var doc = sample()
        let l2 = id("Layer 2", doc)
        Ops.arrange([l2], .forward, in: &doc)
        #expect(order(doc) == ["Group 1", "Layer 2", "Curves 1", "Layer 1", "Background"])
        Ops.arrange([l2], .forward, in: &doc)   // already at the top of its group
        #expect(order(doc) == ["Group 1", "Layer 2", "Curves 1", "Layer 1", "Background"])

        let g = id("Group 1", doc)
        Ops.arrange([g], .back, in: &doc)
        #expect(order(doc) == ["Layer 1", "Group 1", "Layer 2", "Curves 1", "Background"])
        Ops.arrange([id("Layer 1", doc)], .backward, in: &doc)
        #expect(order(doc).suffix(2) == ["Layer 1", "Background"])
        Ops.arrange([id("Layer 1", doc)], .backward, in: &doc)
        #expect(order(doc).suffix(2) == ["Layer 1", "Background"])
        // The Background itself never moves.
        Ops.arrange([id("Background", doc)], .front, in: &doc)
        #expect(doc.layers[0].isBackground)
        Ops.arrange([id("Layer 1", doc)], .front, in: &doc)
        #expect(order(doc).first == "Layer 1")
    }

    @Test func dragMovesIntoGroupsAndRefusesCycles() {
        var doc = sample()
        let g = id("Group 1", doc), l1 = id("Layer 1", doc)
        // Into the group, at its top.
        #expect(Ops.move([l1], into: g, at: 2, in: &doc))
        #expect(order(doc) == ["Group 1", "Layer 1", "Curves 1", "Layer 2", "Background"])
        // Out again, below the Background is clamped to above it.
        #expect(Ops.move([l1], into: nil, at: 0, in: &doc))
        #expect(order(doc) == ["Group 1", "Curves 1", "Layer 2", "Layer 1", "Background"])
        // A group can't go inside itself.
        var nested = doc
        let inner = Ops.group([id("Layer 2", nested)], in: &nested)!
        #expect(!Ops.move([g], into: inner, at: 0, in: &nested))
        // Moving within the same list counts the indices before the move.
        #expect(Ops.move([id("Layer 2", doc)], into: g, at: 2, in: &doc))
        #expect(doc.layer(g)!.children.map(\.name) == ["Curves 1", "Layer 2"])
    }

    @Test func showOnlyAndRestore() {
        var doc = sample()
        let l2 = id("Layer 2", doc)
        let saved = Ops.showOnly(l2, in: &doc)
        #expect(Ops.isShowingOnly(l2, in: doc))
        #expect(doc.allLayers.filter(\.visible).map(\.name).sorted() == ["Group 1", "Layer 2"])
        Ops.restoreVisibility(saved, in: &doc)
        #expect(doc.allLayers.allSatisfy { $0.visible })
    }

    @Test func backgroundConvertsToLayerZero() {
        var doc = sample()
        Ops.convertBackground(in: &doc)
        #expect(doc.layers[0].name == "Layer 0" && !doc.layers[0].isBackground)
        // Now it can move.
        Ops.arrange([doc.layers[0].id], .front, in: &doc)
        #expect(order(doc).first == "Layer 0")
    }

    @Test func clippingTogglesAndMarksTheBase() {
        var doc = sample()
        let c = id("Curves 1", doc)
        Ops.toggleClipping([c], in: &doc)
        #expect(doc.layer(c)!.clipped)
        #expect(Ops.isClippingBase(id("Layer 2", doc), in: doc))
        Ops.toggleClipping([c], in: &doc)
        #expect(!doc.layer(c)!.clipped)
        // The bottom layer of a list can't clip; nor can a Background.
        Ops.toggleClipping([id("Background", doc)], in: &doc)
        #expect(!doc.layers[0].clipped)
    }

    @Test func mergePlanFollowsPhotoshop() {
        let doc = sample()
        // Layer 1 onto the Background.
        let p = Ops.mergePlan([id("Layer 1", doc)], in: doc)
        #expect(p?.kind == .down && p?.name == "Background")
        // Curves 1 onto Layer 2 inside the group.
        #expect(Ops.mergePlan([id("Curves 1", doc)], in: doc)?.base == id("Layer 2", doc))
        // Nothing below.
        #expect(Ops.mergePlan([id("Background", doc)], in: doc) == nil)
        #expect(Ops.mergePlan([id("Layer 2", doc)], in: doc) == nil)
        // A group merges itself; several layers merge under the top one's name.
        #expect(Ops.mergePlan([id("Group 1", doc)], in: doc)?.kind == .group)
        let s = Ops.mergePlan([id("Layer 1", doc), id("Group 1", doc)], in: doc)
        #expect(s?.kind == .selected && s?.name == "Group 1")
        // A hidden or locked layer below blocks Merge Down.
        var hidden = doc
        hidden.update(id("Background", doc)) { $0.visible = false }
        #expect(Ops.mergePlan([id("Layer 1", doc)], in: hidden) == nil)
        var locked = doc
        locked.update(id("Layer 2", doc)) { $0.locks.pixels = true }
        #expect(Ops.mergePlan([id("Curves 1", doc)], in: locked) == nil)
    }

    @Test func mergesEmbedARenderedBitmap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = DocumentPackage(directory: dir)
        let r = DocumentRenderer(package: pkg)

        var doc = sample()
        doc.update(id("Layer 1", doc)) { $0.opacity = 0.5 }
        let merged = try Ops.merge([id("Layer 1", doc)], in: &doc, renderer: r)!
        let m = doc.layer(merged)!
        #expect(m.isBackground && m.name == "Background")
        guard case .paint(let p) = m.content, let asset = p.bitmapAssetID else { Issue.record("not a bitmap layer"); return }
        #expect(FileManager.default.fileExists(atPath: pkg.assetURL(asset).path))
        #expect(order(doc) == ["Group 1", "Curves 1", "Layer 2", "Background"])

        // Merge Group keeps the group's place and name.
        var g = sample()
        let gm = try Ops.merge([id("Group 1", g)], in: &g, renderer: r)!
        #expect(order(g) == ["Group 1", "Layer 1", "Background"] && g.layers.last?.id == gm)

        // Stamp Visible adds; Merge Visible keeps hidden layers; Flatten leaves one Background.
        var s = sample()
        let stamp = try Ops.stampVisible(active: id("Layer 1", s), in: &s, renderer: r)
        #expect(order(s) == ["Group 1", "Curves 1", "Layer 2", "Layer 3", "Layer 1", "Background"])
        #expect(s.layer(stamp)?.name == "Layer 3")

        var v = sample()
        v.update(id("Layer 1", v)) { $0.visible = false }
        try Ops.mergeVisible(in: &v, renderer: r)
        #expect(v.layers.map(\.name) == ["Background", "Layer 1"])
        #expect(v.layers[0].isBackground)

        var f = sample()
        try Ops.flatten(in: &f, renderer: r)
        #expect(f.layers.count == 1 && f.layers[0].isBackground && f.layers[0].name == "Background")
    }

    @Test func setByKey() throws {
        var l = DocLayer(.group(GroupContent()), name: "G")
        try Ops.set("opacity", "50", on: &l)
        #expect(l.opacity == 0.5)
        try Ops.set("fill", "0.25", on: &l)
        #expect(l.fill == 0.25)
        try Ops.set("blend", "multiply", on: &l)
        #expect(l.blend == .multiply)
        if case .group(let g) = l.content { #expect(!g.passThrough) }
        try Ops.set("blend", "Pass Through", on: &l)
        if case .group(let g) = l.content { #expect(g.passThrough) }
        try Ops.set("blend", "Soft Light", on: &l)
        #expect(l.blend == .softLight)
        try Ops.set("visible", "false", on: &l)
        #expect(!l.visible)
        try Ops.set("name", "Sky", on: &l)
        #expect(l.name == "Sky")
        #expect(throws: DocumentLayerOps.SetError.self) { try Ops.set("size", "3", on: &l) }
        #expect(throws: DocumentLayerOps.SetError.self) { try Ops.set("blend", "glow", on: &l) }
    }
}
