import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Actions: recording History steps as commands, playing them back, storing them, batches; and
/// the Info panel's readouts.
struct DocActionTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let canvas = DocCanvas(width: 60, height: 40)

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Actions-\(UUID().uuidString).photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func start() -> PhotonDocument {
        var bg = DocLayer(.fill(FillContent(.solid(RGB(0.8, 0.2, 0.1)))), name: "Background")
        bg.isBackground = true
        var p = PaintContent(width: 60, height: 40, transform: .centred(in: canvas))
        p.items = [.fill(PaintFill(color: RGB(0, 0, 1), area: DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 20), canvas: CGSize(width: 60, height: 40))))]
        return PhotonDocument(canvas: canvas, layers: [bg, DocLayer(.paint(p), name: "Layer 1")])
    }

    /// Edits as the app makes them, each recorded like a History step.
    @Test func recordedStepsPlayBackToTheSameDocument() throws {
        let original = start()
        var doc = original
        var active: UUID? = doc.layers.last!.id
        var rec = DocActionRecorder()
        func step(_ label: String, _ body: (inout PhotonDocument) -> UUID?) {
            let before = doc, act = active
            let newActive = body(&doc)
            rec.record(label: label, before: before, after: doc, activeBefore: act)
            if let newActive { active = newActive }
        }
        // a Levels layer above the current one, then its settings, blend and opacity
        step("New Levels Layer") { d in DocumentLayerOps.insertNew(DocumentLayerOps.makeAdjustmentLayer(.levels, in: d), active: active, in: &d) }
        step("Levels") { d in
            d.update(active!) { l in
                if case .adjustment(.levels(var lv)) = l.content { lv.rgb.inBlack = 20; lv.rgb.gamma = 1.3; l.content = .adjustment(.levels(lv)) }
            }
            return nil
        }
        step("Blending Change") { d in d.update(active!) { $0.blend = .multiply; $0.opacity = 0.5 }; return nil }
        // the paint layer: select it, duplicate it, hide the copy
        let paintID = original.layers.last!.id
        active = paintID
        step("Duplicate Layer") { d in DocumentLayerOps.duplicate([paintID], in: &d).last }
        step("Hide Layer") { d in d.update(active!) { $0.visible = false }; return nil }
        // a style on the Background? no: a drop shadow on Layer 1, found by name
        active = paintID
        step("Layer Style") { d in d.update(paintID) { $0.styles = [.dropShadow(StyleShadow())] }; return nil }
        // document-wide: Image Size, Canvas Size, rotate
        step("Image Size") { d in d = DocumentOps.resizeImage(d, width: 30, height: 20); return nil }
        step("Canvas Size") { d in d = DocumentOps.resizeCanvas(d, width: 40, height: 30, anchor: .topLeft); return nil }
        step("Rotate Canvas") { d in d = DocumentOps.rotateCanvas(d, quarterTurns: 1); return nil }

        let action = DocAction(name: "Test", steps: rec.steps)
        #expect(!action.steps.contains { if case .unsupported = $0.command { return true }; return false }, "\(action.steps.map(\.title))")
        // the action survives being saved and loaded
        let url = TestImages.dir().appendingPathComponent("actions-\(UUID().uuidString).json")
        try DocActionStore.save([action], to: url)
        let loaded = try #require(DocActionStore.load(from: url).first)
        #expect(loaded == action)

        var ctx = DocActionContext(doc: original, active: original.layers.last!.id, package: package)
        try DocActionPlayer.play(loaded, &ctx)
        #expect(DocActionRecorder.equivalent(ctx.doc, doc))
        #expect(ctx.doc.canvas.width == 30 && ctx.doc.canvas.height == 40)
        // the same pixels too, each drawn from scratch (one on the other's cached layers rounds differently)
        let a = DocumentRenderer(package: package).render(ctx.doc, scale: 1), b = DocumentRenderer(package: package).render(doc, scale: 1)
        #expect(TestImages.pixels(a).p == TestImages.pixels(b).p)
    }

    @Test func selectingAnotherLayerIsRecordedByName() throws {
        let original = start()
        var rec = DocActionRecorder()
        var doc = original
        let bg = original.layers[0].id, l1 = original.layers[1].id
        var before = doc
        doc.update(l1) { $0.opacity = 0.4 }
        rec.record(label: "Opacity", before: before, after: doc, activeBefore: l1)
        before = doc
        doc.update(bg) { $0.content = .fill(FillContent(.solid(RGB(0, 1, 0)))) }
        rec.record(label: "Fill", before: before, after: doc, activeBefore: bg)
        #expect(rec.steps.map(\.command) == [
            .setLayer(.active, DocLayerPatch.between(original.layers[1], doc.layers[1])!),
            .selectLayer(.named("Background")),
            .setLayer(.active, DocLayerPatch.between(original.layers[0], doc.layers[0])!),
        ])
        // played on another document with the same layer names
        var other = start()
        other.update(other.layers[0].id) { $0.content = .fill(FillContent(.solid(RGB(1, 1, 1)))) }
        var ctx = DocActionContext(doc: other, active: other.layers[1].id)
        try DocActionPlayer.play(DocAction(name: "x", steps: rec.steps), &ctx)
        #expect(ctx.doc.layers[1].opacity == 0.4)
        guard case .fill(let f) = ctx.doc.layers[0].content, case .solid(let c) = f.kind else { Issue.record("not a fill"); return }
        #expect(c == RGB(0, 1, 0))
    }

    @Test func unrecognisedChangesAreKeptAsNotRecordable() {
        let a = start()
        var b = a
        b.guides = [DocGuide(vertical: true, position: 10)]
        var rec = DocActionRecorder()
        rec.record(label: "New Guide", before: a, after: b, activeBefore: nil)
        #expect(rec.steps.map(\.command) == [.unsupported("New Guide")])
    }

    @Test func flattenAndExportPlayOnAPackage() throws {
        let doc = start()
        var ctx = DocActionContext(doc: doc, package: package, exportFolder: TestImages.dir().appendingPathComponent("out-\(UUID().uuidString)"),
                                   exportName: "result")
        try DocActionPlayer.play(DocAction(name: "x", steps: [DocActionStep(.flatten), DocActionStep(.export(format: "png", quality: 90, longEdge: 30))]), &ctx)
        #expect(ctx.doc.layers.count == 1 && ctx.doc.layers[0].isBackground)
        let out = try #require(ctx.exported.first)
        #expect(out.lastPathComponent == "result.png")
        let img = try #require(CIImage(contentsOf: out))
        #expect(img.extent.width == 30 && img.extent.height == 20)
    }

    @Test func batchRunsAnActionOnAFolderOfPhotos() throws {
        let dir = TestImages.dir().appendingPathComponent("batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in ["a", "b"] {
            TestImages.write(TestImages.cgImage(32, 24) { x, y in (UInt8(x * 8), UInt8(y * 10), 90) }, to: dir.appendingPathComponent("\(n).png"))
        }
        let out = dir.appendingPathComponent("out")
        var bw = DocLayer(.adjustment(Adjustment.Kind.blackWhite.defaultAdjustment), name: "Black & White 1")
        bw.mask = LayerMask(Mask())
        let action = DocAction(name: "BW", steps: [DocActionStep(.addLayer(bw, place: .top)), DocActionStep(.imageSize(width: 16, height: nil, ppi: nil))])
        let inputs = DocActionBatch.inputs([dir])
        #expect(inputs.map(\.lastPathComponent) == ["a.png", "b.png"])
        let results = DocActionBatch.run(action, inputs: inputs, options: .init(folder: out, format: .jpeg, saveDocuments: true))
        #expect(results.allSatisfy { $0.error == nil }, "\(results.map(\.error))")
        #expect(results.flatMap(\.outputs).map(\.lastPathComponent).sorted() == ["a.jpg", "b.jpg"])
        let saved = try #require(results.first?.document)
        let d = try DocumentPackage(directory: saved).read()
        #expect(d.canvas.width == 16 && d.canvas.height == 12)
        #expect(d.layers.last?.name == "Black & White 1")
        // the export is grey (Black & White applied)
        let img = try #require(CIImage(contentsOf: results[0].outputs[0]))
        let px = TestImages.srgb8(img)
        let i = (6 * px.w + 8) * 4
        #expect(abs(Int(px.p[i]) - Int(px.p[i + 1])) <= 2 && abs(Int(px.p[i + 1]) - Int(px.p[i + 2])) <= 2)
    }

    @Test func storeFallsBackToTheDefaults() {
        let missing = TestImages.dir().appendingPathComponent("nope-\(UUID().uuidString).json")
        let a = DocActionStore.load(from: missing)
        #expect(!a.isEmpty)
        #expect(DocActionStore.find("gradient map", in: a)?.name == "Gradient Map")
    }

    // MARK: Info

    @Test func infoSamplesTheComposite() throws {
        let doc = PhotonDocument(canvas: canvas, layers: [
            DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red"),
        ])
        let s = try #require(DocInfo.sample(doc, renderer: renderer, at: CGPoint(x: 10, y: 10)))
        #expect(s.eightBit == (255, 0, 0) && s.alpha > 0.99)
        #expect(DocInfo.sample(doc, renderer: renderer, at: CGPoint(x: 70, y: 10)) == nil)
        // a 50% grey paint layer over the red: what's under the pointer, averaged 3×3
        var p = PaintContent(width: 60, height: 40, transform: .centred(in: canvas))
        p.items = [.fill(PaintFill(color: RGB(0.5, 0.5, 0.5), area: DocumentSelection.rect(CGRect(x: 30, y: 0, width: 30, height: 40), canvas: CGSize(width: 60, height: 40))))]
        let d2 = PhotonDocument(canvas: canvas, layers: doc.layers + [DocLayer(.paint(p))])
        let g = try #require(DocInfo.sample(d2, renderer: renderer, at: CGPoint(x: 45, y: 20), size: 3))
        #expect(abs(g.eightBit.r - 128) <= 1 && abs(g.eightBit.g - 128) <= 1)
        #expect(DocInfo.hsb(RGB(1, 0, 0)) == (0, 100, 100))
        #expect(DocInfo.hsb(RGB(0, 0.5, 1)) == (210, 100, 100))
        let lab = DocInfo.lab(RGB(1, 0, 0))
        #expect(abs(lab.l - 54) <= 1 && abs(lab.a - 81) <= 1 && abs(lab.b - 70) <= 1)
        #expect(DocInfo.lab(RGB(1, 1, 1)) == (100, 0, 0))
        #expect(DocInfo.format(300, perPixel: 1 / 300.0, unit: "in") == "1.00")
        #expect(DocInfo.format(12.4, perPixel: 1, unit: "px") == "12")
    }
}
