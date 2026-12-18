import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's smaller Layers-panel gestures (DocumentLayerOps+Panel.swift).
struct LayersPanelGestureTests {
    typealias Ops = DocumentLayerOps

    /// Top → bottom: Group 1 [Inner [Layer 3], Curves 1, Layer 2], Layer 1, Background.
    func sample() -> PhotonDocument {
        let canvas = DocCanvas(width: 400, height: 300)
        var doc = PhotonDocument(canvas: canvas)
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        func paint(_ n: String) -> DocLayer { DocLayer(.paint(PaintContent(width: 400, height: 300, transform: .centred(in: canvas))), name: n) }
        var ig = GroupContent(children: [paint("Layer 3")])
        ig.collapsed = true
        let inner = DocLayer(.group(ig), name: "Inner")
        doc.layers = [
            bg,
            paint("Layer 1"),
            DocLayer(.group(GroupContent(children: [paint("Layer 2"), DocLayer(.adjustment(.invert), name: "Curves 1"), inner])), name: "Group 1"),
        ]
        return doc
    }

    func id(_ name: String, _ doc: PhotonDocument) -> UUID { doc.allLayers.first { $0.name == name }!.id }
    func order(_ doc: PhotonDocument) -> [String] { Ops.displayOrder(doc).map { doc.layer($0)!.name } }
    func collapsed(_ name: String, _ doc: PhotonDocument) -> Bool {
        if case .group(let g) = doc.layer(id(name, doc))!.content { return g.collapsed }
        return false
    }

    // MARK: ⌘-click New Layer

    @Test func newLayerBelowGoesUnderTheActiveLayer() {
        var doc = sample()
        let l = Ops.makePixelLayer(in: doc)
        Ops.insertNewBelow(l, active: id("Layer 1", doc), in: &doc)
        #expect(Array(order(doc).suffix(3)) == ["Layer 1", l.name, "Background"])
        #expect(doc.location(of: l.id)?.parent == nil)
    }

    @Test func newLayerBelowAGroupGoesOutsideIt() {
        var doc = sample()
        let l = Ops.makePixelLayer(in: doc)
        Ops.insertNewBelow(l, active: id("Group 1", doc), in: &doc)
        #expect(doc.location(of: l.id)?.parent == nil)
        #expect(Array(order(doc).suffix(3)) == [l.name, "Layer 1", "Background"])
    }

    @Test func newLayerBelowInsideAGroupStaysInIt() {
        var doc = sample()
        let l = Ops.makePixelLayer(in: doc)
        Ops.insertNewBelow(l, active: id("Layer 2", doc), in: &doc)
        #expect(doc.location(of: l.id)?.parent == id("Group 1", doc) && doc.location(of: l.id)?.index == 0)
    }

    @Test func newLayerBelowTheBackgroundGoesAboveIt() {
        var doc = sample()
        let l = Ops.makePixelLayer(in: doc)
        Ops.insertNewBelow(l, active: id("Background", doc), in: &doc)
        #expect(Array(order(doc).suffix(3)) == ["Layer 1", l.name, "Background"])
    }

    @Test func newLayerBelowAClippedLayerJoinsItsClippingSet() {
        var doc = sample()
        doc.update(id("Curves 1", doc)) { $0.clipped = true }
        let l = Ops.makePixelLayer(in: doc)
        Ops.insertNewBelow(l, active: id("Curves 1", doc), in: &doc)
        #expect(doc.layer(l.id)?.clipped == true)
        #expect(doc.layer(id("Curves 1", doc))?.clipped == true)
        // under the clipping base it stays unclipped
        var d2 = sample()
        d2.update(id("Curves 1", d2)) { $0.clipped = true }
        let m = Ops.makePixelLayer(in: d2)
        Ops.insertNewBelow(m, active: id("Layer 2", d2), in: &d2)
        #expect(d2.layer(m.id)?.clipped == false)
    }

    // MARK: ⌥-drag a row

    @Test func altDragDuplicatesToTheDropPlace() {
        var doc = sample()
        let made = Ops.duplicate([id("Layer 1", doc)], into: id("Group 1", doc), at: 0, in: &doc)
        #expect(made.count == 1)
        #expect(doc.layer(made[0])?.name == "Layer 1 copy")
        #expect(doc.location(of: made[0])?.parent == id("Group 1", doc) && doc.location(of: made[0])?.index == 0)
        #expect(doc.layer(id("Layer 1", doc)) != nil)                    // the original stays
        #expect(doc.location(of: id("Layer 1", doc))?.parent == nil)
    }

    @Test func altDragKeepsStackingOrderAndCopiesGroupsWhole() {
        var doc = sample()
        let made = Ops.duplicate([id("Layer 1", doc), id("Group 1", doc)], into: nil, at: 3, in: &doc)
        #expect(made.map { doc.layer($0)!.name } == ["Layer 1 copy", "Group 1 copy"])
        #expect(doc.layers.map(\.name) == ["Background", "Layer 1", "Group 1", "Layer 1 copy", "Group 1 copy"])
        #expect(doc.layer(made[1])?.children.count == 3)
        #expect(Set(doc.allLayers.map(\.id)).count == doc.allLayers.count)   // fresh ids throughout
    }

