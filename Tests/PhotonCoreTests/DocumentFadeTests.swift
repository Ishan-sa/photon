import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Edit ▸ Fade…
struct DocumentFadeTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Fade.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func px(_ d: PhotonDocument, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let cg = renderer.cgImage(renderer.render(d, scale: 1), colorSpace: .sRGB)!
        let data = cg.dataProvider!.data! as Data
        let i = y * cg.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
    }

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    /// 40×40: a white Background fill and an empty pixel layer.
    func sample() -> (PhotonDocument, UUID) {
        let canvas = DocCanvas(width: 40, height: 40)
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        let p = DocLayer(.paint(PaintContent(width: 40, height: 40, transform: .centred(in: canvas))), name: "Layer 1")
        return (PhotonDocument(canvas: canvas, layers: [bg, p]), p.id)
    }

    func fill(_ c: RGB) -> PaintItem { .fill(PaintFill(color: c, area: DocumentSelection.all)) }

    @Test func aFillFadesOverWhatWasThere() {
        var (d, id) = sample()
        let before = d
        _ = PaintOps.append(fill(RGB(0, 0, 0)), to: id, in: &d)
        let t = DocumentFade.target(before: before, after: d)
        #expect(t == .paint(layer: id, item: 0))
        #expect(near(px(d, 5, 5), (0, 0, 0, 255)))
        DocumentFade.apply(t!, opacity: 0.5, mode: .normal, to: &d)
        // Photoshop: 50% black over white is 128 (on the sRGB numbers)
        #expect(near(px(d, 5, 5), (128, 128, 128, 255)), "\(px(d, 5, 5))")
        // a faded step can't be faded again
        #expect(DocumentFade.target(before: before, after: d) == nil)
    }

    @Test func modesBlendTheResultOntoTheEarlierPixels() {
        var (d, id) = sample()
        _ = PaintOps.append(fill(RGB(1, 0, 0)), to: id, in: &d)
        let before = d
        _ = PaintOps.append(fill(RGB(0, 0, 1)), to: id, in: &d)
        let t = DocumentFade.target(before: before, after: d)
        #expect(t == .paint(layer: id, item: 1))
        // blue faded in Multiply at 100% over red: red × blue = black
        DocumentFade.apply(t!, opacity: 1, mode: .multiply, to: &d)
        #expect(near(px(d, 5, 5), (0, 0, 0, 255)), "\(px(d, 5, 5))")
        // Screen: 1 − (1 − r)(1 − b) = magenta
        DocumentFade.apply(t!, opacity: 1, mode: .screen, to: &d)
        #expect(near(px(d, 5, 5), (255, 0, 255, 255)), "\(px(d, 5, 5))")
        // 100% Normal is no fade at all
        DocumentFade.apply(t!, opacity: 1, mode: .normal, to: &d)
        if case .paint(let p) = d.layer(id)?.content { #expect(p.items[1].fade == nil) }
    }

    @Test func aFadedEraserStrokeHalfErases() {
        var (d, id) = sample()
        _ = PaintOps.append(fill(RGB(1, 0, 0)), to: id, in: &d)
        let before = d
        let erase = PaintStroke(stroke: BrushStroke(points: [CurvePoint(0, 0.5), CurvePoint(1, 0.5)], size: 2, hardness: 1), color: .black, erase: true)
        _ = PaintOps.append(.stroke(erase), to: id, in: &d)
        let t = DocumentFade.target(before: before, after: d)
        DocumentFade.apply(t!, opacity: 0.5, mode: .normal, to: &d)
        let onlyLayer = renderer.cgImage(renderer.render(d, layers: [id], scale: 1), colorSpace: .sRGB)!
        let data = onlyLayer.dataProvider!.data! as Data
        let a = Int(data[20 * onlyLayer.bytesPerRow + 20 * 4 + 3])
        #expect(abs(a - 128) <= 3, "\(a)")
    }

    @Test func filtersAndAdjustmentsUseTheirOwnBlending() {
        var (d, id) = sample()
        let before = d
        d.update(id) { $0.filters.append(SmartFilter(.gaussianBlur, [:])) }
        let t = DocumentFade.target(before: before, after: d)
        #expect(t == .filter(layer: id, index: 0))
        DocumentFade.apply(t!, opacity: 0.4, mode: .luminosity, to: &d)
        #expect(d.layer(id)?.filters[0].opacity == 0.4 && d.layer(id)?.filters[0].blend == .luminosity)

        let b2 = d
        var adj = DocLayer(.adjustment(Adjustment.Kind.levels.defaultAdjustment), name: "Levels 1")
        adj.clipped = true
        d.insert(adj, above: id)
        let t2 = DocumentFade.target(before: b2, after: d)
        #expect(t2 == .adjustment(layer: adj.id))
        #expect(DocumentFade.target(before: b2, after: d, adjustmentLayers: false) == nil)
        DocumentFade.apply(t2!, opacity: 0.25, mode: .overlay, to: &d)
        #expect(d.layer(adj.id)?.opacity == 0.25 && d.layer(adj.id)?.blend == .overlay)
    }

    @Test func otherStepsCantBeFaded() {
        var (d, id) = sample()
        let before = d
        d.update(id) { $0.opacity = 0.5 }
        #expect(DocumentFade.target(before: before, after: d) == nil)
        var e = before
        e.layers.append(DocLayer(.fill(FillContent(.solid(.black)))))
        #expect(DocumentFade.target(before: before, after: e) == nil)
        #expect(DocumentFade.target(before: before, after: before) == nil)
    }

    @Test func fadesSurviveSaving() throws {
        var s = PaintStroke(stroke: BrushStroke(points: [CurvePoint(0, 0)], size: 0.1), color: .black)
        s.fade = PaintFade(opacity: 0.3, mode: .multiply)
        let back = try JSONDecoder().decode(PaintItem.self, from: JSONEncoder().encode(PaintItem.stroke(s)))
        #expect(back.fade == PaintFade(opacity: 0.3, mode: .multiply))
        var g = PaintGradient(gradient: GradientFill(), from: .zero, to: CGPoint(x: 1, y: 1))
        g.fade = PaintFade(opacity: 0.6)
        #expect(try JSONDecoder().decode(PaintItem.self, from: JSONEncoder().encode(PaintItem.gradient(g))).fade == PaintFade(opacity: 0.6))
    }
}
