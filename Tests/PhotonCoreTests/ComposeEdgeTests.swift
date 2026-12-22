import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Every Compose operation on awkward documents: one pixel, 30,000 pixels a side, layers far off the
/// canvas or squeezed to nothing, hidden and locked ones, and selections with nothing in them.
/// Nothing may crash, break the document, or make one that can't be saved.
struct ComposeEdgeTests {
    /// Runs every operation on `layer` of `d`; what went wrong.
    func everything(_ d: PhotonDocument, _ layer: UUID, _ zoo: ComposeZoo, _ what: String, number: Int, scale: CGFloat = 1) -> [String] {
        var bad: [String] = []
        if let e = ComposeFuzzTests.unsound(d, zoo.package) { return ["\(what): the start: \(e)"] }
        for (i, (name, op)) in ComposeOperationTests.every.enumerated() where ComposeOperationTests.due(i, number) {
            var after = d
            let r = DocumentRenderer(package: zoo.package)
            do { try op(&after, layer, r) } catch {
                // refusing is fine, as long as it says why
                if error.localizedDescription.isEmpty { bad.append("\(what) ▸ \(name): failed without a reason") }
                continue
            }
            if let e = ComposeFuzzTests.unsound(after, zoo.package) { bad.append("\(what) ▸ \(name): \(e)"); continue }
            let k = min(scale, 256 / CGFloat(max(after.canvas.width, after.canvas.height)))
            let px = ZooPixels.floats(r.render(after, scale: k))
            if px.contains(where: { !$0.isFinite }) { bad.append("\(what) ▸ \(name): pixels that aren't numbers") }
        }
        return bad
    }

    @Test func onePixelCanvas() throws {
        let zoo = try ComposeZoo(.legacy)
        var bad: [String] = []
        for (n, c) in try (zoo.kinds() + zoo.trees() + zoo.masks().prefix(8)).enumerated() {
            var d = c.doc
            d = DocumentOps.crop(d, to: CGRect(x: 30, y: 20, width: 1, height: 1))
            #expect(d.canvas.width == 1 && d.canvas.height == 1)
            bad += everything(d, c.layer, zoo, "1 px, \(c.name)", number: n)
            if let e = psd(d, zoo) { bad.append("1 px, \(c.name): \(e)") }
        }
        ComposeOperationTests.report(bad, "failures on a one-pixel canvas")
    }

    func psd(_ d: PhotonDocument, _ zoo: ComposeZoo) -> String? {
        do {
            let (data, _) = try PSDExport.data(d, renderer: DocumentRenderer(package: zoo.package))
            let back = try PSDImport.read(data: data, into: zoo.package).document
            return back.canvas == d.canvas ? nil : "PSD canvas \(back.canvas)"
        } catch { return "PSD: \(error.localizedDescription)" }
    }

