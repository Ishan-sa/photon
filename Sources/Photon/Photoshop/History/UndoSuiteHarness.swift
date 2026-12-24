import AppKit
import CoreImage
import PhotonCore

// Compose audit: every command that changes a document, on every kind of layer, then Undo and
// Redo. (The operations themselves are tested in ComposeOperationTests; this checks what the app
// wraps around them: History steps, the selection, gestures left open, the shared renderer.)
//
//   --ps-undo-suite      runs every check, prints FAIL lines and a summary

extension PSHarness {
    static func undoSuite(_ a: [String], session: DocumentSession) async {
        guard a.contains("--ps-undo-suite") else { return }
        await UndoSuite(session: session).run()
    }
}

@MainActor final class UndoSuite {
    let session: DocumentSession
    private var passed = 0
    private var failures: [String] = []
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ps-undo-suite-\(UUID().uuidString)", isDirectory: true)

    init(session: DocumentSession) { self.session = session }

    private func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures.append(name); print("FAIL", name, detail()) }
    }

    func run() async {
        for format in [DocPixelFormat(space: .sRGB, bits: 8), DocPixelFormat(space: .proPhotoRGB, bits: 16)] {
            commands(format)
        }
        bursts()
        transform()
        smartObjects()
        savedWhileWorking()
        await savedElsewhere()
        try? FileManager.default.removeItem(at: folder)
        print("ps-undo-suite: \(passed) passed, \(failures.count) failed")
    }

    // MARK: The document: one of each kind of layer

    func makeDocument(_ f: DocPixelFormat) -> DocumentModel? {
        // its own temporary folder, never Photon's
        let pkg = DocumentPackage(directory: folder.appendingPathComponent("\(UUID().uuidString).photon", isDirectory: true))
        let W = 120, H = 80
        let canvas = DocCanvas(width: W, height: H, ppi: 72, colorSpace: f.space, bitDepth: f.bits)
        guard let ctx = DocumentPixels.workingContext(W, H, f) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.3, blue: 0.2, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 20, y: 15, width: 70, height: 50))
        guard let cg = ctx.makeImage(), let asset = try? pkg.addAsset(image: cg, format: f),
              let photo = try? pkg.addAsset(image: cg, format: .asGiven) else { return nil }
        var bg = DocumentLayerOps.bitmapLayer(asset: asset, name: "Background", canvas: canvas)
        bg.isBackground = true; bg.locks.position = true; bg.locks.transparency = true
        let px = DocLayer(.paint(PaintContent(width: W, height: H, transform: LayerTransform(x: 66, y: 38, scaleX: 0.8, scaleY: 0.8, rotation: 12), bitmapAssetID: asset)),
                          name: "Pixels")
        var img = DocLayer(.image(ImageContent(assetID: photo, pixelWidth: W, pixelHeight: H, transform: LayerTransform(x: 50, y: 45, scaleX: 0.6, scaleY: 0.6))), name: "Photo")
        img.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.3, height: 1))))]))
        img.styles = [LayerStyleKind.dropShadow.defaultStyle]
        var r = TextRun("Ab"); r.size = 30
        let text = DocLayer(.text(TextContent(runs: [r], transform: LayerTransform(x: 70, y: 40))), name: "Type")
        let shape = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 40, height: 24), radii: [4, 4, 4, 4]),
                                                live: .rectangle(width: 40, height: 24, radii: [4, 4, 4, 4]), transform: LayerTransform(x: 40, y: 30))), name: "Shape")
        var curves = DocLayer(.adjustment(.invert), name: "Invert"); curves.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 1, y2: 1))]))
        let fill = DocLayer(.fill(FillContent(.solid(RGB(0.1, 0.5, 0.9)))), name: "Fill")
        var group = GroupContent(children: [fill]); group.passThrough = false
        var g = DocLayer(.group(group), name: "Group"); g.opacity = 0.5
        let doc = PhotonDocument(canvas: canvas, layers: [bg, px, img, text, shape, curves, g])
        let m = DocumentModel(document: doc, package: pkg, fileURL: nil)
        m.viewScale = 1
        session.add(m)
        return m
    }

    /// The picture, in the document's numbers.
    private func picture(_ d: DocumentModel, fresh: Bool = false) -> [UInt8] {
        let r = fresh ? DocumentRenderer(package: d.package) : d.renderer
        guard let cg = r.cgImage(r.render(d.document, scale: 1), colorSpace: d.document.canvas.colorSpace), let data = cg.dataProvider?.data as Data? else { return [] }
        return [UInt8](data)
    }

    private func same(_ a: [UInt8], _ b: [UInt8], _ tolerance: Int = 2) -> Bool {
        a.count == b.count && !a.isEmpty && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
    }

    /// How far two pictures are apart, for a failure's line.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> String {
        guard a.count == b.count, !a.isEmpty else { return "\(a.count) and \(b.count) bytes" }
        let off = a.indices.filter { abs(Int(a[$0]) - Int(b[$0])) > 2 }
        let most = off.max { abs(Int(a[$0]) - Int(b[$0])) < abs(Int(a[$1]) - Int(b[$1])) } ?? 0
        return "\(off.count) of \(a.count) values differ, most at \(most): \(a[most]) shown, \(b[most]) in the document"
    }

    // MARK: Commands

    static let commands: [(String, (DocumentModel) -> Void)] = [
        ("New Layer", { $0.newPixelLayer() }), ("New Layer below", { $0.newPixelLayer(below: true) }), ("New Curves", { $0.newAdjustmentLayer(.curves) }),
        ("New Fill", { $0.newFillLayer(.solid(RGB(0.3, 0.8, 0.3))) }), ("New Group", { $0.newGroup() }), ("Duplicate", { $0.duplicateSelected() }),
        ("Delete", { $0.deleteSelected() }), ("Group", { $0.groupSelected() }), ("Ungroup", { $0.ungroupSelected() }),
        ("Bring Forward", { $0.arrangeSelected(.forward) }), ("Send to Back", { $0.arrangeSelected(.back) }), ("Clipping Mask", { if $0.canToggleClipping { $0.toggleClipping() } }),
        ("Merge", { if $0.mergePlan != nil { $0.mergeDown() } }), ("Merge Visible", { $0.mergeVisible() }), ("Stamp Visible", { $0.stampVisible() }), ("Flatten", { $0.flatten() }),
        ("Hide", { if let id = $0.activeLayerID { $0.toggleVisibility(id) } }), ("Show Only", { if let id = $0.activeLayerID { $0.showOnly(id) } }),
        ("Layer from Background", { $0.convertBackground() }), ("Rename", { if let id = $0.activeLayerID { $0.rename(id, to: "Renamed") } }),
        ("Opacity", { $0.setOpacity(0.35, fill: false) }), ("Fill Opacity", { $0.setOpacity(0.35, fill: true) }), ("Multiply", { $0.setBlend(.multiply) }),
        ("Lock All", { $0.toggleLockAll() }), ("Colour label", { $0.setColorLabel(.green) }),
        ("Reveal All mask", { $0.addMask(revealAll: true) }), ("Hide All mask", { $0.addMask(revealAll: false) }), ("Delete mask", { $0.deleteMask() }), ("Invert mask", { $0.invertMask() }),
        ("Luminance mask", { $0.addLuminanceRange() }), ("Apply mask", { if $0.activeLayer.map(DocumentMasks.canApply) == true { $0.applyMask() } }),
        ("Unlink mask", { if let l = $0.activeLayer, l.mask != nil { $0.setMaskLinked(l.id, false) } }), ("Mask off", { if let l = $0.activeLayer, l.mask != nil { $0.toggleMaskEnabled(l.id) } }),
        ("Vector mask", { $0.addVectorMask(revealAll: true) }), ("Rasterize vector mask", { if $0.activeLayer?.vectorMask != nil { $0.rasterizeVectorMask() } }),
        ("Select All", { $0.selectAll() }), ("Deselect", { $0.deselect() }), ("Inverse", { $0.inverseSelection() }), ("Move outline", { $0.moveSelection(dx: 7, dy: 3) }),
        ("Layer via Copy", { $0.layerViaCopy() }), ("Layer via Cut", { $0.layerViaCut() }), ("Clear", { $0.clearSelectedArea() }), ("Fill", { $0.fillSelection(RGB(0.9, 0.7, 0.1)) }),
        ("Fill pattern", { $0.fillSelection(pattern: PatternFill(.dots)) }), ("Stroke", { $0.strokeSelection(width: 3, color: RGB(0, 0, 1), alignment: .center) }),
        ("Mask from selection", { if $0.activeLayer?.mask == nil { $0.maskFromSelection(hide: false) } }), ("Crop to selection", { $0.cropToSelection() }),
        ("Save Selection", { $0.saveSelection(name: "S") }), ("Load layer as selection", { if let id = $0.activeLayerID { $0.loadLayerAsSelection(id, mask: false, op: .replace) } }),
        ("Rotate Canvas", { $0.rotateCanvas(quarterTurns: 1) }), ("Flip Canvas", { $0.flipCanvas(horizontal: true) }), ("Crop", { $0.crop(to: CGRect(x: 10, y: 10, width: 60, height: 50)) }),
        ("Turned crop", { $0.crop(to: CGRect(x: 20, y: 10, width: 60, height: 50), angle: 20) }), ("Canvas Size", { $0.resizeCanvas(width: 160, height: 90, anchor: .center) }),
        ("Image Size", { $0.resizeImage(width: 90, height: 60, ppi: 100) }), ("Reveal All", { $0.revealAll() }), ("Trim", { $0.trim() }),
        ("Nudge", { $0.nudge(dx: 1, dy: 0); NudgeBurst.finish($0) }), ("Align", { if $0.canAlign { $0.align(.left) } }), ("Flip", { $0.flipSelected(horizontal: true) }),
        ("Rotate 90°", { $0.rotateSelected90(clockwise: true) }), ("Free Transform", { d in
            d.beginFreeTransform()
            guard var s = d.transformState.session else { return }
            s.box = s.box.moved(by: CGPoint(x: 6, y: 5)); s.box.rotation += 20
            d.transformState.session = s; d.applyTransformBox(); d.commitTransform()
        }),
        ("Free Transform, Esc", { d in
            d.beginFreeTransform()
            guard var s = d.transformState.session else { return }
            s.box = s.box.moved(by: CGPoint(x: 6, y: 5))
            d.transformState.session = s; d.applyTransformBox(); d.cancelTransform()
        }),
        ("Transform Selection", { d in
            guard d.selection != nil else { return }
            d.beginTransformSelection()
            guard var s = d.transformState.session else { return }
            s.box = s.box.moved(by: CGPoint(x: 6, y: 5))
            d.transformState.session = s; d.applyTransformBox(); d.commitTransform()
        }),
        ("Clear styles", { $0.clearLayerStyle() }), ("Global Light", { $0.setGlobalLight(angle: 33, altitude: 44) }), ("Create Layers", { if $0.activeLayer?.styles.isEmpty == false { $0.createLayersFromStyles() } }),
        ("Smart filter", { if $0.activeLayer?.canHaveSmartFilters == true { $0.addSmartFilter(SmartFilter(.gaussianBlur, ["radius": 3])) } }),
        ("Convert to Smart Object", { $0.convertToSmartObject() }), ("Convert to Profile", { $0.convertToProfile(.displayP3) }), ("Assign Profile", { $0.assignProfile(.adobeRGB) }),
        ("16 bits", { $0.setBitDepth(16) }), ("8 bits", { $0.setBitDepth(8) }), ("Rasterize", { if $0.canRasterize(.layer) { $0.rasterize(.layer) } }),
        ("Rasterize All", { if $0.canRasterize(.allLayers) { $0.rasterize(.allLayers) } }), ("Rasterize Type", { $0.rasterizeTypeLayer() }), ("Type to Shape", { $0.convertTypeToShape() }),
        ("Work path from type", { $0.createWorkPathFromType() }), ("Work path from selection", { if $0.selection != nil { $0.workPathFromSelection() } }),
        ("Artboard from Layers", { $0.artboardFromLayers(name: "AB", size: nil) }), ("New Artboard", { $0.newArtboard(name: "AB", size: CGSize(width: 50, height: 60)) }),
        ("Pattern fill layer", { _ = $0.newPatternFillLayer(PatternFill(.checker)) }), ("Invert", { $0.addClippedAdjustment(.invert, kind: .invert) }),
        ("Link", { d in d.select(d.document.layers.suffix(3).map(\.id)); d.linkLayers() }),
        ("Move selected pixels", { d in
            guard let b = d.selectionBounds else { return }
            let p = CGPoint(x: b.midX, y: b.midY)
            SelectedPixels.quiet = true
            if SelectedPixels.shared.begin(p, duplicate: false, doc: d) {
                SelectedPixels.shared.drag(to: CGPoint(x: p.x + 12, y: p.y + 6), shift: false, doc: d)
                SelectedPixels.shared.end(doc: d)
            }
        }),
    ]

    private func commands(_ f: DocPixelFormat) {
        guard let d = makeDocument(f) else { check("document", false); return }
        let saved = (session.alert, NSApp.isActive)
        let original = d.document
        let box = DocumentSelection.rect(CGRect(x: 30, y: 20, width: 40, height: 30), canvas: original.size)
        guard let raster = try? DocumentSelection.frozenSelection(DocumentSelection.image(box, width: 120, height: 80, rasters: nil), into: d.package) else { return }
        let before = picture(d)
        for layer in original.layers + [original.layers.last!.children[0]] {
            // the second time round (16 bits, ProPhoto) with one selection, to keep this under two minutes
            let selections: [(String, Mask?)] = [("no selection", nil), ("a selection", box), ("a frozen selection", raster)]
            for (kind, sel) in f.bits == 16 ? [selections[2]] : selections {
                for (name, run) in Self.commands {
                    d.selection = sel
                    d.select([layer.id])
                    let what = "\(f.space)/\(f.bits) \(layer.name), \(kind) ▸ \(name)"
                    let steps = d.undoStack.count
                    run(d)
                    let after = d.document, afterSel = d.selection
                    let made = d.undoStack.count - steps
                    let changed = after != original || afterSel != sel
                    check(what + ": one step", made == (changed ? 1 : 0) || (!changed && made == 0), "\(made) steps, changed: \(changed)")
                    check(what + ": no gesture left open", !d.isInGesture)
                    if !changed { continue }
                    let shown = picture(d)
                    let fresh = picture(d, fresh: true)
                    check(what + ": what's shown is the document", same(shown, fresh), difference(shown, fresh))
                    d.undo()
                    check(what + ": undo gives the document back", d.document == original)
                    check(what + ": undo gives the selection back", d.selection == sel)
                    check(what + ": undo gives the picture back", same(picture(d), before))
                    d.redo()
                    check(what + ": redo", d.document == after && d.selection == afterSel)
                    check(what + ": redo's picture", same(picture(d), shown))
                    d.undo()
                    if d.document != original || d.selection != sel { d.reload(original); d.selection = sel }
                }
            }
        }
        session.alert = saved.0
        session.remove(d)
    }

    // MARK: Undo straight after a burst or a transform

    /// An arrow nudge (or a Properties colour) then ⌘Z at once, before the burst closed itself.
    private func bursts() {
        guard let d = makeDocument(DocPixelFormat(space: .sRGB, bits: 8)) else { return }
        d.select([d.document.layers[1].id])
        let start = d.document
        d.setOpacity(0.5, fill: false)
        let half = d.document
        d.nudge(dx: 5, dy: 0)
        let nudged = d.document
        check("⌘Z right after a nudge takes the nudge back", { d.undo(); return d.document == half }())
        check("then redo brings it", { d.redo(); return d.document == nudged }())
        d.undo()
        d.undo()
        check("and one more undo the step before", d.document == start)
        d.redo(); d.redo()
        NudgeBurst.finish(d)
        check("the burst's own end changes nothing", d.document == nudged && !d.canRedo)
        d.coalescedChange("Color") { $0.layers[0].name = "x" }
        d.undo()
        check("⌘Z right after a coalesced change", d.document == nudged)
        d.nudge(dx: 1, dy: 0)
        let before = d.document
        d.newPixelLayer()
        d.undo()
        check("a command right after a nudge is its own step", d.document == before && d.undoLabel == "Nudge", d.undoLabel ?? "")
        d.nudge(dx: 1, dy: 0)
        d.goToHistory(0)
        check("a History click right after a nudge", d.document == start)
        session.remove(d)
    }

    /// ⌘Z with Free Transform's box up: the transform goes, History stays.
    private func transform() {
        guard let d = makeDocument(DocPixelFormat(space: .sRGB, bits: 8)) else { return }
        d.select([d.document.layers[1].id])
        d.setOpacity(0.5, fill: false)
        let half = d.document, steps = d.undoStack.count
        d.beginFreeTransform()
        if var s = d.transformState.session { s.box = s.box.moved(by: CGPoint(x: 9, y: 9)); d.transformState.session = s; d.applyTransformBox() }
        d.undo()
        if d.transformState.isActive { d.commitTransform() }
        check("⌘Z during Free Transform takes the transform back", d.document == half && d.undoStack.count == steps, "steps \(d.undoStack.count) of \(steps)")
        session.remove(d)
    }

    // MARK: Smart objects

    /// Undoing past an edit of a smart object's contents keeps the steps that can be redone.
    private func smartObjects() {
        guard let d = makeDocument(DocPixelFormat(space: .sRGB, bits: 8)) else { return }
        d.select([d.document.layers[1].id])
        d.convertToSmartObject()
        guard let (l, i) = d.smartObject else { check("smart object", false); return }
        let inner = DocumentPackage(directory: LinkedAssets.url(i, package: d.package))
        do {
            var c = try inner.read()
            c.layers[0].visible = false
            Thread.sleep(forTimeInterval: 0.02)
            try inner.write(c)
        } catch { check("smart object's contents", false, "\(error)"); return }
        LinkedWatch.shared.check()
        check("edited contents update the document", d.undoLabel == "Update Modified Content")
        d.setOpacity(0.5, fill: false)
        d.undo(); d.undo()
        let redo = d.redoLabel
        LinkedWatch.shared.check()
        check("the watch leaves Redo alone after an undo", d.canRedo && d.redoLabel == redo && d.redoLabel != nil, d.redoLabel ?? "nothing to redo")
        d.redo(); d.redo()
        check("and redo still gets there", d.document.layer(l.id)?.opacity == 0.5)
        session.remove(d)
    }

    /// Save As keeps what History, the selection and a floating selection still need.
    private func savedWhileWorking() {
        // the same two drags without a Save As between them say what the picture should be
        guard let plain = twoDrags(saveAs: nil), let saved = twoDrags(saveAs: folder.appendingPathComponent("Working.photon")) else {
            check("Save As with a selection floating", false); return
        }
        check("the pixels move on after Save As", same(plain, saved))
    }

    /// Drags a selection's pixels 10 px, saves as `target`, drags them 5 more; the picture then,
    /// drawn from the files on disk.
    private func twoDrags(saveAs target: URL?) -> [UInt8]? {
        guard let d = makeDocument(DocPixelFormat(space: .sRGB, bits: 8)) else { return nil }
        defer { session.remove(d) }
        d.select([d.document.layers[1].id])
        let box = DocumentSelection.rect(CGRect(x: 45, y: 25, width: 30, height: 20), canvas: d.document.size)
        guard let sel = try? DocumentSelection.frozenSelection(DocumentSelection.image(box, width: 120, height: 80, rasters: nil), into: d.package) else { return nil }
        d.setSelection(sel)
        var at = CGPoint(x: 60, y: 35)
        func drag(_ dx: Double) -> Bool {
            guard SelectedPixels.shared.begin(at, duplicate: false, doc: d) else { return false }
            at.x += dx
            SelectedPixels.shared.drag(to: at, shift: false, doc: d)
            SelectedPixels.shared.end(doc: d)
            return true
        }
        let start = picture(d)
        guard drag(10) else { return nil }
        let one = picture(d)
        check("the first drag changes the picture", !same(start, one))
        if let target {
            check("Save As with a selection floating", session.saveAs(d, to: target))
            func kept(_ m: Mask?) -> Bool {
                m.map { DocumentSelection.rasterIDs($0).allSatisfy { FileManager.default.fileExists(atPath: d.package.maskURL(MaskRasterPlacement.file($0)).path) } } ?? true
            }
            check("the selection's own mask is in the new document", kept(d.selection) && d.undoStack.allSatisfy { kept($0.selection) })
        }
        guard drag(5) else { return nil }
        let two = picture(d, fresh: true)
        check("the second drag changes the picture", !same(one, two))
        d.undo()
        check("undo after the second drag", same(picture(d, fresh: true), one))
        return two
    }

    /// Save As with a smart object's contents open in a tab: that tab saves into the new document.
    private func savedElsewhere() async {
        guard let d = makeDocument(DocPixelFormat(space: .sRGB, bits: 8)) else { return }
        d.select([d.document.layers[1].id])
        d.convertToSmartObject()
        let before = picture(d)
        guard let (l, _) = d.smartObject else { return }
        d.editContents(l.id)
        guard let tab = session.active, tab !== d else { check("Edit Contents opens a tab", false); return }
        let target = folder.appendingPathComponent("Moved.photon")
        check("Save As", session.saveAs(d, to: target))
        check("the contents' tab moved along", tab.package.directory.standardizedFileURL.path.hasPrefix(target.standardizedFileURL.path), tab.package.directory.path)
        tab.change(label: "Hide") { $0.layers[0].visible = false }
        Thread.sleep(forTimeInterval: 0.02)
        check("the contents save", session.save(tab))
        LinkedWatch.shared.check()
        check("and show in the document", !same(picture(d), before))
        PackagePreviews.shared.waitForPending()
        session.remove(tab); session.remove(d)
    }
}
