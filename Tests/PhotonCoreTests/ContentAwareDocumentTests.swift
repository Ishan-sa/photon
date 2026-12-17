import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The content-aware features on a real document: results land where they should.
struct ContentAwareDocumentTests {
    func tempPackage() throws -> DocumentPackage {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ca-\(UUID().uuidString).photon")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("masks"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        return DocumentPackage(directory: dir)
    }

    /// Dark grainy ground with a white square at (20…44, 60…84) on a 240×200 canvas.
    func document(_ p: DocumentPackage) throws -> PhotonDocument {
        var img = ContentAwareTests.texture(240, 200, seed: 4)
        for i in 0..<img.count { for c in 0..<3 { img.rgb[i * 3 + c] = 0.2 + (img.rgb[i * 3 + c] - 0.5) * 0.15 } }
        for y in 60..<84 { for x in 20..<44 { let i = y * 240 + x; img.rgb[i * 3] = 1; img.rgb[i * 3 + 1] = 1; img.rgb[i * 3 + 2] = 1 } }
        let canvas = DocCanvas(width: 240, height: 200)
        let layer = try DocumentFactory.imageLayer(for: img.cgImage()!, name: "Photo", canvas: canvas, into: p)
        return PhotonDocument(canvas: canvas, layers: [layer])
    }

    func pixels(_ d: PhotonDocument, _ r: DocumentRenderer) -> CAImage {
        CAImage(ciImage: r.render(d, scale: 1), rect: CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height))
    }

    func mean(_ img: CAImage, _ rect: CGRect) -> Float {
        var s: Float = 0, n: Float = 0
        for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { s += img.rgb[(y * img.width + x) * 3]; n += 1 } }
        return s / n
    }

    @Test func contentAwareFillLandsOnAMaskedLayerOverTheHole() async throws {
        let p = try tempPackage()
        var d = try document(p)
        let r = DocumentRenderer(package: p)
        let sel = DocumentSelection.rect(CGRect(x: 16, y: 56, width: 32, height: 32), canvas: d.size)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
        let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: 400, composite: comp)
        #expect(plan.frame.box.contains(CGRect(x: 16, y: 56, width: 32, height: 32)))
        let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init())
        let id = try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .newLayer, active: d.layers[0].id, in: &d, renderer: r)
        #expect(d.layers.count == 2 && d.layers[1].id == id && d.layers[1].mask != nil)
        let out = pixels(d, r)
        #expect(mean(out, CGRect(x: 24, y: 64, width: 16, height: 16)) < 0.35, "the white square is filled over")
        #expect(abs(mean(out, CGRect(x: 160, y: 120, width: 20, height: 20)) - mean(pixels(try document(p), r), CGRect(x: 160, y: 120, width: 20, height: 20))) < 0.01)
        #expect(!plan.frame.box.contains(CGRect(x: 150, y: 100, width: 10, height: 10)), "worked on the selection's surroundings only")
    }

    @Test func duplicateLayerOutputBakesTheFill() async throws {
        let p = try tempPackage()
        var d = try document(p)
        let r = DocumentRenderer(package: p)
        let sel = DocumentSelection.rect(CGRect(x: 16, y: 56, width: 32, height: 32), canvas: d.size)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
        let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: 400, composite: comp)
        let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init())
        _ = try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .duplicateLayer, active: d.layers[0].id, in: &d, renderer: r)
        #expect(d.layers.count == 2 && d.layers[1].name == "Photo copy")
        d.update(d.layers[0].id) { $0.visible = false }
        #expect(mean(pixels(d, r), CGRect(x: 24, y: 64, width: 16, height: 16)) < 0.35)
    }

    @Test func patchAndRedEyeGoOnTheRetouchLayer() throws {
        let p = try tempPackage()
        var d = try document(p)
        let r = DocumentRenderer(package: p)
        let sel = DocumentSelection.rect(CGRect(x: 18, y: 58, width: 28, height: 28), canvas: d.size)
        let patch = try ContentAwarePatchOp.run(composite: ContentAwareDocument.composite(d, upTo: nil, renderer: r),
                                                selection: ContentAwareDocument.selectionImage(sel, doc: d, package: p),
                                                canvas: d.size, offset: CGPoint(x: 60, y: -40), options: .init())
        let id = try ContentAwareDocument.addRetouchPatch(patch, engine: "patch", active: d.layers[0].id, in: &d, package: p)
        guard case .adjustment(.retouch(let rt)) = d.layer(id)?.content else { Issue.record("no Retouch layer"); return }
        #expect(rt.fills.count == 1)
        #expect(mean(pixels(d, r), CGRect(x: 24, y: 64, width: 16, height: 16)) < 0.35, "patched from the dark ground")
    }

    @Test func contentAwareScaleMakesANewLayerAndHidesTheOriginal() throws {
        let p = try tempPackage()
        var d = try document(p)
        let r = DocumentRenderer(package: p)
        let orig = d.layers[0].id
        let new = try ContentAwareDocument.scaleLayer(orig, to: CGRect(x: 0, y: 0, width: 180, height: 200), in: &d, renderer: r)
        #expect(d.layer(orig)?.visible == false)
        #expect(d.layers.last?.id == new)
        let out = pixels(d, r)
        // the white square survives whole (it's the busy part); the right edge is now empty
        #expect(mean(out, CGRect(x: 24, y: 64, width: 14, height: 16)) > 0.8)
        let alpha = CAImage(ciImage: r.render(d, scale: 1), rect: CGRect(x: 0, y: 0, width: 240, height: 200)).alpha
        #expect(alpha[50 * 240 + 220] < 0.05 && alpha[50 * 240 + 40] > 0.95)
    }
}
