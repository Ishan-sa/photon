import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// An engine that takes a prompt and stays here: it paints the hole in a flat colour, another for
/// each result, and keeps what it was shown.
final class PaintingEngine: VariedInpaintEngine, TextToImageEngine, @unchecked Sendable {
    let id = "stub", name = "Stub", acceptsPrompt: Bool, needsExactSize = true, workingSize = 256, maxVariations = 4
    /// Red, green, blue and yellow, sRGB.
    static let colors: [(UInt8, UInt8, UInt8)] = [(220, 40, 40), (40, 200, 40), (40, 60, 220), (220, 210, 40)]
    private(set) var seen: [(image: CGImage, mask: CGImage, prompt: String?, count: Int)] = []
    private(set) var asked: [(prompt: String, width: Int, height: Int, count: Int)] = []
    /// Added to every pixel it gives back, as a service's own colour drift does.
    var drift = 0
    var delay: Duration = .zero
    var made = 0

    init(acceptsPrompt: Bool = true) { self.acceptsPrompt = acceptsPrompt }

    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage { try await inpaint(image: image, mask: mask, prompt: prompt, count: 1)[0] }
    func inpaint(image: CGImage, mask: CGImage, prompt: String?, count: Int) async throws -> [CGImage] {
        seen.append((image, mask, prompt, count))
        try await Task.sleep(for: delay)
        let pic = CAImage(cgImage: image), m = CAMask.from(cgImage: mask, width: image.width, height: image.height)
        return (0..<count).map { _ in
            let c = Self.colors[made % 4]
            made += 1
            return TestImages.cgImage(image.width, image.height) { x, y in
                let i = y * image.width + x
                if m[i] > 0.5 { return c }
                let v = (0..<3).map { UInt8(min(255, max(0, Int((pic.rgb[i * 3 + $0] * 255).rounded()) + drift))) }
                return (v[0], v[1], v[2])
            }
        }
    }
    func generate(prompt: String, width: Int, height: Int, count: Int) async throws -> [CGImage] {
        asked.append((prompt, width, height, count))
        return (0..<count).map { _ in let c = Self.colors[made % 4]; made += 1; return TestImages.cgImage(320, 200) { _, _ in c } }
    }
}

struct GenerativeDocumentTests {
    static let canvas = CGSize(width: 240, height: 160)

