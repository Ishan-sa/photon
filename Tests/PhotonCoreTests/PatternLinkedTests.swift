import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Pattern fills, linked smart objects and nested (Convert to Smart Object) documents.
struct PatternLinkedTests {
    let dir: URL
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        dir = TestImages.dir()
        package = DocumentPackage(directory: dir.appendingPathComponent("Test.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin.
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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int = 3) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && a.3 >= 250
    }

    static let red = (255, 0, 0), green = (0, 255, 0), blue = (0, 0, 255), white = (255, 255, 255)

    /// An 8×8 tile: red top-left quadrant, green top-right, blue bottom-left, white bottom-right.
    func quadrantPattern(scale: Double = 100, angle: Double = 0) throws -> PatternFill {
        let tile = TestImages.cgImage(8, 8) { x, y in
            switch (x < 4, y < 4) {
            case (true, true): (255, 0, 0)
            case (false, true): (0, 255, 0)
            case (true, false): (0, 0, 255)
            case (false, false): (255, 255, 255)
            }
        }
        let asset = try package.addAsset(image: tile, format: .legacy)
        var p = PatternFill(patternID: "test-quadrants", name: "Quadrants", assetID: asset)
        p.scale = scale; p.angle = angle
        return p
    }

    func patternDoc(_ p: PatternFill, _ w: Int = 32, _ h: Int = 32) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: [DocLayer(.fill(FillContent(.pattern(p))), name: "Pattern Fill 1")])
    }

    // MARK: Patterns

    @Test func patternTilesFromTheTopLeftAt100Percent() throws {
        let out = renderer.render(patternDoc(try quadrantPattern()), scale: 1)
        #expect(near(px(out, 1, 1), Self.red), "\(px(out, 1, 1))")
        #expect(near(px(out, 5, 1), Self.green), "\(px(out, 5, 1))")
        #expect(near(px(out, 1, 5), Self.blue), "\(px(out, 1, 5))")
        #expect(near(px(out, 6, 6), Self.white), "\(px(out, 6, 6))")
        // it repeats every 8 px both ways
        #expect(near(px(out, 9, 1), Self.red) && near(px(out, 13, 9), Self.green) && near(px(out, 17, 21), Self.blue), "\(px(out, 17, 21))")
    }

    @Test func patternScaleEnlargesTheTile() throws {
        let out = renderer.render(patternDoc(try quadrantPattern(scale: 200)), scale: 1)
        #expect(near(px(out, 3, 3), Self.red), "\(px(out, 3, 3))")
        #expect(near(px(out, 11, 3), Self.green), "\(px(out, 11, 3))")
        #expect(near(px(out, 3, 12), Self.blue), "\(px(out, 3, 12))")
        #expect(near(px(out, 19, 3), Self.red), "\(px(out, 19, 3))")       // next tile at 16 px
        // and the render scale follows: at 50% the 200% pattern repeats every 8 output px
        let half = renderer.render(patternDoc(try quadrantPattern(scale: 200)), scale: 0.5)
        #expect(near(px(half, 1, 1), Self.red) && near(px(half, 5, 1), Self.green), "\(px(half, 5, 1))")
    }

    @Test func patternAngleTurnsItCounterClockwise() throws {
        // 90° counter-clockwise: the tile's right edge points up, so canvas (x, y) shows tile (-y, x)
        let out = renderer.render(patternDoc(try quadrantPattern(angle: 90)), scale: 1)
        #expect(near(px(out, 1, 1), Self.green), "\(px(out, 1, 1))")        // tile (6, 1)
        #expect(near(px(out, 1, 5), Self.red), "\(px(out, 1, 5))")          // tile (2, 1)
        #expect(near(px(out, 5, 1), Self.white), "\(px(out, 5, 1))")        // tile (6, 5)
        #expect(near(px(out, 5, 5), Self.blue), "\(px(out, 5, 5))")         // tile (2, 5)
    }

    @Test func patternOffsetAndSnapToOrigin() throws {
        var p = try quadrantPattern()
        p.offsetX = 4
        var out = renderer.render(patternDoc(p), scale: 1)
        #expect(near(px(out, 1, 1), Self.green), "\(px(out, 1, 1))")        // shifted half a tile right
        p.snapToOrigin()
        out = renderer.render(patternDoc(p), scale: 1)
        #expect(near(px(out, 1, 1), Self.red))
    }

    @Test func builtInPatternsAreSeamlessAndStable() throws {
        for b in BuiltInPattern.allCases {
            let t = try #require(b.makeTile(), "\(b)")
            #expect(t.width == t.height && t.width >= 16)
        }
        // the same pixels every time (procedural, seeded)
        let a = try #require(BuiltInPattern.noise.makeTile()), b = try #require(BuiltInPattern.noise.makeTile())
        #expect(a.dataProvider?.data as Data? == b.dataProvider?.data as Data?)
        let out = renderer.render(patternDoc(PatternFill(.checker)), scale: 1)
        // checker: 16 px cells, grey then white
        #expect(near(px(out, 2, 2), (204, 204, 204)) && near(px(out, 18, 2), Self.white), "\(px(out, 2, 2))")
    }

    @Test func patternFillOnAPaintLayerAndPatternCodecAndAssets() throws {
        let p = try quadrantPattern()
        var paint = PaintContent(width: 16, height: 16, transform: LayerTransform(x: 8, y: 8))
        paint.items = [.fill(PaintFill(color: .black, area: Mask(), opacity: 1, pattern: p))]
        var doc = PhotonDocument(canvas: DocCanvas(width: 16, height: 16), layers: [DocLayer(.paint(paint), name: "Layer 1")])
        let out = renderer.render(doc, scale: 1)
        #expect(near(px(out, 1, 1), Self.red) && near(px(out, 5, 1), Self.green), "\(px(out, 5, 1))")
        // codec: the pattern survives a round trip; the asset is kept by garbage collection
        let back = try JSONDecoder().decode(PhotonDocument.self, from: try DocumentPackage.encode(doc))
        #expect(back == doc)
        #expect(doc.referencedFiles.contains(p.assetID!))
        // a fill layer's pattern too
        doc.layers.append(DocLayer(.fill(FillContent(.pattern(p)))))
        #expect(doc.patterns.count == 2)
        #expect(DocLayer(.fill(FillContent(.pattern(p)))).name == "Pattern Fill")
    }

    @Test func libraryDefinesFindsAndEmbedsPatterns() throws {
        let lib = PatternLibrary(folder: dir.appendingPathComponent("Patterns"))
        let e = try lib.add(name: "Bricks", image: TestImages.cgImage(6, 4) { _, _ in (200, 80, 40) })
        #expect(lib.entries.map(\.name) == ["Bricks"])
        let found = try #require(lib.find("bricks"))
        #expect(found.patternID == e.id)
        #expect(lib.find("stripes")?.patternID == BuiltInPattern.stripes.id)
        let embedded = try lib.embed(found, into: package)
        #expect(embedded.assetID == "pattern-\(e.id).png")
        #expect(FileManager.default.fileExists(atPath: package.assetURL(embedded.assetID!).path))
        // the document renders from its own copy once the library entry is gone
        try lib.remove(e.id)
        PatternTiles.invalidate()
        #expect(PatternTiles.tile(embedded, assets: package.assetsDirectory, library: lib)?.width == 6)
        #expect(lib.all.count == BuiltInPattern.allCases.count)
    }

    // MARK: Linked smart objects

    func writePNG(_ url: URL, _ w: Int, _ h: Int, _ rgb: (UInt8, UInt8, UInt8)) throws {
        try DocumentPackage.writePNG(TestImages.cgImage(w, h) { _, _ in rgb }, to: url)
    }

    @Test func linkedLayerResolvesTheFileOnDiskAndSeesChanges() throws {
        let file = dir.appendingPathComponent("linked.png")
        try writePNG(file, 20, 10, (255, 0, 0))
        let canvas = DocCanvas(width: 20, height: 10)
        let layer = try LinkedAssets.linkedLayer(for: file, canvas: canvas)
        guard case .image(let i) = layer.content else { Issue.record("not an image layer"); return }
        #expect(i.linkedPath == file.path && i.assetID == file.path && i.pixelWidth == 20 && i.pixelHeight == 10)
        #expect(package.assetURL(i.assetID) == file)          // everything reading the asset reads the linked file
        #expect(!FileManager.default.fileExists(atPath: package.assetsDirectory.appendingPathComponent("linked.png").path))
        var doc = PhotonDocument(canvas: canvas, layers: [layer])
        #expect(LinkedAssets.state(i, package: package) == .linked)
        #expect(near(px(renderer.render(doc, scale: 1), 5, 5), Self.red))

        // the file changes on disk: modified, then updated (new size too)
        Thread.sleep(forTimeInterval: 0.05)
        try writePNG(file, 40, 20, (0, 0, 255))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        #expect(LinkedAssets.states(doc, package: package)[layer.id] == .modified)
        let changed = LinkedAssets.update(&doc, package: package)
        #expect(changed == [layer.id])
        guard case .image(let j)? = doc.layer(layer.id)?.content else { return }
        #expect(j.pixelWidth == 40 && j.pixelHeight == 20)
        #expect(LinkedAssets.state(j, package: package) == .linked)
        #expect(near(px(renderer.render(doc, scale: 1), 5, 5), Self.blue), "\(px(renderer.render(doc, scale: 1), 5, 5))")

        // missing: a state, and the layer renders nothing
        try FileManager.default.removeItem(at: file)
        #expect(LinkedAssets.state(j, package: package) == .missing)
        #expect(LinkedAssets.update(&doc, package: package).isEmpty)
    }

    @Test func embedRelinkAndConvertToLinked() throws {
        let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.png")
        try writePNG(a, 10, 10, (255, 0, 0))
        try writePNG(b, 12, 12, (0, 255, 0))
        let canvas = DocCanvas(width: 10, height: 10)
        let layer = try LinkedAssets.linkedLayer(for: a, canvas: canvas)
        var doc = PhotonDocument(canvas: canvas, layers: [layer])

        try LinkedAssets.relink(layer.id, to: b, in: &doc, package: package)
        guard case .image(let r)? = doc.layer(layer.id)?.content else { return }
        #expect(r.linkedPath == b.path && r.pixelWidth == 12)
        #expect(near(px(renderer.render(doc, scale: 1), 5, 5), Self.green))

        try LinkedAssets.embed(layer.id, in: &doc, package: package)
        guard case .image(let e)? = doc.layer(layer.id)?.content else { return }
        #expect(e.linkedPath == nil && !e.assetID.hasPrefix("/"))
        #expect(FileManager.default.fileExists(atPath: package.assetURL(e.assetID).path))
        try FileManager.default.removeItem(at: b)                           // no longer needed
        #expect(near(px(renderer.render(doc, scale: 1), 5, 5), Self.green))
        #expect(LinkedAssets.state(e, package: package) == .embedded)

        let out = dir.appendingPathComponent("exported")
        try LinkedAssets.convertToLinked(layer.id, to: out, in: &doc, package: package)
        guard case .image(let l)? = doc.layer(layer.id)?.content else { return }
        #expect(l.linkedPath == out.appendingPathExtension("png").path)
        #expect(FileManager.default.fileExists(atPath: l.linkedPath!))
        #expect(LinkedAssets.state(l, package: package) == .linked)
    }

    // MARK: Nested smart objects

    @Test func nestedSmartObjectRendersTheInnerDocumentsComposite() throws {
        // a background, a half-opaque shape and a pattern fill clipped to it
        var shape = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 20)), live: nil,
                                                 fill: FillContent(.solid(RGB(0.2, 0.4, 0.9))), stroke: nil,
                                                 transform: LayerTransform(x: 30, y: 25, rotation: 20))), name: "Box")
        shape.opacity = 0.7
        var pat = DocLayer(.fill(FillContent(.pattern(PatternFill(.stripes)))), name: "Stripes")
        pat.clipped = true
        pat.blend = .multiply
        let bg = DocLayer(.fill(FillContent(.solid(RGB(1, 0.9, 0.8)))), name: "Paper")
        var doc = PhotonDocument(canvas: DocCanvas(width: 64, height: 48), layers: [bg, shape, pat])
        let before = renderer.render(doc, scale: 1)

        let ids = [shape.id, pat.id]
        let so = try #require(try LinkedAssets.convertToSmartObject(ids, in: &doc, package: package))
        #expect(doc.layers.count == 2 && doc.layers[1].id == so && doc.layers[1].name == "Stripes")
        guard case .image(let i) = doc.layers[1].content else { Issue.record("not an image layer"); return }
        #expect(LinkedAssets.holdsDocument(i) && i.pixelWidth == 64 && i.pixelHeight == 48)
        let nested = DocumentPackage(directory: package.assetURL(i.assetID))
        let inner = try nested.read()
        #expect(inner.layers.map(\.name) == ["Box", "Stripes"])
        #expect(doc.referencedFiles.contains(i.assetID))

        // the parent renders the same picture, and the smart object alone is the inner composite
        let after = DocumentRenderer(package: package).render(doc, scale: 1)
        #expect(maxDiff(before, after) <= 2, "\(maxDiff(before, after))")
        let innerAlone = DocumentRenderer(package: nested).render(inner, scale: 1)
        let soAlone = DocumentRenderer(package: package).render(doc, layers: [so], scale: 1)
        #expect(maxDiff(innerAlone, soAlone) <= 2, "\(maxDiff(innerAlone, soAlone))")

        // editing the nested document (Edit Contents + save) shows up in the parent
        var edited = inner
        edited.layers.removeLast()
        Thread.sleep(forTimeInterval: 0.05)
        try nested.write(edited)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: nested.documentURL.path)
        #expect(LinkedAssets.state(i, package: package) == .modified)
        #expect(LinkedAssets.update(&doc, package: package) == [so])
        let updated = DocumentRenderer(package: package).render(doc, layers: [so], scale: 1)
        let expected = DocumentRenderer(package: nested).render(edited, scale: 1)
        #expect(maxDiff(updated, expected) <= 2)
        #expect(maxDiff(updated, soAlone) > 20)
    }

    @Test func nestingStopsAtALinkedLoop() throws {
        // a document that links itself renders without recursing forever
        try package.write(PhotonDocument(canvas: DocCanvas(width: 8, height: 8), layers: []))
        let l = try LinkedAssets.linkedLayer(for: package.directory, canvas: DocCanvas(width: 8, height: 8))
        let doc = PhotonDocument(canvas: DocCanvas(width: 8, height: 8), layers: [l])
        try package.write(doc)
        #expect(renderer.render(doc, scale: 1).extent.width == 8)
    }

    func maxDiff(_ a: CIImage, _ b: CIImage) -> Int {
        let p = TestImages.pixels(a), q = TestImages.pixels(b)
        guard p.p.count == q.p.count else { return Int.max }
        var m = 0
        for i in stride(from: 0, to: p.p.count, by: 4) {
            for c in 0..<4 {
                // compare in 8-bit encoded terms
                func enc(_ v: Float) -> Int { Int((pow(Double(min(max(v, 0), 1)), 1 / 2.2) * 255).rounded()) }
                m = max(m, abs(enc(p.p[i + c]) - enc(q.p[i + c])))
            }
        }
        return m
    }

    /// Settings that differ in one digit anywhere have fingerprints of their own (on macOS 26 only
    /// the first 80 bytes counted, and a layer's picture stayed when its Exposure changed).
    @Test func everySettingCountsInTheRenderCache() {
        let cache = DocumentRenderCache(), id = UUID()
        var all: [EditSettings] = [EditSettings()]
        for v in 1...3 {
            var e = EditSettings(); e.light.exposure = Double(v); all.append(e)
            e = EditSettings(); e.light.saturation = Double(v); all.append(e)
            e = EditSettings(); e.light.contrast = Double(v); all.append(e)
        }
        #expect(Set(all.map { cache.settingsHash(id, $0) }).count == all.count)
    }

    /// Camera Raw on a smart object made of layers: its settings develop the flattened picture, keep
    /// its transparency, and leave the layers inside as they are.
    @Test func cameraRawSettingsDevelopASmartObjectMadeOfLayers() throws {
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("cr-\(UUID().uuidString).photon"))
        try pkg.ensureFolders()
        var shape = DocLayer(.shape(ShapeGeometry.make(.rectangle(width: 20, height: 20, radii: [0, 0, 0, 0]), centre: CGPoint(x: 20, y: 20),
                                                       fill: FillContent(.solid(RGB(0.5, 0.25, 0.25))), stroke: nil)))
        shape.name = "Box"
        var d = PhotonDocument(canvas: DocCanvas(width: 40, height: 40, colorSpace: .displayP3, bitDepth: 16), layers: [shape])
        let id = try #require(try LinkedAssets.convertToSmartObject([shape.id], in: &d, package: pkg))
        let r = DocumentRenderer(package: pkg)
        func at(_ x: Int, _ y: Int) -> (Float, Float, Float, Float) {
            let t = TestImages.pixels(r.render(d, scale: 1)), i = (y * t.w + x) * 4
            return (t.p[i], t.p[i + 1], t.p[i + 2], t.p[i + 3])
        }
        let before = at(20, 20)
        var e = EditSettings(); e.light.exposure = 1
        let applied = d.applyCameraRaw(e, size: nil, to: id)
        #expect(applied)
        let after = at(20, 20)
        #expect(after.0 > before.0 * 1.3 && after.3 == 1, "one stop brighter: \(before) \(after)")
        #expect(at(3, 3).3 < 0.01, "still see-through outside the box")
        e.light.exposure = 0; e.light.saturation = -100
        d.applyCameraRaw(e, size: nil, to: id)
        let grey = at(20, 20)
        #expect(abs(grey.0 - grey.1) < 0.02)
        d.applyCameraRaw(EditSettings(), size: nil, to: id)
        let back = at(20, 20)
        #expect(abs(back.0 - before.0) < 0.003 && abs(back.1 - before.1) < 0.003, "the default settings change nothing: \(before) \(back)")
    }
}
