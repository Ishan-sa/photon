import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The History Brush: strokes that paint an earlier state's pixels back into a paint layer.
struct DocHistoryBrushTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let canvas = DocCanvas(width: 40, height: 40)

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("HistoryBrush-\(UUID().uuidString).photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    func fillAll(_ c: RGB) -> PaintItem { .fill(PaintFill(color: c, area: Mask(base: 1))) }

    /// A document with one paint layer (filled red) — the "earlier" state.
    func start() -> (PhotonDocument, UUID) {
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        p.items = [fillAll(RGB(1, 0, 0))]
        let l = DocLayer(.paint(p), name: "Layer 1")
        return (PhotonDocument(canvas: canvas, layers: [l]), l.id)
    }

    @Test func restoresPixelsFromAnEarlierState() throws {
        let (earlier, id) = start()
        var now = earlier
        PaintOps.append(fillAll(RGB(0, 0, 1)), to: id, in: &now)          // painted over in blue
        #expect(px(renderer.render(now, scale: 1), 20, 20) == (0, 0, 255, 255))

        let target = try DocHistoryBrush.target(active: id, current: now, source: earlier)
        #expect(target == .layer(id))
        let asset = try DocHistoryBrush.freezeSource(for: target, current: now, source: earlier, renderer: renderer)
        let l = now.layer(id)!
        let s = DocHistoryBrush.stroke([CGPoint(x: 2, y: 20), CGPoint(x: 38, y: 20)], layer: l, in: now, source: asset,
                                       diameter: 12, hardness: 1, opacity: 1, flow: 1, spacing: nil, clip: nil)
        PaintOps.append(.stroke(s), to: id, in: &now)
        let out = renderer.render(now, scale: 1)
        #expect(px(out, 20, 20) == (255, 0, 0, 255))         // back to the earlier red under the stroke
        #expect(px(out, 20, 3) == (0, 0, 255, 255))          // still blue away from it
        // the frozen raster is kept by the package (garbage collection keeps it)
        #expect(now.referencedFiles.contains(asset))
        // and it survives a save and reload
        let data = try DocumentPackage.encode(now)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: data)
        #expect(back == now)
    }

    @Test func restoresTransparencyAndRespectsTheSelectionClip() throws {
        // earlier: an empty layer; now: filled green; the brush brings transparency back, but only
        // inside the selection (the left half)
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        p.items = []
        let l = DocLayer(.paint(p), name: "Layer 1")
        let earlier = PhotonDocument(canvas: canvas, layers: [l])
        var now = earlier
        PaintOps.append(fillAll(RGB(0, 1, 0)), to: l.id, in: &now)
        let asset = try DocHistoryBrush.freezeSource(for: .layer(l.id), current: now, source: earlier, renderer: renderer)
        let clip = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 40), canvas: CGSize(width: 40, height: 40))
        let s = DocHistoryBrush.stroke([CGPoint(x: 2, y: 20), CGPoint(x: 38, y: 20)], layer: now.layer(l.id)!, in: now, source: asset,
                                       diameter: 14, hardness: 1, opacity: 1, flow: 1, spacing: nil, clip: clip)
        PaintOps.append(.stroke(s), to: l.id, in: &now)
        let out = renderer.render(now, scale: 1)
        #expect(px(out, 8, 20).3 == 0)                         // erased back to transparent in the selection
        #expect(px(out, 32, 20) == (0, 255, 0, 255))           // untouched outside it
    }

    @Test func otherLayerKindsPaintTheCompositeOnANewLayer() throws {
        // a colour fill layer that later turned blue: the brush makes a new layer from the old composite
        let earlier = PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Fill")])
        var now = earlier
        now.update(earlier.layers[0].id) { $0.content = .fill(FillContent(.solid(RGB(0, 0, 1)))) }
        let target = try DocHistoryBrush.target(active: now.layers[0].id, current: now, source: earlier)
        #expect(target == .newLayer)
        let asset = try DocHistoryBrush.freezeSource(for: target, current: now, source: earlier, renderer: renderer)
        let id = DocHistoryBrush.insertLayer(in: &now)
        #expect(now.layers.last?.id == id && now.layers.last?.name == "History Brush")
        let s = DocHistoryBrush.stroke([CGPoint(x: 20, y: 2), CGPoint(x: 20, y: 38)], layer: now.layer(id)!, in: now, source: asset,
                                       diameter: 10, hardness: 1, opacity: 1, flow: 1, spacing: nil, clip: nil)
        PaintOps.append(.stroke(s), to: id, in: &now)
        let out = renderer.render(now, scale: 1)
        #expect(px(out, 20, 20) == (255, 0, 0, 255))
        #expect(px(out, 3, 20) == (0, 0, 255, 255))
        // with that layer active, the next stroke keeps painting it from the composite
        #expect(try DocHistoryBrush.target(active: id, current: now, source: earlier) == .composite(id))
    }

    @Test func refusesWhenTheLayerDidNotExist() throws {
        let (earlier, _) = start()
        var now = earlier
        var p = PaintContent(width: 40, height: 40, transform: .centred(in: canvas))
        p.items = [fillAll(RGB(0, 1, 0))]
        let added = DocLayer(.paint(p), name: "Layer 2")
        now.layers.append(added)
        #expect(throws: DocHistoryBrush.Refusal.noCorrespondingLayer) {
            try DocHistoryBrush.target(active: added.id, current: now, source: earlier)
        }
    }
}