    func package() throws -> DocumentPackage {
        let p = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("gen-\(UUID().uuidString).photon"))
        try p.ensureFolders()
        return p
    }

    /// A soft ramp in a document of the given profile and depth.
    func document(_ p: DocumentPackage, space: DocColorSpace = .sRGB, bits: Int = 8, _ w: Int = 240, _ h: Int = 160) throws -> PhotonDocument {
        let c = DocCanvas(width: w, height: h, colorSpace: space, bitDepth: bits)
        let img = TestImages.cgImage(w, h) { x, y in (UInt8(60 + x * 120 / w), UInt8(70 + y * 100 / h), 120) }
        let own = try #require(DocumentPixels.cgImage(CIImage(cgImage: img), c.pixelFormat))
        return PhotonDocument(canvas: c, layers: [DocumentLayerOps.bitmapLayer(asset: try p.addAsset(image: own, format: c.pixelFormat), name: "Photo", canvas: c)])
    }

    /// The composite's sRGB numbers, 0…255, at full precision.
    func shot(_ d: PhotonDocument, _ p: DocumentPackage) -> CAImage {
        CAImage(ciImage: DocumentRenderer(package: p).render(d, scale: 1), rect: d.canvasRect, format: DocPixelFormat(space: .sRGB, bits: 16))
    }
    func near(_ p: (Float, Float, Float), _ c: (UInt8, UInt8, UInt8), _ tol: Float = 0.03) -> Bool {
        abs(p.0 - Float(c.0) / 255) < tol && abs(p.1 - Float(c.1) / 255) < tol && abs(p.2 - Float(c.2) / 255) < tol
    }

    let square = DocumentSelection.rect(CGRect(x: 100, y: 60, width: 40, height: 30), canvas: canvas)

    // MARK: Generative Fill

    @Test func fillsTheSelectionOnANewLayer() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine(), before = shot(d, p)
        let r = try await GenerativeDocument.fill(square, request: .init(engine: e, prompt: " a lamp ", count: 3), active: d.layers[0].id, in: d, renderer: DocumentRenderer(package: p))
        #expect(r.count == 3 && r.doc.layers.count == 2 && r.doc.layers[0] == d.layers[0], "the picture's own layer is as it was")
        let l = r.doc.layers[1]
        #expect(l.id == r.layer && l.isGenerative && l.kindLabel == "Generative Layer" && l.name == "a lamp" && l.mask != nil)
        #expect(l.generative?.variations.map(\.prompt) == ["a lamp", "a lamp", "a lamp"] && l.generative?.variations.map(\.engine) == ["stub", "stub", "stub"])
        #expect(l.variationIndex == 0 && e.seen.count == 1 && e.seen[0].prompt == "a lamp" && e.seen[0].count == 3)
        // in the selection the result, outside it the very same numbers
        let after = shot(r.doc, p)
        for y in 0..<160 { for x in 0..<240 {
            if x >= 100, x < 140, y >= 60, y < 90 {
                #expect(near(after.pixel(x, y), PaintingEngine.colors[0]), "\(x),\(y): \(after.pixel(x, y))")
            } else if after.pixel(x, y) != before.pixel(x, y) { Issue.record("changed at \(x),\(y)"); return }
        } }
        // the bitmap is only as big as the selection needs
        guard case .paint(let c) = l.content else { Issue.record("not pixels"); return }
        #expect(c.width < 70 && c.height < 60)
    }

    @Test func theEngineSeesTheSurroundingsAtItsOwnSize() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine()
        _ = try await GenerativeDocument.fill(square, request: .init(engine: e, count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        let s = try #require(e.seen.first)
        #expect(max(s.image.width, s.image.height) == 256 && s.prompt == nil && s.mask.width == s.image.width && s.mask.height == s.image.height)
        // 40 px of 128 selected: the mask covers that much, in the middle
        let m = CAMask.from(cgImage: s.mask, width: s.mask.width, height: s.mask.height)
        let b = try #require(CAMask.bounds(m, width: s.mask.width, height: s.mask.height))
        #expect(abs(b.width - 92) < 8 && abs(b.height - 72) < 8, "\(b)")
        #expect(abs(b.midX - 128) < 4)
    }

    @Test func aServicesColourDriftDoesNotShow() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine()
        e.drift = 14
        let r = try await GenerativeDocument.fill(square, request: .init(engine: e, count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        #expect(shot(r.doc, p).pixel(60, 60) == shot(d, p).pixel(60, 60))
        // the fill takes the correction measured round the hole
        let c = PaintingEngine.colors[0], v = shot(r.doc, p).pixel(120, 75)
        #expect(near(v, (c.0 - 14, c.1 - 14, c.2 - 14), 0.03), "\(v)")
    }

    @Test func aFeatheredSelectionBlendsAtItsEdge() async throws {
        let p = try package(), d = try document(p)
        let soft = TestImages.cgImage(240, 160) { x, _ in let v = UInt8(min(255, max(0, (x - 80) * 6))); return (v, v, v) }
        let sel = try DocumentSelection.frozenSelection(CIImage(cgImage: soft, options: [.colorSpace: NSNull()]), into: p)
        let r = try await GenerativeDocument.fill(sel, request: .init(engine: PaintingEngine(), count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        let a = shot(r.doc, p), b = shot(d, p), red = Float(220) / 255
        #expect(a.pixel(70, 50) == b.pixel(70, 50))
        #expect(a.pixel(100, 50).0 > b.pixel(100, 50).0 + 0.1 && a.pixel(100, 50).0 < red - 0.1)
        #expect(abs(a.pixel(200, 50).0 - red) < 0.03)
    }

    @Test(arguments: [(DocColorSpace.displayP3, 8), (.proPhotoRGB, 16), (.adobeRGB, 16), (.sRGB, 16)])
    func coloursAreRightInOtherProfilesAndDepths(_ space: DocColorSpace, _ bits: Int) async throws {
        let p = try package(), d = try document(p, space: space, bits: bits), e = PaintingEngine(), before = shot(d, p)
        let r = try await GenerativeDocument.fill(square, request: .init(engine: e, count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        let after = shot(r.doc, p)
        #expect(near(after.pixel(120, 75), PaintingEngine.colors[0]), "\(space) \(after.pixel(120, 75))")
        #expect(after.pixel(30, 30) == before.pixel(30, 30))
        // what the engine is shown is sRGB's own colours
        let shown = CAImage(cgImage: e.seen[0].image), want = before.pixel(Int(120), 40)
        let box = GenerativeWork.box(around: CGRect(x: 98, y: 58, width: 44, height: 34), in: d.canvasRect, engine: e)
        let k = CGFloat(shown.width) / box.width, got = shown.sample(Float((120.5 - box.minX) * k), Float((40.5 - box.minY) * k))
        #expect(abs(got.0 - want.0) < 0.02 && abs(got.1 - want.1) < 0.02 && abs(got.2 - want.2) < 0.02, "\(space) \(got) \(want)")
        let asset = try #require(p.bitmap(r.doc.layers[1].generative!.variations[0].assetID))
        #expect(asset.bitsPerComponent == bits)
    }

    @Test func aGrayscaleDocumentStaysGrey() async throws {
        let p = try package(), d = try document(p, space: .grayGamma22, bits: 8)
        let r = try await GenerativeDocument.fill(square, request: .init(engine: PaintingEngine(), count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        let v = shot(r.doc, p).pixel(120, 75)
        #expect(abs(v.0 - v.1) < 0.01 && abs(v.1 - v.2) < 0.01 && v.0 > 0.2 && v.0 < 0.6, "\(v)")
    }

    @Test func aBigAreaIsWorkedSmallerAndLandsInPlace() async throws {
        let p = try package(), d = try document(p, 4200, 2600)
        let sel = DocumentSelection.rect(CGRect(x: 1000, y: 500, width: 2000, height: 1500), canvas: d.size)
        let r = try await GenerativeDocument.fill(sel, request: .init(engine: PaintingEngine(), count: 1), active: nil, in: d, renderer: DocumentRenderer(package: p))
        guard case .paint(let c) = r.doc.layers[1].content else { return }
        #expect(c.transform.scaleX == 1 && c.transform.scaleY == 1 && c.width > 2000 && c.width < 2040)
        let a = shot(r.doc, p), b = shot(d, p)
        #expect(near(a.pixel(1002, 502), PaintingEngine.colors[0], 0.05) && near(a.pixel(2997, 1997), PaintingEngine.colors[0], 0.05))
        #expect(a.pixel(998, 1000) == b.pixel(998, 1000) && a.pixel(3002, 1000) == b.pixel(3002, 1000))
    }

    @Test func onThisMacWithoutAPrompt() async throws {
        let p = try package()
        var d = try document(p)
        // a dark blot to be rid of
        d.layers.append(DocLayer(.fill(FillContent(.solid(RGB(0, 0, 0)))), name: "Blot"))
        d.layers[1].mask = LayerMask(DocumentSelection.rect(CGRect(x: 110, y: 65, width: 20, height: 18), canvas: d.size), linked: true)
        let r = try await GenerativeDocument.fill(square, request: .init(engine: ContentAwareEngine(), count: 3), active: d.layers[1].id, in: d, renderer: DocumentRenderer(package: p))
        #expect(r.count == 3 && r.doc.layers[2].name == "Generative Fill" && r.doc.layers[2].variation?.prompt == nil)
        let clean = shot(try document(p), p).pixel(120, 74), v = shot(r.doc, p).pixel(120, 74)
        #expect(abs(v.0 - clean.0) < 0.12 && abs(v.1 - clean.1) < 0.12, "\(v) for \(clean)")
        // another answer each time
        let files = try r.doc.layers[2].generative!.variations.map { try Data(contentsOf: p.assetURL($0.assetID)) }
        #expect(Set(files).count == 3)
    }

    @Test func refusals() async throws {
        let p = try package(), d = try document(p), r = DocumentRenderer(package: p)
        await #expect(throws: GenerativeError.noPrompt("Content-Aware (no AI)")) { try await GenerativeDocument.fill(square, request: .init(engine: ContentAwareEngine(), prompt: "a lamp"), active: nil, in: d, renderer: r) }
        await #expect(throws: GenerativeError.noSelection) { try await GenerativeDocument.fill(Mask(base: 0), request: .init(engine: PaintingEngine()), active: nil, in: d, renderer: r) }
        await #expect(throws: GenerativeError.needsPrompt("Generate Image")) { try await GenerativeDocument.image("  ", size: d.size, engine: PaintingEngine(), active: nil, in: d, renderer: r) }
        await #expect(throws: GenerativeError.notGenerative("Photo")) { try await GenerativeDocument.more(d.layers[0].id, request: .init(engine: PaintingEngine()), in: d, renderer: r) }
        #expect(GenerativeError.mode("CMYK/8").localizedDescription.contains("CMYK/8"))
        for s in DocColorSpace.allCases + DocColorSpace.grays { #expect(GenerativeDocument.refusal(DocCanvas(width: 1, height: 1, colorSpace: s)) == nil) }
        for s in [DocColorSpace.workingCMYK, .lab] { #expect(GenerativeDocument.refusal(DocCanvas(width: 1, height: 1, colorSpace: s)) != nil) }
        // Indexed Color has no layers to put one on
        var flat = DocCanvas(width: 1, height: 1, colorSpace: .sRGB)
        flat.special = .indexed(ColorTable([PaletteColor(RGB(0, 0, 0))]))
        #expect(GenerativeDocument.refusal(flat) != nil)
        for id in ["edit.generativeFill", "edit.generateImage"] { #expect(!SpecialModes.allows(id, in: flat)) }
    }

    @Test func cancellingLeavesTheDocument() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine()
        e.delay = .seconds(600)
        let sel = square
        let t = Task { try await GenerativeDocument.fill(sel, request: .init(engine: e), active: nil, in: d, renderer: DocumentRenderer(package: p)) }
        for _ in 0..<1000 where e.seen.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.seen.count == 1)
        let start = ContinuousClock.now
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(ContinuousClock.now - start < .seconds(120))      // not the ten minutes it would take; other tests keep the threads busy
    }

    // MARK: Variations

    func filled(_ p: DocumentPackage, _ e: PaintingEngine = PaintingEngine(), count: Int = 3) async throws -> (PhotonDocument, UUID) {
        let d = try document(p)
        let r = try await GenerativeDocument.fill(square, request: .init(engine: e, prompt: "a lamp", count: count), active: nil, in: d, renderer: DocumentRenderer(package: p))
        return (r.doc, r.layer)
    }

    @Test func choosingAndDeleting() async throws {
        let p = try package()
        var (d, id) = try await filled(p)
        try GenerativeDocument.select(2, of: id, in: &d)
        #expect(d.layer(id)?.variationIndex == 2 && near(shot(d, p).pixel(120, 75), PaintingEngine.colors[2]))
        try GenerativeDocument.delete(2, of: id, in: &d)
        #expect(d.layer(id)?.variationIndex == 1 && d.layer(id)?.generative?.variations.count == 2)
        try GenerativeDocument.delete(0, of: id, in: &d)
        #expect(d.layer(id)?.variationIndex == 0 && near(shot(d, p).pixel(120, 75), PaintingEngine.colors[1]))
        #expect(throws: GenerativeError.lastVariation) { try GenerativeDocument.delete(0, of: id, in: &d) }
        #expect(throws: GenerativeError.noVariation(5)) { try GenerativeDocument.select(4, of: id, in: &d) }
    }

    @Test func moreJoinTheOthersWithAnotherPrompt() async throws {
        let p = try package(), e = PaintingEngine()
        let (d, id) = try await filled(p, e, count: 2)
        let r = try await GenerativeDocument.more(id, request: .init(engine: e, prompt: "a vase", count: 2), in: d, renderer: DocumentRenderer(package: p))
        let g = try #require(r.doc.layer(id)?.generative)
        #expect(g.variations.map(\.prompt) == ["a lamp", "a lamp", "a vase", "a vase"] && r.doc.layer(id)?.variationIndex == 2)
        // it works from what's under the layer, not from the last result
        let shown = CAImage(cgImage: e.seen[1].image)
        #expect(!near(shown.pixel(shown.width / 2, shown.height / 2), PaintingEngine.colors[0], 0.1))
        let a = shot(r.doc, p), b = shot(try document(p), p)
        #expect(near(a.pixel(101, 61), PaintingEngine.colors[2]) && near(a.pixel(138, 88), PaintingEngine.colors[2]))
        #expect(a.pixel(98, 58) == b.pixel(98, 58))
    }

    @Test func similarShowsTheEngineTheOneThatShows() async throws {
        let p = try package(), e = PaintingEngine()
        let (d, id) = try await filled(p, e, count: 1)
        _ = try await GenerativeDocument.more(id, request: .init(engine: e, prompt: "a lamp", count: 1), similar: true, in: d, renderer: DocumentRenderer(package: p))
        let shown = CAImage(cgImage: e.seen[1].image)
        #expect(near(shown.pixel(shown.width / 2, shown.height / 2), PaintingEngine.colors[0], 0.05))
        #expect(e.seen[1].prompt?.contains("a lamp") == true && e.seen[1].prompt?.contains("another version") == true)
        await #expect(throws: (any Error).self) { try await GenerativeDocument.more(id, request: .init(engine: ContentAwareEngine()), similar: true, in: d, renderer: DocumentRenderer(package: p)) }
    }

    @Test func moreFollowALayerThatWasMovedScaledAndTurned() async throws {
        let p = try package(), e = PaintingEngine()
        var (d, id) = try await filled(p, e, count: 1)
        d.update(id) { l in
            guard var t = l.content.transform else { return }
            t.x -= 40; t.y += 10; t.scaleX *= 1.5; t.scaleY *= 1.5; t.rotation = 30
            l.content.transform = t
        }
        let before = shot(d, p), bare = shot(try document(p), p)
        #expect(near(before.pixel(80, 85), PaintingEngine.colors[0]))
        let r = try await GenerativeDocument.more(id, request: .init(engine: e, count: 1), in: d, renderer: DocumentRenderer(package: p))
        let a = shot(r.doc, p)
        #expect(near(a.pixel(80, 85), PaintingEngine.colors[1], 0.05), "\(a.pixel(80, 85))")
        // the same outline, at the same place
        for y in stride(from: 0, to: 160, by: 3) { for x in stride(from: 0, to: 240, by: 3) {
            let was = near(before.pixel(x, y), PaintingEngine.colors[0], 0.02), outside = before.pixel(x, y) == bare.pixel(x, y)
            if was { #expect(near(a.pixel(x, y), PaintingEngine.colors[1], 0.06), "\(x),\(y) \(a.pixel(x, y))") }
            if outside, a.pixel(x, y) != before.pixel(x, y) { Issue.record("changed at \(x),\(y)"); return }
        } }
        // the engine saw the ramp turned with the layer, with nothing black in the corners
        let shown = CAImage(cgImage: e.seen[1].image)
        #expect(shown.rgb.min()! > 0.1)
    }

    @Test func aWarpedLayerRefuses() async throws {
        let p = try package()
        var (d, id) = try await filled(p, count: 1)
        d.update(id) { $0.content.transform?.distortion = [5, 0, 0, 0, 0, 8, 0, 0] }
        await #expect(throws: GenerativeError.bent("a lamp")) { try await GenerativeDocument.more(id, request: .init(engine: PaintingEngine()), in: d, renderer: DocumentRenderer(package: p)) }
    }

    @Test func whatComesBackLandsInADocumentThatMovedOn() async throws {
        let p = try package(), e = PaintingEngine(), r = DocumentRenderer(package: p)
        let d = try document(p)
        let made = try await GenerativeDocument.fill(square, request: .init(engine: e, count: 2), active: d.layers[0].id, in: d, renderer: r)
        #expect(GenerativeDocument.landing(made, from: d, in: d) == made.doc)
        // renamed while the engine worked: both are kept
        var now = d
        now.update(d.layers[0].id) { $0.name = "Sky" }
        let landed = try #require(GenerativeDocument.landing(made, from: d, in: now))
        #expect(landed.layers.map(\.name) == ["Sky", "Generative Fill"] && landed.layers[1] == made.doc.layers[1])
        var small = d
        small.canvas.width = 100
        #expect(GenerativeDocument.landing(made, from: d, in: small) == nil)

        // more variations, for a layer that lost one meanwhile and moved
        let more = try await GenerativeDocument.more(made.layer, request: .init(engine: e, count: 1), in: made.doc, renderer: r)
        now = made.doc
        try GenerativeDocument.delete(0, of: made.layer, in: &now)
        now.update(made.layer) { $0.opacity = 0.5 }
        let l = try #require(GenerativeDocument.landing(more, from: made.doc, in: now)?.layer(made.layer))
        #expect(l.generative?.variations.count == 2 && l.variationIndex == 1 && l.opacity == 0.5)
        now.remove(made.layer)
        #expect(GenerativeDocument.landing(more, from: made.doc, in: now) == nil)
    }

    @Test func rasterizedItIsAPixelLayer() async throws {
        let p = try package(), (d, id) = try await filled(p), before = shot(d, p)
        var r = d
        #expect(LayerRasterize.canRasterize(.layer, id, in: d) && !LayerRasterize.canRasterize(.layer, d.layers[0].id, in: d))
        try LayerRasterize.run(.layer, id, in: &r, renderer: DocumentRenderer(package: p))
        #expect(r.layer(id)?.isGenerative == false && r.layer(id)?.generative == nil && r.layer(id)?.kindLabel != "Generative Layer")
        let after = shot(r, p)
        for (x, y) in [(120, 75), (101, 61), (98, 58), (30, 30)] { #expect(near(after.pixel(x, y), (UInt8(before.pixel(x, y).0 * 255), UInt8(before.pixel(x, y).1 * 255), UInt8(before.pixel(x, y).2 * 255)), 0.01)) }
    }

    // MARK: Generative Expand

    @Test func theCropsEmptyPartsAreMade() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine(), r = DocumentRenderer(package: p), before = shot(d, p)
        let c = CropCommit(rect: CGRect(x: -60, y: 0, width: 360, height: 160), fill: .generativeExpand, generative: .init(engine: e, prompt: "more wall", count: 2))
        #expect(c.isSlow)
        let x = try await c.apply(to: d, renderer: r)
        let l = try #require(x.fillLayer.flatMap { x.doc.layer($0) })
        #expect(x.doc.canvas.width == 360 && l.generative?.kind == .expand && l.generative?.variations.count == 2 && l.name == "more wall" && l.mask != nil)
        let a = shot(x.doc, p)
        for pt in [(2, 2), (30, 80), (55, 150), (305, 80), (357, 157)] { #expect(near(a.pixel(pt.0, pt.1), PaintingEngine.colors[0]), "\(pt) \(a.pixel(pt.0, pt.1))") }
        // the picture itself, a few px in from its old edge, is as it was
        for pt in [(70, 10), (180, 80), (290, 150)] { #expect(a.pixel(pt.0, pt.1) == before.pixel(pt.0 - 60, pt.1), "\(pt)") }
        // the engine is shown the wall's colours where there's nothing yet, not black
        #expect(CAImage(cgImage: e.seen[0].image).rgb.min()! > 0.15)
        // inside the picture nothing is empty: no engine is asked
        let inside = try await CropCommit(rect: CGRect(x: 5, y: 5, width: 50, height: 50), fill: .generativeExpand, generative: .init(engine: e)).apply(to: d, renderer: r)
        #expect(inside.fillLayer == nil && inside.doc.canvas.width == 50 && e.seen.count == 1)
        await #expect(throws: GenerativeError.noEngine) { try await CropCommit(rect: CGRect(x: -5, y: 5, width: 50, height: 50), fill: .generativeExpand).apply(to: d, renderer: r) }
    }

    @Test func expandOnThisMacAndPastADocumentsTransparentEdge() async throws {
        let p = try package(), d = try document(p), r = DocumentRenderer(package: p)
        let x = try await CropCommit(rect: CGRect(x: 0, y: 0, width: 300, height: 160), angle: 4, fill: .generativeExpand,
                                     generative: .init(engine: ContentAwareEngine(), count: 2)).apply(to: d, renderer: r)
        #expect(x.fillLayer.flatMap { x.doc.layer($0) }?.generative?.variations.count == 2)
        #expect(shot(x.doc, p).alpha.min()! > 0.98, "every corner is filled")
    }

    @Test func aSavedCropFillStillOpens() throws {
        var s = CropSettings()
        s.fill = .generativeExpand
        #expect(try JSONDecoder().decode(CropSettings.self, from: JSONEncoder().encode(s)).fill == .generativeExpand)
        #expect(CropFill.allCases.map(\.label) == ["Background (default)", "Generative Expand", "Content-Aware Fill"])
    }

    // MARK: Keeping it

    @Test func savedReopenedAndTidied() async throws {
        let p = try package()
        let (d, id) = try await filled(p)
        try p.write(d)
        p.collectGarbage(keeping: d)
        let back = try p.read()
        #expect(back == d && back.layer(id)?.variationIndex == 0)
        for v in back.layer(id)!.generative!.variations { #expect(FileManager.default.fileExists(atPath: p.assetURL(v.assetID).path)) }
        // Save As takes them along
        let q = try p.saveAs(to: p.directory.deletingLastPathComponent().appendingPathComponent("gen-\(UUID().uuidString).photon"), d)
        for v in d.layer(id)!.generative!.variations { #expect(q.bitmap(v.assetID) != nil) }
    }

    @Test func documentsWithoutOneAreWrittenAsBefore() throws {
        let p = try package(), d = try document(p)
        #expect(!String(decoding: try DocumentPackage.encode(d), as: UTF8.self).contains("generative"))
        // and one from a later version, or damaged, still opens
        var j = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d.layers[0])) as? [String: Any])
        for odd: Any in ["x", ["kind": "hologram", "variations": [["assetID": "a.png", "more": 1], ["nothing": 2]]]] {
            j["generative"] = odd
            let l = try JSONDecoder().decode(DocLayer.self, from: JSONSerialization.data(withJSONObject: j))
            #expect(l.name == "Photo" && !l.isGenerative)
            if odd is [String: Any] { #expect(l.generative?.kind == .fill && l.generative?.variations.count == 1) }
        }
    }

    @Test func anotherDepthOrProfileKeepsEveryVariation() async throws {
        let p = try package()
        var (d, id) = try await filled(p)
        try DocumentMode.setBitDepth(&d, to: 16, package: p)
        try DocumentMode.setBitDepth(&d, to: 8, package: p)
        #expect(d.layer(id)?.isGenerative == true)
        var c = d
        try DocumentColorProfile.convert(&c, to: .displayP3, renderer: DocumentRenderer(package: p))
        #expect(c.layer(id)?.variationIndex == 0 && c.layer(id)?.generative?.variations.map(\.assetID) != d.layer(id)?.generative?.variations.map(\.assetID))
        var e = c
        try GenerativeDocument.select(1, of: id, in: &e)
        #expect(near(shot(e, p).pixel(120, 75), PaintingEngine.colors[1]))
    }

    @Test func inAPSDItIsAMaskedLayer() async throws {
        let p = try package()
        let (d, _) = try await filled(p)
        let (data, report) = try PSDExport.data(d, renderer: DocumentRenderer(package: p))
        #expect(report.pixels.contains("a lamp"), "the variations and the prompt stay behind, and the export says so")
        let q = try package(), back = try PSDImport.read(data: data, into: q).document
        #expect(back.layers.count == 2 && back.layers[1].name == "a lamp" && back.layers[1].mask != nil && !back.layers[1].isGenerative)
        guard case .paint = back.layers[1].content else { Issue.record("not pixels"); return }
        let a = shot(d, p), b = shot(back, q)
        for (x, y) in [(120, 75), (101, 61), (98, 58), (30, 30)] {
            let u = a.pixel(x, y), v = b.pixel(x, y)
            #expect(abs(u.0 - v.0) < 0.01 && abs(u.1 - v.1) < 0.01 && abs(u.2 - v.2) < 0.01, "\(x),\(y)")
        }
    }

    // MARK: Generate Image

    @Test func anImageFromWords() async throws {
        let p = try package(), d = try document(p), e = PaintingEngine()
        let r = try await GenerativeDocument.image("a red door", size: CGSize(width: 1, height: 1), count: 2, engine: e, active: nil, in: d, renderer: DocumentRenderer(package: p))
        let l = r.doc.layers[1]
        #expect(l.name == "a red door" && l.isGenerative && l.generative?.kind == .image && l.mask == nil && r.count == 2)
        #expect(e.asked[0].width == 160 && e.asked[0].height == 160 && e.asked[0].count == 2)
        // a square as high as the canvas, in the middle; the engine's 320 × 200 cut to 200 × 200
        guard case .paint(let c) = l.content else { return }
        #expect(c.width == 200 && c.height == 200)
        let a = shot(r.doc, p), b = shot(d, p)
        #expect(near(a.pixel(42, 2), PaintingEngine.colors[0]) && near(a.pixel(197, 157), PaintingEngine.colors[0]))
        #expect(a.pixel(38, 80) == b.pixel(38, 80))
        let m = try await GenerativeDocument.more(r.layer, request: .init(engine: e, prompt: "a blue door", count: 1), in: r.doc, renderer: DocumentRenderer(package: p))
        #expect(m.doc.layer(r.layer)?.generative?.variations.count == 3 && e.asked.count == 2 && e.seen.isEmpty)
        #expect(near(shot(m.doc, p).pixel(120, 80), PaintingEngine.colors[2]))
    }
}
