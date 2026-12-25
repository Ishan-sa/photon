import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Commands that act differently on the Background: a hole in it takes the background colour, and so does the canvas
/// that grows round it.
@Suite struct BackgroundPixelsTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let blue = RGB(0, 0, 1)

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Background.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    enum Kind: CaseIterable { case photo, plain, pixels }

    /// 100 × 60, orange all over, its bottom layer the Background.
    func document(_ kind: Kind) throws -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 60))
        let c = RGB(200.0 / 255, 100.0 / 255, 0)
        var l: DocLayer
        switch kind {
        case .photo:
            let id = try package.addAsset(image: TestImages.cgImage(100, 60) { _, _ in (200, 100, 0) }, format: .legacy)
            l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 60, transform: .centred(in: d.canvas))))
        case .plain: l = DocLayer(.fill(FillContent(.solid(c))))
        case .pixels:
            l = DocumentLayerOps.makePixelLayer(in: d)
            if case .paint(var p) = l.content { p.items = [.fill(PaintFill(color: c, area: DocumentSelection.all))]; l.content = .paint(p) }
        }
        l.name = "Background"
        DocumentFactory.lockAsBackground(&l)
        d.layers = [l]
        return d
    }

    /// The composite at a point: 0…255, alpha last.
    func px(_ d: PhotonDocument, _ x: Double, _ y: Double) -> [Int] {
        guard let s = DocInfo.sample(d, renderer: renderer, at: CGPoint(x: x, y: y)) else { return [] }
        return [s.r, s.g, s.b, s.alpha].map { Int(($0 * 255).rounded()) }
    }
    func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
    let orange = [200, 100, 0, 255], hole = [0, 0, 255, 255], sel = DocumentSelection.rect(CGRect(x: 10, y: 10, width: 30, height: 30), canvas: CGSize(width: 100, height: 60))

    @Test(arguments: Kind.allCases) func clearLeavesTheBackgroundColour(_ k: Kind) throws {
        var d = try document(k)
        let id = d.layers[0].id
        try DocumentSelection.clear(sel, layer: id, in: &d, package: package, background: blue)
        let locks = try document(k).layers[0].locks
        #expect(d.layers.count == 1 && d.layers[0].isBackground && d.layers[0].name == "Background" && d.layers[0].mask == nil && d.layers[0].locks == locks)
        #expect(near(px(d, 20, 20), hole) && near(px(d, 60, 20), orange), "\(px(d, 20, 20)) \(px(d, 60, 20))")
        if k == .photo { guard case .image = d.layers[0].content else { Issue.record("still the photo"); return } }
        // saved and read again, it's the same
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(back == d)
    }

    @Test(arguments: Kind.allCases) func layerViaCutLeavesTheBackgroundColour(_ k: Kind) throws {
        var d = try document(k)
        let id = d.layers[0].id
        let new = try #require(try DocumentSelection.layerVia(cut: true, layer: id, selection: sel, in: &d, package: package, background: blue))
        #expect(d.layers.map(\.id) == [id, new] && d.layers[0].isBackground && !d.layers[1].isBackground)
        #expect(near(px(d, 20, 20), orange), "the cut piece covers its hole")
        d.update(new) { $0.visible = false }
        #expect(near(px(d, 20, 20), hole) && near(px(d, 60, 20), orange))
    }

    @Test func anOrdinaryLayerStillGetsAMask() throws {
        var d = try document(.photo)
        d.layers[0].isBackground = false; d.layers[0].locks = LayerLocks()
        try DocumentSelection.clear(sel, layer: d.layers[0].id, in: &d, package: package, background: blue)
        #expect(d.layers[0].mask != nil && d.layers[0].backgroundFills == nil && px(d, 20, 20)[3] == 0)
    }

    @Test(arguments: Kind.allCases) func aLargerCanvasTakesTheColour(_ k: Kind) throws {
        var d = try document(k)
        func grow(_ w: Int, _ h: Int, _ a: CanvasAnchor, _ c: RGB) throws {
            let m = DocumentOps.canvasSizeRemap(d, width: w, height: h, anchor: a)
            d = m.apply(to: d)
            try DocumentLayerOps.extendBackground(in: &d, after: m, color: c, renderer: renderer)
        }
        try grow(140, 80, .topLeft, blue)
        #expect(near(px(d, 50, 30), orange) && near(px(d, 120, 30), hole) && near(px(d, 50, 70), hole))
        #expect(near(px(d, 99, 59), orange) && near(px(d, 100, 59), hole) && near(px(d, 99, 60), hole), "the edge is sharp")
        // once more with another colour: the first stays where it was
        try grow(180, 80, .right, RGB(0, 1, 0))
        #expect(near(px(d, 20, 30), [0, 255, 0, 255]) && near(px(d, 90, 30), orange) && near(px(d, 160, 30), hole))
        // smaller again, nothing is added
        let before = d.layers[0]
        try grow(100, 60, .center, .black)
        #expect(d.layers[0].backgroundFills?.count == before.backgroundFills?.count && px(d, 50, 30)[3] == 255)
        #expect(d.layers[0].isBackground)
    }

    @Test func pixelsArePaintableInTheNewArea() throws {
        var d = try document(.pixels)
        let m = DocumentOps.canvasSizeRemap(d, width: 140, height: 80, anchor: .topLeft)
        d = m.apply(to: d)
        try DocumentLayerOps.extendBackground(in: &d, after: m, color: blue, renderer: renderer)
        #expect(PixelBrush.coversCanvas(d.layers[0], d) && d.layers[0].backgroundFills == nil)
        let id = d.layers[0].id
        _ = try DocumentSelection.paintFill(DocumentSelection.rect(CGRect(x: 110, y: 10, width: 20, height: 20), canvas: d.size), color: RGB(1, 0, 0), opacity: 1, layer: id, in: &d, package: package)
        #expect(d.layers.count == 1 && near(px(d, 120, 20), [255, 0, 0, 255]))
    }

    @Test(arguments: Kind.allCases) func anArbitraryRotationFillsTheCorners(_ k: Kind) throws {
        var d = try document(k)
        let m = DocumentOps.arbitraryRotateRemap(d, degrees: 30)
        d = m.apply(to: d)
        try DocumentLayerOps.extendBackground(in: &d, after: m, color: blue, renderer: renderer)
        #expect(near(px(d, 1, 1), hole) && near(px(d, Double(d.canvas.width) / 2, Double(d.canvas.height) / 2), orange))
        for x in stride(from: 1, to: d.canvas.width - 1, by: 2) { #expect(px(d, Double(x), 40).last == 255, "no see-through edge at \(x)") }
    }

    @Test func aPlainBackgroundInItsOwnColourStaysAPlainOne() throws {
        var d = try document(.plain)
        let m = DocumentOps.canvasSizeRemap(d, width: 140, height: 80, anchor: .center)
        d = m.apply(to: d)
        let was = d
        try DocumentLayerOps.extendBackground(in: &d, after: m, color: RGB(200.0 / 255, 100.0 / 255, 0), renderer: renderer)
        #expect(d == was)
    }

    @Test func madeALayerItBecomesPixels() throws {
        var d = try document(.photo)
        let id = d.layers[0].id
        try DocumentSelection.clear(sel, layer: id, in: &d, package: package, background: blue)
        DocumentSelection.makeMaskable(&d, id)
        try DocumentLayerOps.settleBackgroundFills(in: &d, renderer: renderer)
        #expect(d.layers[0].backgroundFills == nil && !d.layers[0].isBackground)
        #expect(near(px(d, 20, 20), hole) && near(px(d, 60, 20), orange))
        guard case .paint(var p) = d.layers[0].content else { Issue.record("not pixels"); return }
        p.transform.x += 20; d.layers[0].content = .paint(p)
        #expect(near(px(d, 40, 20), hole) && px(d, 5, 20)[3] == 0, "the hole goes with it: \(px(d, 40, 20))")
    }

    /// Its layer's own pixels in a PSD have the colour, and so does a picture made from it.
    @Test(arguments: Kind.allCases) func aPSDKeepsTheColour(_ k: Kind) throws {
        var d = try document(k)
        try DocumentSelection.clear(sel, layer: d.layers[0].id, in: &d, package: package, background: blue)
        let m = DocumentOps.canvasSizeRemap(d, width: 140, height: 80, anchor: .topLeft)
        d = m.apply(to: d)
        try DocumentLayerOps.extendBackground(in: &d, after: m, color: RGB(0, 1, 0), renderer: renderer)
        d.layers.append(DocLayer(.fill(FillContent(.solid(.black))), name: "Over"))
        d.layers[1].visible = false                                                 // so the layers are read, not only the picture
        let into = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Back.photon", isDirectory: true))
        try into.ensureFolders()
        let back = try PSDImport.read(data: try PSDExport.data(d, renderer: renderer).0, into: into).document, r = DocumentRenderer(package: into)
        func at(_ x: Double, _ y: Double) -> [Int] {
            guard let s = DocInfo.sample(back, renderer: r, at: CGPoint(x: x, y: y)) else { return [] }
            return [s.r, s.g, s.b, s.alpha].map { Int(($0 * 255).rounded()) }
        }
        #expect(back.layers.count == 2 && back.layers[0].isBackground)
        #expect(near(at(20, 20), hole) && near(at(60, 20), orange) && near(at(120, 70), [0, 255, 0, 255]), "\(at(20, 20)) \(at(60, 20)) \(at(120, 70))")
    }

    @Test func aDocumentWithoutAnyIsWrittenAsBefore() throws {
        let s = String(decoding: try JSONEncoder().encode(try document(.photo)), as: UTF8.self)
        #expect(!s.contains("backgroundFills"))
    }

    @Test func aRecordedCanvasSizeKeepsItsColour() throws {
        let b = try document(.photo)
        let m = DocumentOps.canvasSizeRemap(b, width: 140, height: 80, anchor: .left)
        var a = m.apply(to: b)
        try DocumentLayerOps.extendBackground(in: &a, after: m, color: blue, renderer: renderer)
        let cmds = try #require(DocActionRecorder.commands(label: "Canvas Size", before: b, after: a, activeBefore: nil))
        #expect(cmds == [.canvasSize(width: 140, height: 80, anchor: .left, color: blue)])
        var ctx = DocActionContext(doc: b, active: nil, renderer: renderer)
        try DocActionPlayer.apply(cmds[0], &ctx)
        #expect(ctx.doc.layers[0].backgroundFills == a.layers[0].backgroundFills)
        // one recorded before there was a colour still reads
        let old = Data(#"{"canvasSize":{"width":40,"height":30,"anchor":"topLeft"}}"#.utf8)
        #expect(try JSONDecoder().decode(DocActionCommand.self, from: old) == .canvasSize(width: 40, height: 30, anchor: .topLeft))
        #expect(!String(decoding: try JSONEncoder().encode(DocActionCommand.canvasSize(width: 40, height: 30, anchor: .topLeft)), as: UTF8.self).contains("color"))
    }
}