    @Test func altDragNeverLandsUnderTheBackgroundAndCopiesItAsALayer() {
        var doc = sample()
        let made = Ops.duplicate([id("Background", doc)], into: nil, at: 0, in: &doc)
        #expect(doc.layers.first?.name == "Background")
        #expect(doc.layers[1].id == made.first)
        #expect(doc.layer(made[0])?.isBackground == false)
        #expect(doc.layer(made[0])?.name == "Background copy")
    }

    @Test func altDragRefusesAGroupIntoItself() {
        var doc = sample()
        let before = doc
        #expect(Ops.duplicate([id("Group 1", doc)], into: id("Inner", doc), at: 0, in: &doc).isEmpty)
        #expect(doc == before)
    }

    @Test func altDragIntoAClippingSetIsClipped() {
        var doc = sample()
        doc.update(id("Curves 1", doc)) { $0.clipped = true }
        // between Layer 2 (base) and Curves 1 (clipped): index 1 in Group 1
        let made = Ops.duplicate([id("Layer 1", doc)], into: id("Group 1", doc), at: 1, in: &doc)
        #expect(doc.layer(made[0])?.clipped == true)
    }

    // MARK: Triangles

    @Test func optionClickFoldsNestedGroupsToo() {
        var doc = sample()
        #expect(Ops.setCollapsed(id("Group 1", doc), false, nested: true, in: &doc))
        #expect(!collapsed("Group 1", doc) && !collapsed("Inner", doc))
        #expect(Ops.setCollapsed(id("Group 1", doc), true, nested: true, in: &doc))
        #expect(collapsed("Group 1", doc) && collapsed("Inner", doc))
        // plain: only the group itself
        Ops.setCollapsed(id("Group 1", doc), false, nested: false, in: &doc)
        #expect(!collapsed("Group 1", doc) && collapsed("Inner", doc))
        #expect(!Ops.setCollapsed(id("Layer 1", doc), true, nested: true, in: &doc))
    }

    @Test func commandClickFoldsEveryGroup() {
        var doc = sample()
        Ops.setAllCollapsed(true, in: &doc)
        #expect(collapsed("Group 1", doc) && collapsed("Inner", doc))
        Ops.setAllCollapsed(false, in: &doc)
        #expect(!collapsed("Group 1", doc) && !collapsed("Inner", doc))
    }

    // MARK: Eye stroke

    @Test func eyeStrokeGivesEveryPassedRowTheFirstState() {
        let rows = (0..<6).map { _ in UUID() }
        var s = LayerEyeStroke(rows: rows, at: 1, wasVisible: true)!
        #expect(s.visible == false)
        #expect(s.passed == [rows[1]])
        #expect(s.move(to: 1, rows: rows).isEmpty)
        #expect(s.move(to: 4, rows: rows) == [rows[2], rows[3], rows[4]])   // a fast drag skips none
        #expect(s.move(to: 0, rows: rows) == [rows[0]])                     // back up: only new rows
        #expect(s.move(to: 9, rows: rows).isEmpty)
        #expect(s.passed == [rows[1], rows[2], rows[3], rows[4], rows[0]])
        #expect(LayerEyeStroke(rows: rows, at: 7, wasVisible: true) == nil)
        #expect(LayerEyeStroke(rows: rows, at: 0, wasVisible: false)?.visible == true)
    }

    @Test func setVisibleReportsWhatChanged() {
        var doc = sample()
        doc.update(id("Layer 1", doc)) { $0.visible = false }
        let changed = Ops.setVisible([id("Layer 1", doc), id("Layer 2", doc)], false, in: &doc)
        #expect(changed == [id("Layer 2", doc)])
        #expect(doc.layer(id("Layer 1", doc))?.visible == false && doc.layer(id("Layer 2", doc))?.visible == false)
    }

    // MARK: Trash question

    @Test func trashAsksAsPhotoshopDoes() {
        let doc = sample()
        let l1 = id("Layer 1", doc), g = id("Group 1", doc), l2 = id("Layer 2", doc)
        #expect(LayerDeletePrompt.forTrash([l1], in: doc, option: false, suppressed: false) == .layer("Layer 1"))
        #expect(LayerDeletePrompt.forTrash([l1], in: doc, option: false, suppressed: false)?.message == "Delete the layer “Layer 1”?")
        #expect(LayerDeletePrompt.forTrash([l1], in: doc, option: true, suppressed: false) == nil)       // ⌥: no question
        #expect(LayerDeletePrompt.forTrash([l1], in: doc, option: false, suppressed: true) == nil)       // Don't show again
        #expect(LayerDeletePrompt.forTrash([l1, l2], in: doc, option: false, suppressed: false) == .layers)
        #expect(LayerDeletePrompt.forTrash([g, l2], in: doc, option: false, suppressed: false) == .group("Group 1"))
        #expect(LayerDeletePrompt.forTrash([g], in: doc, option: false, suppressed: true) == .group("Group 1"))
        #expect(LayerDeletePrompt.group("G").canSuppress == false && LayerDeletePrompt.layers.canSuppress)
        // nothing deletable: no question (the button beeps)
        var one = PhotonDocument(canvas: DocCanvas(width: 10, height: 10))
        one.layers = [DocLayer(.fill(FillContent(.solid(.white))), name: "Only")]
        #expect(LayerDeletePrompt.forTrash([one.layers[0].id], in: one, option: false, suppressed: false) == nil)
    }
}