    /// Layers with no size, or far away, or hidden, or locked.
    @Test func awkwardLayers() throws {
        let zoo = try ComposeZoo(.legacy)
        var bad: [String] = []
        let makes: [(String, (inout DocLayer) -> Void)] = [
            ("no width", { $0.content.transform?.scaleX = 0 }),
            ("no size", { $0.content.transform?.scaleX = 0; $0.content.transform?.scaleY = 0 }),
            ("a million px away", { $0.content.transform?.x = 1_000_000 }),
            ("just off the canvas", { $0.content.transform?.y = -60 }),
            ("hidden", { $0.visible = false }),
            ("locked", { $0.locks.all = true }),
            ("opacity 0", { $0.opacity = 0; $0.fill = 0 }),
        ]
        for (n, c) in try zoo.kinds().enumerated() where c.doc.layer(c.layer)?.content.transform != nil {
            for (m, (how, make)) in makes.enumerated() {
                var d = c.doc
                d.update(c.layer, make)
                d.update(c.layer) {
                    $0.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(ComposeZoo.softPath(CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.7))))]))
                    $0.vectorMask = VectorMask(path: ComposeZoo.softPath())
                }
                bad += everything(d, c.layer, zoo, "\(c.name), \(how)", number: n + m)
                if let e = psd(d, zoo) { bad.append("\(c.name), \(how): \(e)") }
            }
        }
        ComposeOperationTests.report(bad, "failures on awkward layers")
    }

    /// A canvas 30,000 px wide (and one tall): every operation, drawn small, and out to PSD.
    @Test func thirtyThousandPixels() throws {
        let zoo = try ComposeZoo(.legacy)
        var bad: [String] = []
        for (n, size) in [(30_000, 12), (12, 30_000)].enumerated() {
            let canvas = DocCanvas(width: size.0, height: size.1, ppi: 72)
            var paint = DocLayer(.paint(PaintContent(width: size.0, height: size.1, transform: .centred(in: canvas))), name: "Paint")
            if case .paint(var p) = paint.content {
                p.items = [.fill(PaintFill(color: RGB(0.8, 0.2, 0.2), area: Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.9, y: 0.9, width: 0.1, height: 0.1))))])))]
                paint.content = .paint(p)
            }
            paint.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try zoo.rasterMask(300, 12)))]))
            let d = PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.4, 0.8)))), name: "Fill"), paint])
            bad += everything(d, paint.id, zoo, "\(size.0) × \(size.1)", number: n)
            if let e = psd(d, zoo) { bad.append("\(size.0) × \(size.1): \(e)") }
        }
        ComposeOperationTests.report(bad, "failures at 30,000 px")
    }

    /// Selections with nothing in them, or nothing on the canvas, change no pixels.
    @Test func emptySelections() throws {
        let zoo = try ComposeZoo(.legacy)
        let size = CGSize(width: 72, height: 48)
        var bad: [String] = []
        let nothing: [(String, Mask)] = [("empty", Mask(base: 0)), ("off the canvas", DocumentSelection.rect(CGRect(x: 200, y: 200, width: 30, height: 30), canvas: size)),
                                         ("no size", DocumentSelection.rect(CGRect(x: 20, y: 20, width: 0, height: 0), canvas: size))]
        for c in try zoo.kinds() {
            let before = ZooPixels.shown(c.doc, DocumentRenderer(package: zoo.package))
            for (how, sel) in nothing {
                let ops: [(String, (inout PhotonDocument) throws -> Void)] = [
                    ("delete", { try DocumentSelection.clear(sel, layer: c.layer, in: &$0, package: zoo.package) }),
                    ("fill", { try DocumentSelection.paintFill(sel, color: .white, opacity: 1, layer: c.layer, in: &$0, package: zoo.package) }),
                    ("layer via cut", { try DocumentSelection.layerVia(cut: true, layer: c.layer, selection: sel, in: &$0, package: zoo.package) }),
                    ("stroke", { try DocumentSelection.paintFill(DocumentSelection.strokeArea(sel, width: 3, alignment: .center, canvas: size, package: zoo.package), color: .white, opacity: 1,
                                                                 layer: c.layer, in: &$0, package: zoo.package) }),
                ]
                for (name, op) in ops {
                    var d = c.doc
                    do { try op(&d) } catch { continue }
                    if let e = ComposeFuzzTests.unsound(d, zoo.package) { bad.append("\(c.name), \(how) ▸ \(name): \(e)") }
                    let w = ZooPixels.worst(before, ZooPixels.shown(d, DocumentRenderer(package: zoo.package)))
                    if w > 3 { bad.append("\(c.name), \(how) ▸ \(name): changed the picture by \(w)") }
                }
                #expect(throws: (any Error).self) {
                    try DocumentPixelMove.lift(c.layer, selection: sel, rest: .cut, in: c.doc, renderer: DocumentRenderer(package: zoo.package), package: zoo.package)
                }
            }
        }
        ComposeOperationTests.report(bad, "changes from a selection of nothing")
    }

    /// A 5,000 px brush on a small canvas paints it all, at every hardness, and draws in good time.
    @Test func hugeBrush() throws {
        let zoo = try ComposeZoo(.legacy)
        for hardness in [0.0, 0.5, 1.0] {
            let l = DocumentLayerOps.makePixelLayer(in: PhotonDocument(canvas: zoo.canvas))
            var d = PhotonDocument(canvas: zoo.canvas, layers: [l])
            let s = PaintOps.stroke([CGPoint(x: 30, y: 20), CGPoint(x: 40, y: 25)], layer: l, in: d, color: RGB(1, 0, 0), diameter: 5000, hardness: hardness, opacity: 1, flow: 1,
                                    spacing: nil, aliased: false, erase: false, clip: nil)
            PaintOps.append(.stroke(s), to: l.id, in: &d)
            let px = ZooPixels.shown(d, DocumentRenderer(package: zoo.package))
            #expect(stride(from: 0, to: px.count, by: 4).allSatisfy { px[$0] > 0.9 && px[$0 + 3] > 0.9 }, "hardness \(hardness)")
        }
    }
}
