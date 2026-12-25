import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The canvas context menus: Photoshop's items, order, separators and keys for each tool and state.
struct CanvasMenuModelTests {
    private func titles(_ m: CanvasMenu) -> [String] { m.items.map { $0.isSeparator ? "—" : $0.title } }
    private func item(_ m: CanvasMenu, _ id: String) -> CanvasMenuItem? { m.items.first { $0.id == id } }

    @Test func freeTransformMenu() {
        var s = CanvasMenuState(tool: .painting)
        s.transforming = true
        s.canWarp = true
        let m = CanvasMenuModel.menu(s)
        #expect(titles(m) == ["Free Transform", "Scale", "Rotate", "Skew", "Distort", "Perspective", "Warp",
                              "Split Warp Horizontally", "Split Warp Vertically", "Split Warp Crosswise", "Remove Warp Split", "—",
                              "Content-Aware Scale", "Puppet Warp", "Perspective Warp", "—",
                              "Rotate 180°", "Rotate 90° Clockwise", "Rotate 90° Counter Clockwise", "—",
                              "Flip Horizontal", "Flip Vertical"])
        #expect(m.items.filter { !$0.isSeparator && !["edit.contentAwareScale", "edit.puppetWarp", "edit.perspectiveWarp", "transform.removeWarpSplit"].contains($0.id) }.allSatisfy { $0.enabled })
        // Remove Warp Split needs Warp mode and a split line under the pointer; Puppet Warp and Perspective Warp a layer they work on
        #expect(item(m, "transform.removeWarpSplit")?.enabled == false && item(m, "edit.puppetWarp")?.enabled == false && item(m, "edit.perspectiveWarp")?.enabled == false)
        s.warping = true; s.overWarpSplit = true; s.canPuppetWarp = true; s.canPerspectiveWarp = true
        #expect(item(CanvasMenuModel.menu(s), "transform.removeWarpSplit")?.enabled == true)
        #expect(item(CanvasMenuModel.menu(s), "edit.puppetWarp")?.enabled == true && item(CanvasMenuModel.menu(s), "edit.perspectiveWarp")?.enabled == true)
        s.warping = false; s.overWarpSplit = false
        #expect(item(m, "transform.free")?.shortcut?.symbol == "⌘T")
        #expect(item(m, "edit.contentAwareScale")?.shortcut?.symbol == "⌥⇧⌘C")
        // several layers: no Warp (Photoshop warps one layer)
        s.canWarp = false
        #expect(item(CanvasMenuModel.menu(s), "transform.warp")?.enabled == false)
    }

    @Test func moveToolPicksLayersOrTransforms() {
        var s = CanvasMenuState(tool: .move)
        s.layersUnderPointer = [.init(id: "a", name: "Photo"), .init(id: "b", name: "Background")]
        let picker = CanvasMenuModel.menu(s)
        #expect(titles(picker) == ["Photo", "Background"])
        #expect(picker.items.map(\.id) == ["pick.a", "pick.b"])
        // Show Transform Controls, inside the box: the Free Transform menu
        s.insideTransformControls = true
        s.canTransform = true
        #expect(titles(CanvasMenuModel.menu(s)).first == "Free Transform")
        // nothing under the pointer, outside the box: no menu
        var empty = CanvasMenuState(tool: .move)
        empty.canTransform = true
        #expect(CanvasMenuModel.menu(empty) == .none)
    }

    @Test func selectionToolMenus() {
        var s = CanvasMenuState(tool: .selection)
        s.hasSelection = true
        s.hasLayer = true
        s.canTransform = true
        let m = CanvasMenuModel.menu(s)
        #expect(titles(m) == ["Deselect", "Select Inverse", "Feather…", "Select and Mask…", "Save Selection…", "Make Work Path", "—",
                              "Layer via Copy", "Layer via Cut", "New Layer…", "—", "Free Transform", "Transform Selection", "—", "Fill…", "Stroke…", "—",
                              "Last Filter", "Fade…", "—", "Content-Aware Fill…"])
        let keys = Dictionary(uniqueKeysWithValues: m.items.filter { $0.shortcut != nil }.map { ($0.title, $0.shortcut!.symbol) })
        #expect(keys["Deselect"] == "⌘D" && keys["Select Inverse"] == "⇧⌘I" && keys["Feather…"] == "⇧F6")
        #expect(keys["Select and Mask…"] == "⌥⌘R" && keys["Layer via Copy"] == "⌘J" && keys["Layer via Cut"] == "⇧⌘J")
        #expect(keys["New Layer…"] == "⇧⌘N" && keys["Free Transform"] == "⌘T" && keys["Fill…"] == "⇧F5" && keys["Last Filter"] == "⌃⌘F")
        // greyed, not hidden
        #expect(item(m, "filter.last")?.enabled == false && item(m, "selection.contentAwareFill")?.enabled == false)

        var none = CanvasMenuState(tool: .selection)
        none.hasLayer = true
        let n = CanvasMenuModel.menu(none)
        #expect(titles(n) == ["Select All", "Reselect", "—", "Color Range…", "Load Selection…", "—", "New Layer…", "—", "Fill…", "—", "Last Filter", "Fade…"])
        #expect(item(n, "edit.fade")?.enabled == false && item(m, "select.transformSelection")?.enabled == true)
        #expect(item(n, "select.reselect")?.enabled == false && item(n, "select.all")?.shortcut?.symbol == "⌘A")
    }

    @Test func paintingToolsShowTheBrushPicker() {
        #expect(CanvasMenuModel.menu(CanvasMenuState(tool: .painting)) == .brushPicker)
    }

    @Test func typeMenu() {
        var s = CanvasMenuState(tool: .type)
        #expect(CanvasMenuModel.menu(s) == .none)              // no text layer
        s.type = .init(fauxBold: true, vertical: false, antiAlias: .crisp, isParagraph: false)
        let m = CanvasMenuModel.menu(s)
        #expect(titles(m) == ["Faux Bold", "Faux Italic", "—", "Rasterize Type", "Create Work Path", "Convert to Shape", "—",
                              "Horizontal", "Vertical", "—", "None", "Sharp", "Crisp", "Strong", "Smooth", "—",
                              "Convert to Paragraph Text", "—", "Warp Text…"])
        #expect(item(m, "type.fauxBold")?.checked == true && item(m, "type.fauxItalic")?.checked == false)
        #expect(item(m, "type.aa.crisp")?.checked == true && item(m, "type.horizontal")?.checked == true)
        #expect(item(m, "type.fauxBold")?.shortcut?.symbol == "⇧⌘B")
        s.type?.isParagraph = true
        #expect(item(CanvasMenuModel.menu(s), "type.toggleParagraph")?.title == "Convert to Point Text")
    }

    @Test func pathMenus() {
        var s = CanvasMenuState(tool: .pen)
        #expect(CanvasMenuModel.menu(s) == .none)              // no path yet
        s.path = .init(hasPath: true, overAnchor: true)
        let m = CanvasMenuModel.menu(s)
        #expect(titles(m) == ["Delete Anchor Point", "—", "Delete Path", "—", "Make Selection", "Fill Path", "Stroke Path", "—",
                              "Create Vector Mask", "—", "Free Transform Path"])
        #expect(item(m, "path.freeTransform")?.enabled == false)
        s.path = .init(hasPath: true, overSegment: true, isShape: true)
        #expect(titles(CanvasMenuModel.menu(s)).first == "Add Anchor Point")
        #expect(item(CanvasMenuModel.menu(s), "path.freeTransform")?.enabled == true)
        s.tool = .pathSelection
        s.path = .init(hasPath: true)
        #expect(titles(CanvasMenuModel.menu(s)).first == "Delete Path")
    }

    @Test func perspectiveCropMenu() {
        var s = CanvasMenuState(tool: .perspectiveCrop)
        #expect(titles(CanvasMenuModel.menu(s)) == ["Crop", "Cancel", "—", "Show Grid"])
        #expect(item(CanvasMenuModel.menu(s), "crop.perspective.commit")?.enabled == false && item(CanvasMenuModel.menu(s), "crop.perspective.cancel")?.enabled == false)
        s.cropActive = true
        #expect(item(CanvasMenuModel.menu(s), "crop.perspective.commit")?.enabled == false && item(CanvasMenuModel.menu(s), "crop.perspective.cancel")?.enabled == true)
        s.canCommitCrop = true; s.cropGrid = false
        #expect(item(CanvasMenuModel.menu(s), "crop.perspective.commit")?.enabled == true && item(CanvasMenuModel.menu(s), "crop.perspective.grid")?.checked == false)
    }

    @Test func cropMenuAndRatios() {
        var s = CanvasMenuState(tool: .crop)
        let m = CanvasMenuModel.menu(s)
        #expect(titles(m) == ["Original Ratio", "1 : 1 (Square)", "4 : 5 (8 : 10)", "5 : 7", "2 : 3 (4 : 6)", "16 : 9", "—", "Reset"])
        #expect(item(m, "crop.reset")?.enabled == false)
        s.cropActive = true
        #expect(item(CanvasMenuModel.menu(s), "crop.reset")?.enabled == true)
        // the largest box of the ratio, centred, in the box's orientation
        let r = CanvasMenuModel.fit(ratio: 1, in: CGRect(x: 0, y: 0, width: 400, height: 200))
        #expect(r == CGRect(x: 100, y: 0, width: 200, height: 200))
        let p = CanvasMenuModel.fit(ratio: 2.0 / 3, in: CGRect(x: 0, y: 0, width: 300, height: 600))
        #expect(abs(p.width / p.height - 2.0 / 3) < 1e-9 && p.width == 300 && abs(p.midY - 300) < 1e-9)
        let l = CanvasMenuModel.fit(ratio: 2.0 / 3, in: CGRect(x: 0, y: 0, width: 600, height: 300))
        #expect(abs(l.width / l.height - 1.5) < 1e-9 && l.height == 300)
    }

    @Test func zoomAndHandMenus() {
        #expect(titles(CanvasMenuModel.menu(CanvasMenuState(tool: .zoom))) == ["Zoom In", "Zoom Out", "—", "Fit on Screen", "100%", "200%"])
        #expect(titles(CanvasMenuModel.menu(CanvasMenuState(tool: .hand))) == ["Fit on Screen", "100%", "200%"])
        #expect(CanvasMenuModel.menu(CanvasMenuState(tool: .other)) == .none)
        var noDoc = CanvasMenuState(tool: .selection)
        noDoc.hasDocument = false
        #expect(CanvasMenuModel.menu(noDoc) == .none)
    }

    @Test func hitTestAllListsLayersTopFirst() {
        func image(_ name: String, x: Double, y: Double) -> DocLayer {
            var l = DocLayer(.image(ImageContent(assetID: name + ".jpg", pixelWidth: 100, pixelHeight: 100, transform: LayerTransform(x: x, y: y))))
            l.name = name
            return l
        }
        let low = image("Low", x: 100, y: 100), high = image("High", x: 150, y: 150)
        var hidden = image("Hidden", x: 120, y: 120)
        hidden.visible = false
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 300), layers: [low, high, hidden])
        #expect(doc.hitTestAll(CGPoint(x: 130, y: 130)) == [high.id, low.id])   // top first, the hidden one left out
        #expect(doc.hitTestAll(CGPoint(x: 70, y: 70)) == [low.id])
        #expect(doc.hitTestAll(CGPoint(x: 390, y: 290)).isEmpty)
        #expect(doc.hitTestAll(CGPoint(x: 130, y: 130)).first == doc.hitTest(CGPoint(x: 130, y: 130)))
    }
}
