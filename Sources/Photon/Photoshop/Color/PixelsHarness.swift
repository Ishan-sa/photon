import AppKit
import PhotonCore

// Owner: pixels & colour agent. Harness checks for Convert/Assign Profile, moving selected pixels,
// Transform Selection and Fade, on documents made here (no files needed).
//
//   --ps-pixels-suite      runs every check, prints PASS/FAIL lines and a summary
//   --ps-pixels-dialog convert|assign|settings|fade:out.png
//   --ps-pixels-png out    with the suite: writes the last test document's composite

extension PSHarness {
    static func pixels(_ a: [String], session: DocumentSession) async {
        // --ps-pixels-dialog convert|assign|fade:out.png  opens the dialog on a test document and snapshots it
        if let v = value(a, "--ps-pixels-dialog") {
            let parts = v.split(separator: ":", maxSplits: 1).map(String.init)
            let suite = PixelsSuite(session: session)
            if let d = suite.makeDocument() {
                switch parts[0] {
                case "convert": ProfileDialogs.presentConvert(d)
                case "assign": ProfileDialogs.presentAssign(d)
                case "settings": ColorSettingsDialog.present()
                default:
                    d.fillSelection(RGB(0, 0, 0))
                    FadeCommand.present(d)
                }
                try? await Task.sleep(for: .milliseconds(700))
                if parts.count > 1, let w = NSApp.windows.first(where: { $0.isSheet && $0.isVisible }) ?? NSApp.windows.first(where: { $0.isSheet }),
                   let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts[1]))
                }
                print("ps-pixels-dialog:", parts[0], "open:", PSDialog.isOpen)
                ProfileDialogs.closeCurrent?()
                FadeCommand.cancelCurrent?()
                ColorSettingsDialog.finish?(false, .photoshop)
            }
        }
        guard a.contains("--ps-pixels-suite") else { return }
        let suite = PixelsSuite(session: session)
        await suite.run()
        if let out = value(a, "--ps-pixels-png"), let d = session.active { suite.writePNG(d, to: URL(fileURLWithPath: out)) }
    }
}

@MainActor final class PixelsSuite {
    let session: DocumentSession
    private var passed = 0, failed = 0

    init(session: DocumentSession) { self.session = session }

    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", name) } else { failed += 1; print("FAIL", name, detail()) }
    }

    func run() async {
        profiles()
        await colorSettings()
        await movePixels()
        await transformSelection()
        await fade()
        bitDepth()
        pixelBrushes()
        print("ps-pixels-suite: \(passed) passed, \(failed) failed")
    }

    /// Edit ▸ Color Settings: previewed, cancelled and kept, on a black layer at half strength over white.
    private func colorSettings() async {
        guard let d = makeDocument() else { return check("color settings: a document", false) }
        d.change(label: "Half") { doc in
            var l = DocLayer(.fill(FillContent(.solid(.black))), name: "Half"); l.opacity = 0.5
            doc.layers.append(l)
        }
        let doc = d.document, steps = d.undoLabel, light = ColorBlending(blendsRGB: true)
        check("color settings: Photoshop's defaults mix the numbers", near(pixel(d, 150, 80), (128, 128, 128, 255), 1), "\(pixel(d, 150, 80))")
        await PSHarness.press("shift+cmd+k")
        try? await Task.sleep(for: .milliseconds(600))
        check("color settings: ⇧⌘K opens the dialog", PSDialog.isOpen && ColorSettingsDialog.finish != nil)
        let before = d.revision
        ColorBlending.preview(light); ColorSettingsDialog.redraw()
        check("color settings: Preview shows it", near(pixel(d, 150, 80), (188, 188, 188, 255), 1) && d.revision != before, "\(pixel(d, 150, 80))")
        ColorSettingsDialog.finish?(false, light)
        check("color settings: Cancel goes back", near(pixel(d, 150, 80), (128, 128, 128, 255), 1) && ColorBlending.current == .photoshop, "\(pixel(d, 150, 80))")
        try? await Task.sleep(for: .milliseconds(400))
        ColorSettingsDialog.present()
        ColorSettingsDialog.finish?(true, light)
        check("color settings: OK keeps it", near(pixel(d, 150, 80), (188, 188, 188, 255), 1) && ColorBlending.load() == light, "\(pixel(d, 150, 80))")
        check("color settings: the document isn't changed", d.document == doc && d.undoLabel == steps)
        try? ColorBlending.photoshop.save(); ColorSettingsDialog.redraw()
        check("color settings: and back", near(pixel(d, 150, 80), (128, 128, 128, 255), 1), "\(pixel(d, 150, 80))")
        try? await Task.sleep(for: .milliseconds(400))
    }

    // MARK: Test documents and reading pixels

    /// A 200×100 document: a white Background fill and a pixel layer "Pixels" holding a red
    /// 40×40 square at (20, 30) on transparency (an embedded bitmap).
    func makeDocument(space: DocColorSpace = .sRGB) -> DocumentModel? {
        guard let pkg = try? DocumentPackage.newUntitled() else { return nil }
        let canvas = DocCanvas(width: 200, height: 100, ppi: 72, colorSpace: space)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        bg.isBackground = true; bg.locks.all = true
        guard let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 100 - 30 - 40, width: 40, height: 40))   // CG is y-up
        guard let cg = ctx.makeImage(), let asset = try? pkg.addAsset(image: cg, format: canvas.pixelFormat) else { return nil }
        let px = DocumentLayerOps.bitmapLayer(asset: asset, name: "Pixels", canvas: canvas)
        let model = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [bg, px]), package: pkg, fileURL: nil)
        model.activeLayerID = px.id
        model.viewScale = 1
        session.add(model)
        return model
    }

    /// 8-bit numbers (r, g, b, a) of the composite at canvas px (x, y), in `space` (default: the document's).
    func pixel(_ d: DocumentModel, _ x: Int, _ y: Int, space: DocColorSpace? = nil, layers: Set<UUID>? = nil) -> (Int, Int, Int, Int) {
        let img = layers.map { d.renderer.render(d.document, layers: $0, scale: 1) } ?? d.renderer.render(d.document, scale: 1)
        guard let cg = d.renderer.cgImage(img.cropped(to: CGRect(x: 0, y: 0, width: d.document.canvas.width, height: d.document.canvas.height)),
                                          colorSpace: space ?? d.document.canvas.colorSpace),
              let data = cg.dataProvider?.data as Data? else { return (-1, -1, -1, -1) }
        let i = y * cg.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
    }

    /// One layer's own pixels at (x, y) (alpha in .3).
    func layerPixel(_ d: DocumentModel, _ id: UUID, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        pixel(d, x, y, layers: [id])
    }

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 3) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    func writePNG(_ d: DocumentModel, to url: URL) {
        let img = d.renderer.render(d.document, scale: 1)
        guard let cg = d.renderer.cgImage(img.composited(over: CIImage(color: .gray).cropped(to: img.extent)), colorSpace: d.document.canvas.colorSpace)
        else { return }
        try? DocumentPackage.writePNG(cg, to: url)
    }

    // MARK: Pointer and keys through the canvas handlers

    func ev(_ p: CGPoint, _ mods: NSEvent.ModifierFlags = []) -> CanvasEvent { CanvasEvent(point: p, viewPoint: .zero, modifiers: mods) }

    /// A drag through `handler` (default: the active tool's), canvas px.
    func drag(_ d: DocumentModel, from a: CGPoint, to b: CGPoint, mods: NSEvent.ModifierFlags = [], handler: CanvasToolHandler? = nil) {
        guard let h = handler ?? CanvasTools.handler(for: session.tool, doc: d) else { return }
        h.down(ev(a, mods), doc: d, session: session)
        for i in 1...6 {
            let t = CGFloat(i) / 6
            h.drag(ev(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), mods), doc: d, session: session)
        }
        h.up(ev(b, mods), doc: d, session: session)
    }

    func key(_ d: DocumentModel, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) -> Bool {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code),
              let h = CanvasTools.handler(for: session.tool, doc: d) else { return false }
        return h.key(e, doc: d, session: session)
    }

    // MARK: 1. Convert to Profile / Assign Profile

    func profiles() {
        guard let d = makeDocument() else { check("profiles: document", false); return }
        let red = pixel(d, 30, 40)
        check("profiles: the test square is red", near(red, (255, 0, 0, 255)), "\(red)")
        d.convertToProfile(.displayP3)
        check("convert: the profile is Display P3", d.document.canvas.colorSpace == .displayP3)
        check("convert: the numbers are rewritten (sRGB red in P3 ≈ 234,51,35)", near(pixel(d, 30, 40), (234, 51, 35, 255), 4), "\(pixel(d, 30, 40))")
        check("convert: the look stays", near(pixel(d, 30, 40, space: .sRGB), red), "\(pixel(d, 30, 40, space: .sRGB))")
        check("convert: one History step", d.undoLabel == "Convert to Profile", d.undoLabel ?? "-")
        d.undo()
        check("convert: undo puts sRGB back", d.document.canvas.colorSpace == .sRGB)

        // Assign: a mid colour keeps its numbers in the new profile
        d.change(label: "Fill") { doc in
            doc.layers[0].content = .fill(FillContent(.solid(RGB(0.5, 0.25, 0.75))))
        }
        let mid = pixel(d, 150, 80)
        let bitmapBefore: String? = { if case .paint(let p) = d.document.layers[1].content { return p.bitmapAssetID }; return nil }()
        d.assignProfile(.adobeRGB)
        check("assign: the profile is Adobe RGB (1998)", d.document.canvas.colorSpace == .adobeRGB)
        check("assign: the numbers stay", near(pixel(d, 150, 80), mid, 3), "\(mid) → \(pixel(d, 150, 80))")
        check("assign: the look changes", !near(pixel(d, 150, 80, space: .sRGB), mid, 3), "\(pixel(d, 150, 80, space: .sRGB))")
        // the pixel layer is re-tagged; pure sRGB red read as Adobe RGB red is outside sRGB, which
        // pixel layers are drawn in, so it clips back to sRGB red (Adobe RGB numbers ≈ 219,0,0)
        let bitmapAfter: String? = { if case .paint(let p) = d.document.layers[1].content { return p.bitmapAssetID }; return nil }()
        check("assign: the pixel layer is re-tagged", bitmapAfter != nil && bitmapAfter != bitmapBefore)
        check("assign: one History step", d.undoLabel == "Assign Profile", d.undoLabel ?? "-")
        d.convertToProfile(.proPhotoRGB, flatten: true)
        check("convert + flatten: one Background", d.document.layers.count == 1 && d.document.layers[0].isBackground
              && d.document.canvas.colorSpace == .proPhotoRGB)
        check("status bar label", d.document.canvas.profileStatusLabel == "ProPhoto RGB (8bpc)")
    }

    // MARK: 5. 16 Bits/Channel (DocumentPixels.swift, DocumentMode.swift)

    /// The 16-bit numbers (0…1) of the composite at (x, y) in the document's profile.
    func pixel16(_ d: DocumentModel, _ x: Int, _ y: Int) -> (Double, Double, Double) {
        let c = d.document.canvas
        var px = [UInt16](repeating: 0, count: 4)
        let r = CGRect(x: x, y: c.height - 1 - y, width: 1, height: 1)
        DocumentRenderer.context.render(d.renderer.render(d.document, scale: 1).cropped(to: r), toBitmap: &px, rowBytes: 8, bounds: r,
                                        format: .RGBA16, colorSpace: c.colorSpace.cgSpace)
        return (Double(px[0]) / 65535, Double(px[1]) / 65535, Double(px[2]) / 65535)
    }

    func bitDepth() {
        guard let d = makeDocument(space: .proPhotoRGB) else { check("16-bit: document", false); return }
        d.setBitDepth(16)
        check("16-bit: Image ▸ Mode ▸ 16 Bits/Channel", d.document.canvas.bitDepth == 16 && d.undoLabel == "16 Bits/Channel", d.undoLabel ?? "-")
        check("16-bit: tab reads RGB/16, status bar the profile at 16bpc",
              d.document.canvas.modeLabel == "RGB/16" && d.document.canvas.profileStatusLabel == "ProPhoto RGB (16bpc)")
        // ProPhoto green, outside sRGB, as the foreground; painted over the canvas and flattened
        let green = DocumentPixels.compositorColor(RGB(0.1, 0.9, 0.1), from: .proPhotoRGB)
        d.change(label: "Fill") { doc in
            doc.layers.append(DocLayer(.fill(FillContent(.solid(green))), name: "Green"))
        }
        let n = pixel16(d, 100, 50)
        check("16-bit: a colour outside sRGB shows unclipped", abs(n.0 - 0.1) < 0.01 && abs(n.1 - 0.9) < 0.01, "\(n)")
        if let s = DocCanvasNSView.sample(d, at: CGPoint(x: 100, y: 50)) {
            let back = DocumentPixels.documentNumbers(s, in: .proPhotoRGB)
            check("16-bit: the Eyedropper keeps it", abs(back.g - 0.9) < 0.01 && abs(back.r - 0.1) < 0.01, "\(back)")
        } else { check("16-bit: the Eyedropper keeps it", false, "nothing sampled") }
        d.convertToProfile(.proPhotoRGB, flatten: true)
        let asset: String? = { if case .paint(let p) = d.document.layers.first?.content { return p.bitmapAssetID }; return nil }()
        let cg = asset.flatMap { d.package.bitmap($0) }
        check("16-bit: Flatten stores a 16-bit ProPhoto bitmap", cg?.bitsPerComponent == 16 && DocColorSpace.matching(cg?.colorSpace) == .proPhotoRGB,
              "\(cg?.bitsPerComponent ?? 0)")
        let m = pixel16(d, 100, 50)
        check("16-bit: and it reads back unclipped", abs(m.1 - 0.9) < 0.01 && abs(m.0 - 0.1) < 0.01, "\(m)")
        d.setBitDepth(8)
        let cg8 = (({ if case .paint(let p) = d.document.layers.first?.content { return p.bitmapAssetID }; return nil }() as String?)).flatMap { d.package.bitmap($0) }
        check("8-bit: 16 → 8 rewrites the pixels at 8 bits", d.document.canvas.bitDepth == 8 && cg8?.bitsPerComponent == 8 && d.undoLabel == "8 Bits/Channel")
        d.undo()
        check("8-bit: undo puts 16 bits back", d.document.canvas.bitDepth == 16)
        d.convertToProfile(.sRGB, intent: .absoluteColorimetric)
        check("Absolute Colorimetric: ProPhoto → sRGB one step", d.document.canvas.colorSpace == .sRGB && d.undoLabel == "Convert to Profile")
    }

    // MARK: 2–4 (filled in by the items that follow)

    /// The selection's bounds, rounded.
    func selBounds(_ d: DocumentModel) -> CGRect? { d.selectionBounds.map { $0.integral } }

    func paintLayer(_ d: DocumentModel) -> DocLayer? { d.document.allLayers.first { $0.name == "Pixels" } }

    func movePixels() async {
        guard let d = makeDocument(), let px = paintLayer(d) else { check("move: document", false); return }
        session.tool = .move
        let move = MoveToolHandler.shared
        d.setSelection(DocumentSelection.rect(CGRect(x: 20, y: 30, width: 40, height: 40), canvas: d.document.size), label: "Rectangular Marquee")
        let steps = d.historyLabels.count

        // a drag inside the selection cuts the pixels and moves them
        drag(d, from: CGPoint(x: 40, y: 50), to: CGPoint(x: 140, y: 50), handler: move)
        check("move: the layers stay as they were", d.document.layers.count == 2, "\(d.document.allLayers.map(\.name))")
        check("move: a hole where the pixels were", layerPixel(d, px.id, 30, 45).3 == 0, "\(layerPixel(d, px.id, 30, 45))")
        check("move: the pixels are 100 px right", near(layerPixel(d, px.id, 130, 45), (255, 0, 0, 255)), "\(layerPixel(d, px.id, 130, 45))")
        check("move: the selection travels with them", selBounds(d) == CGRect(x: 120, y: 30, width: 40, height: 40), "\(String(describing: selBounds(d)))")
        check("move: one History step “Move”", d.historyLabels.count == steps + 1 && d.undoLabel == "Move", "\(d.historyLabels)")
        check("move: the same layer stays active", d.activeLayerID == px.id)

        // dragging the floating piece again moves the same pixels
        drag(d, from: CGPoint(x: 140, y: 50), to: CGPoint(x: 140, y: 60), handler: move)
        check("move again: down 10 px", near(layerPixel(d, px.id, 130, 75), (255, 0, 0, 255)) && layerPixel(d, px.id, 130, 35).3 == 0,
              "\(layerPixel(d, px.id, 130, 75)) \(layerPixel(d, px.id, 130, 35))")
        check("move again: a second step", d.historyLabels.count == steps + 2)
        d.undo()
        check("undo: back after the first move", near(layerPixel(d, px.id, 130, 35), (255, 0, 0, 255))
              && selBounds(d) == CGRect(x: 120, y: 30, width: 40, height: 40), "\(String(describing: selBounds(d)))")
        d.undo()
        check("undo: back where it started", near(layerPixel(d, px.id, 30, 45), (255, 0, 0, 255)) && layerPixel(d, px.id, 130, 45).3 == 0
              && selBounds(d) == CGRect(x: 20, y: 30, width: 40, height: 40))

        // ⌥-drag duplicates
        drag(d, from: CGPoint(x: 40, y: 50), to: CGPoint(x: 100, y: 50), mods: .option, handler: move)
        check("⌥-drag: the original stays", near(layerPixel(d, px.id, 30, 45), (255, 0, 0, 255)))
        check("⌥-drag: the copy is 60 px right", near(layerPixel(d, px.id, 90, 45), (255, 0, 0, 255)))
        d.undo()

        // arrows nudge the selected pixels, ⇧ by 10; one History step per burst
        let before = d.historyPosition
        _ = key(d, 124); _ = key(d, 124); _ = key(d, 124, .shift)
        NudgeBurst.finish(d)
        check("nudge: 12 px right", near(layerPixel(d, px.id, 20 + 12 + 1, 45), (255, 0, 0, 255)) && layerPixel(d, px.id, 20 + 11, 45).3 == 0
              && near(layerPixel(d, px.id, 59 + 12, 45), (255, 0, 0, 255)), "\(layerPixel(d, px.id, 33, 45)) \(layerPixel(d, px.id, 31, 45))")
        check("nudge: the outline follows", selBounds(d) == CGRect(x: 32, y: 30, width: 40, height: 40), "\(String(describing: selBounds(d)))")
        check("nudge: one History step", d.historyPosition == before + 1 && d.undoLabel == "Nudge", "\(d.historyLabels)")
        d.undo()

        // ⌘-drag with a selection tool borrows the Move tool, which moves the pixels
        session.tool = .rectMarquee
        check("⌘ with the Rectangular Marquee borrows Move",
              DocCanvasNSView.commandBorrowsMove(doc: d, session: session, flags: [.command]))
        for t in [PSTool.ellipseMarquee, .lasso, .polygonLasso, .magicWand, .quickSelection, .objectSelection] {
            session.tool = t
            check("⌘ with \(t.rawValue) borrows Move", DocCanvasNSView.commandBorrowsMove(doc: d, session: session, flags: [.command]))
        }
        session.tool = .rectMarquee
        drag(d, from: CGPoint(x: 40, y: 50), to: CGPoint(x: 40, y: 20), handler: move)
        check("⌘-drag from the marquee: pixels up 30 px", near(layerPixel(d, px.id, 30, 15), (255, 0, 0, 255)) && layerPixel(d, px.id, 30, 65).3 == 0)
        d.undo()
        session.tool = .move

        // Free Transform with a selection: only the selected pixels
        d.beginFreeTransform()
        let floating = d.transformState.session?.layerIDs.first.flatMap { d.document.layer($0) }
        check("⌘T with a selection: the selected pixels float", floating?.name == "Floating Selection" && d.document.layers.count == 3,
              "\(d.document.allLayers.map(\.name))")
        if var s = d.transformState.session {
            s.box = s.box.resized(.bottomRight, to: CGPoint(x: 100, y: 110), proportional: false, about: nil)
            d.transformState.session = s
            d.applyTransformBox()
        }
        d.commitTransform()
        check("⌘T: dropped back into the layer", d.document.layers.count == 2 && d.activeLayerID == px.id)
        check("⌘T: the pixels are scaled", near(layerPixel(d, px.id, 95, 105 - 6), (255, 0, 0, 255)) || near(layerPixel(d, px.id, 95, 99), (255, 0, 0, 255)),
              "\(layerPixel(d, px.id, 95, 99))")
        check("⌘T: the rest of the layer stays (nothing outside the selection moved)", layerPixel(d, px.id, 150, 20).3 == 0)
        check("⌘T: the selection follows", selBounds(d).map { abs($0.maxX - 100) <= 1 && abs($0.maxY - 100) <= 1 } ?? false,
              "\(String(describing: selBounds(d)))")
        check("⌘T: one History step", d.undoLabel == "Free Transform", d.undoLabel ?? "-")
        d.undo()
        d.beginFreeTransform()
        d.cancelTransform()
        check("⌘T then Esc: nothing changed", d.document.layers.count == 2 && near(layerPixel(d, px.id, 30, 45), (255, 0, 0, 255))
              && d.activeLayerID == px.id)

        // Flip and Rotate: the selected pixels too, not the layer
        do {
            let was = d.document
            d.setSelection(DocumentSelection.rect(CGRect(x: 20, y: 30, width: 100, height: 40), canvas: d.document.size), label: "Rectangular Marquee")
            let near30 = layerPixel(d, px.id, 30, 45), near110 = layerPixel(d, px.id, 110, 45)
            d.flipSelected(horizontal: true)
            check("Flip Horizontal flips the selected pixels", near(layerPixel(d, px.id, 109, 45), near30) && layerPixel(d, px.id, 29, 45).3 == near110.3 && d.undoLabel == "Flip Horizontal",
                  "\(near30) \(near110) → \(layerPixel(d, px.id, 29, 45)) \(layerPixel(d, px.id, 109, 45))")
            check("Flip Horizontal: the selection stays there", selBounds(d).map { abs($0.minX - 20) <= 1 && abs($0.maxX - 120) <= 1 } ?? false, "\(String(describing: selBounds(d)))")
            d.undo()
            d.setSelection(DocumentSelection.rect(CGRect(x: 20, y: 30, width: 40, height: 20), canvas: d.document.size), label: "Rectangular Marquee")
            d.rotateSelected90(clockwise: true)
            check("Rotate 90° turns the selection with them", selBounds(d).map { abs($0.width - 20) <= 1 && abs($0.height - 40) <= 1 } ?? false && d.document.layers.count == was.layers.count,
                  "\(String(describing: selBounds(d)))")
            d.undo()
            check("Rotate 90° undone", d.document == was)
            d.setSelection(DocumentSelection.rect(CGRect(x: 20, y: 30, width: 40, height: 40), canvas: d.document.size), label: "Rectangular Marquee")
        }

        // the Background (a colour fill here): a new layer holds the moved pixels and the hole
        if let bg = d.document.layers.first {
            d.activeLayerID = bg.id
            session.background = RGB(0, 1, 0)
            d.setSelection(DocumentSelection.rect(CGRect(x: 150, y: 10, width: 20, height: 20), canvas: d.document.size), label: "Rectangular Marquee")
            drag(d, from: CGPoint(x: 160, y: 20), to: CGPoint(x: 160, y: 60), handler: move)
            let made = d.activeLayer
            check("Background: a new pixel layer above it", d.document.layers.count == 3 && made?.isBackground == false
                  && d.document.layers[1].id == made?.id, "\(d.document.allLayers.map(\.name))")
            check("Background: the hole is the background colour", near(pixel(d, 160, 15), (0, 255, 0, 255)), "\(pixel(d, 160, 15))")
            check("Background: the moved pixels are white", near(pixel(d, 160, 55), (255, 255, 255, 255)))
            check("Background: untouched", d.document.layers[0].content == bg.content)
            session.background = RGB(1, 1, 1)
        }

        // a smart object refuses, as Photoshop
        SelectedPixels.lastAlert = nil
        let so = DocLayer(.image(ImageContent(assetID: "missing.jpg", pixelWidth: 50, pixelHeight: 50, transform: LayerTransform(x: 100, y: 50))),
                          name: "Smart")
        d.change(label: "Place") { $0.layers.append(so) }
        d.activeLayerID = so.id
        d.setSelection(DocumentSelection.rect(CGRect(x: 90, y: 40, width: 20, height: 20), canvas: d.document.size), label: "Rectangular Marquee")
        drag(d, from: CGPoint(x: 100, y: 50), to: CGPoint(x: 120, y: 50), handler: move)
        check("smart object: Photoshop's refusal", SelectedPixels.lastAlert?.contains("smart object is not directly editable") == true,
              SelectedPixels.lastAlert ?? "-")
        check("smart object: it didn't move", d.document.layer(so.id)?.content.transform?.x == 100)
    }
    func transformSelection() async {
        guard let d = makeDocument(), let px = paintLayer(d) else { check("transform selection: document", false); return }
        session.tool = .rectMarquee
        let rect = CGRect(x: 20, y: 30, width: 40, height: 40)
        d.setSelection(DocumentSelection.rect(rect, canvas: d.document.size), label: "Rectangular Marquee")
        let start = d.historyPosition
        d.beginTransformSelection()
        check("Transform Selection: a Free Transform box on the outline", d.transformState.session?.layerIDs.isEmpty == true
              && d.transformState.session?.startBox.width == 40)
        if var s = d.transformState.session {
            s.box = s.box.resized(.bottomRight, to: CGPoint(x: 100, y: 90), proportional: false, about: nil)
            d.transformState.session = s
            d.applyTransformBox()
        }
        check("Transform Selection: the outline follows the box", selBounds(d) == CGRect(x: 20, y: 30, width: 80, height: 60),
              "\(String(describing: selBounds(d)))")
        // right-click while it's up: the transform menu, and its modes switch the box's mode
        let menu = CanvasContextMenu.menu(doc: d, session: session, point: CGPoint(x: 50, y: 50), viewPoint: .zero)
        let titles: [String] = { if case .items(let xs) = menu { return xs.map(\.title) }; return [] }()
        check("Transform Selection: right-click shows the transform menu", titles.contains("Scale") && titles.contains("Flip Horizontal"), "\(titles)")
        CanvasContextMenu.perform("transform.skew", doc: d, session: session, point: CGPoint(x: 50, y: 50), viewPoint: .zero)
        check("Transform Selection: the menu's modes apply", d.transformState.session?.mode == .skew)
        check("Return commits", key(d, 36) && !d.transformState.isActive)
        check("Transform Selection: one History step", d.historyPosition == start + 1 && d.undoLabel == "Transform Selection", "\(d.historyLabels)")
        check("Transform Selection: no pixels moved", layerPixel(d, px.id, 90, 100).3 == 0 && near(layerPixel(d, px.id, 30, 45), (255, 0, 0, 255)))
        check("Transform Selection: the outline stays scaled", selBounds(d) == CGRect(x: 20, y: 30, width: 80, height: 60))
        d.undo()
        check("undo: the outline as it was", selBounds(d) == rect.integral, "\(String(describing: selBounds(d)))")

        // Esc puts it back, no step
        d.beginTransformSelection()
        d.nudge(dx: 30, dy: 0)
        check("Transform Selection: arrows move the box", selBounds(d)?.minX == 50, "\(String(describing: selBounds(d)))")
        check("Esc cancels", key(d, 53) && !d.transformState.isActive && selBounds(d) == rect.integral && d.historyPosition == start)

        // a frozen (raster) selection goes through the same map when it commits
        let grey = DocumentSelection.image(DocumentSelection.rect(rect, canvas: d.document.size), width: 200, height: 100, rasters: nil)
        if let frozen = try? DocumentSelection.frozenSelection(grey, into: d.package) {
            d.setSelection(frozen, label: "Load Selection")
            d.beginTransformSelection()
            d.nudge(dx: 100, dy: 0)
            d.commitTransform()
            let b = selBounds(d)
            check("Transform Selection: a raster outline moves on commit", b.map { abs($0.minX - 120) <= 1 && abs($0.width - 40) <= 1 } ?? false,
                  "\(String(describing: b))")
        }
        check("Transform Selection is in the Select menu's model", d.canTransformSelection)
    }
    func fade() async {
        guard let d = makeDocument(), let px = paintLayer(d) else { check("fade: document", false); return }
        check("Fade is greyed on a fresh document", FadeCommand.target(d) == nil && FadeCommand.menuTitle(d) == "Fade…")
        // Edit ▸ Fill with black on the pixel layer, then Fade it to 50%
        d.fillSelection(RGB(0, 0, 0))
        check("Fade after a Fill", FadeCommand.target(d) == .paint(layer: px.id, item: 0), "\(String(describing: FadeCommand.target(d)))")
        check("the menu names it", FadeCommand.menuTitle(d) == "Fade Fill…", FadeCommand.menuTitle(d))
        check("⇧⌘F is enabled", PSShortcutActions.isEnabled("edit.fade"))
        // the dialog, then Cancel: nothing changes
        let pos = d.historyPosition
        FadeCommand.present(d)
        check("the Fade dialog opens", PSDialog.isOpen)
        FadeCommand.cancelCurrent?()
        check("Cancel: no step", d.historyPosition == pos && !PSDialog.isOpen)
        check("Fade 50%", FadeCommand.fade(d, opacity: 50, mode: .normal))
        check("50% black over white is 128", near(pixel(d, 150, 80), (128, 128, 128, 255)), "\(pixel(d, 150, 80))")
        check("one History step “Fade Fill”", d.undoLabel == "Fade Fill" && d.historyPosition == pos + 1, d.undoLabel ?? "-")
        check("Fade can't fade itself", FadeCommand.target(d) == nil)
        d.undo()
        check("undo: the fill at full strength", near(pixel(d, 150, 80), (0, 0, 0, 255)))
        d.undo()

        // a brush stroke, faded in Multiply
        session.tool = .brush
        session.foreground = RGB(0, 0, 1)
        session.brushSize = 20
        drag(d, from: CGPoint(x: 100, y: 50), to: CGPoint(x: 180, y: 50))
        let painted = pixel(d, 140, 50)
        check("a brush stroke paints", painted.2 > 200 && painted.0 < 60, "\(painted)")
        check("Fade after a brush stroke", { if case .paint(px.id, _)? = FadeCommand.target(d) { return true }; return false }(),
              "\(String(describing: FadeCommand.target(d))) \(d.historyLabels)")
        check("the menu names the tool", FadeCommand.menuTitle(d).hasPrefix("Fade ") && FadeCommand.menuTitle(d) != "Fade…", FadeCommand.menuTitle(d))
        _ = FadeCommand.fade(d, opacity: 25, mode: .normal)
        let faded = pixel(d, 140, 50)
        check("the stroke at 25%", abs(faded.0 - 191) <= 4 && faded.2 >= 250, "\(faded)")
        session.tool = .move

        // a filter: its own Blending Options
        d.addSmartFilter(SmartFilter(.gaussianBlur, ["radius": 4]), to: px.id)
        check("Fade after a filter", FadeCommand.target(d) == .filter(layer: px.id, index: 0) && FadeCommand.menuTitle(d) == "Fade Gaussian Blur…",
              FadeCommand.menuTitle(d))
        _ = FadeCommand.fade(d, opacity: 40, mode: .luminosity)
        check("the filter's blending is the fade", d.document.layer(px.id)?.filters.first.map { $0.opacity == 0.4 && $0.blend == .luminosity } ?? false)

        // an Image ▸ Adjustments command: the adjustment layer's Opacity and Mode
        d.activeLayerID = px.id
        d.addClippedAdjustment(Adjustment.Kind.levels.defaultAdjustment, kind: .levels)
        check("Fade after Image ▸ Adjustments ▸ Levels", { if case .adjustment? = FadeCommand.target(d) { return true }; return false }()
              && FadeCommand.menuTitle(d) == "Fade Levels…", FadeCommand.menuTitle(d))
        _ = FadeCommand.fade(d, opacity: 60, mode: .multiply)
        check("the adjustment layer's opacity and mode", d.activeLayer.map { $0.opacity == 0.6 && $0.blend == .multiply } ?? false)
        // Layer ▸ New Adjustment Layer isn't an adjustment applied to pixels
        d.newAdjustmentLayer(.curves)
        check("Fade is greyed after Layer ▸ New Adjustment Layer", FadeCommand.target(d) == nil)
        // nor is moving pixels
        d.setSelection(DocumentSelection.rect(CGRect(x: 20, y: 30, width: 40, height: 40), canvas: d.document.size), label: "Rectangular Marquee")
        check("Fade is greyed after a selection", FadeCommand.target(d) == nil)
        // the canvas menu's Fade… follows the same rule
        session.tool = .rectMarquee
        let menu = CanvasContextMenu.menu(doc: d, session: session, point: CGPoint(x: 30, y: 40), viewPoint: .zero)
        if case .items(let xs) = menu { check("the selection tools' menu has Fade… (greyed)", xs.first { $0.id == "edit.fade" }?.enabled == false) }
        else { check("the selection tools' menu", false) }
        session.tool = .move
    }
}
