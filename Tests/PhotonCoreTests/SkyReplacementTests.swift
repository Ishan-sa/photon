import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Sky Replacement on a drawn scene whose true mask is known: a pale sky, a gabled house, a wire,
/// a thin antenna, a bare tree, and a white garage door as bright as the sky.
struct SkyReplacementTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer
    let library: SkyLibrary
    let folder: URL

    static let W = 1200, H = 800

    init() throws {
        folder = TestImages.dir()
        package = DocumentPackage(directory: folder.appendingPathComponent("Sky.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
        library = SkyLibrary(folder: folder.appendingPathComponent("Skies"), cache: folder.appendingPathComponent("Presets"))
        // a small sky of the "user's own", so tests don't draw full-size presets
        let mine = folder.appendingPathComponent("My photos", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        TestImages.write(TestImages.cgImage(900, 500) { x, y in (UInt8(40 + y / 8), UInt8(90 + y / 8), UInt8(200)) }, to: mine.appendingPathComponent("Deep Blue.png"))
        _ = try library.add([mine])
    }

    // MARK: The scene

    /// Draws the scene over `sky` (nil = transparent, for the true mask).
    static func draw(sky: CGColor?, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        func c(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        if let sky { ctx.setFillColor(sky); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
        // ground, house, roof
        ctx.setFillColor(c(0.32, 0.42, 0.22)); ctx.fill(CGRect(x: 0, y: 620, width: W, height: 180))
        ctx.setFillColor(c(0.55, 0.5, 0.45)); ctx.fill(CGRect(x: 380, y: 420, width: 420, height: 240))
        ctx.setFillColor(c(0.28, 0.27, 0.3)); ctx.addLines(between: [CGPoint(x: 340, y: 424), CGPoint(x: 590, y: 270), CGPoint(x: 840, y: 424)]); ctx.closePath(); ctx.fillPath()
        // a garage door as white as the sky, with panel lines
        ctx.setFillColor(c(0.95, 0.955, 0.96)); ctx.fill(CGRect(x: 420, y: 520, width: 170, height: 130))
        ctx.setStrokeColor(c(0.8, 0.8, 0.8)); ctx.setLineWidth(2)
        for y in stride(from: 540, to: 650, by: 16) { ctx.move(to: CGPoint(x: 420, y: y)); ctx.addLine(to: CGPoint(x: 590, y: y)) }
        ctx.strokePath()
        // a wire and an antenna
        ctx.setStrokeColor(c(0.08, 0.08, 0.08)); ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: 0, y: 90)); ctx.addLine(to: CGPoint(x: W, y: 190)); ctx.strokePath()
        ctx.setLineWidth(3); ctx.move(to: CGPoint(x: 640, y: 310)); ctx.addLine(to: CGPoint(x: 640, y: 210)); ctx.strokePath()
        // a bare tree
        ctx.setStrokeColor(c(0.2, 0.16, 0.1)); ctx.setLineCap(.round)
        var seed: UInt64 = 7
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
        func branch(_ p: CGPoint, _ angle: Double, _ length: Double, _ width: Double) {
            let q = CGPoint(x: p.x + sin(angle) * length, y: p.y - cos(angle) * length)
            ctx.setLineWidth(width); ctx.move(to: p); ctx.addLine(to: q); ctx.strokePath()
            guard width > 1.3 else { return }
            for side in [-1.0, 0.15, 1.0] { branch(q, angle + side * (0.35 + random() * 0.35), length * (0.68 + random() * 0.18), width * 0.64) }
        }
        branch(CGPoint(x: 1000, y: 640), 0, 110, 13)
        return ctx.makeImage()!
    }

    static let white = CGColor(srgbRed: 0.93, green: 0.94, blue: 0.95, alpha: 1)

    /// How much of each pixel the foreground covers.
    static let truth: [Float] = { CAImage(cgImage: draw(sky: nil)).alpha }()

    func document(bits: Int = 8, space: DocColorSpace = .sRGB) throws -> PhotonDocument {
        let id = try package.addAsset(image: Self.draw(sky: Self.white), format: .legacy)
        let canvas = DocCanvas(width: Self.W, height: Self.H, colorSpace: space, bitDepth: bits)
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: Self.W, pixelHeight: Self.H, transform: .centred(in: canvas))), name: "Background")
        l.isBackground = true
        return PhotonDocument(canvas: canvas, layers: [l])
    }

    var settings: SkySettings {
        var s = SkySettings(); s.sky = "mine:My photos/Deep Blue.png"; s.foregroundLighting = 0; s.edgeLighting = 0; s.colorAdjustment = 0
        return s
    }

    func run(_ s: SkySettings, _ d: PhotonDocument, strokes: [SkyStroke] = []) throws -> (PhotonDocument, UUID, SkyScene) {
        var o = d
        let r = try SkyReplacement.run(s, strokes: strokes, active: d.layers.last?.id, in: &o, renderer: renderer, library: library)
        return (o, r.layer, r.scene)
    }

    func pixels(_ d: PhotonDocument) -> CAImage {
        let img = renderer.render(d, scale: 1)
        return CAImage(ciImage: img, rect: img.extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    // MARK: The mask

    @Test func theMaskFollowsRoofWireAntennaAndBranches() throws {
        let d = try document()
        let m = try #require(SkyMatte.find(in: renderer.render(d, scale: 1)))
        #expect(m.width == Self.W && m.height == Self.H)
        func at(_ x: Int, _ y: Int) -> Float { Float(m.sky[y * Self.W + x]) / 255 }
        #expect(at(100, 300) > 0.99 && at(700, 100) > 0.99)                         // open sky
        #expect(at(590, 400) < 0.01 && at(500, 460) < 0.01 && at(200, 700) < 0.01)   // roof, wall, lawn
        #expect(at(500, 588) < 0.01 && at(560, 532) < 0.02)                         // the white garage door isn't sky
        #expect(at(640, 250) < 0.1)                                                 // the antenna is in front
        // over the upper part, against the truth
        var err: Float = 0, worst: Float = 0, n: Float = 0
        for y in 0..<560 { for x in 0..<Self.W {
            let e = abs(at(x, y) - (1 - Self.truth[y * Self.W + x]))
            err += e; n += 1; worst = max(worst, e)
        } }
        #expect(err / n < 0.006, "mean error \(err / n), worst \(worst)")
        // the wire is there along its whole length
        var kept = 0
        for x in stride(from: 20, to: Self.W - 20, by: 10) {
            let y = 90 + x * 100 / Self.W
            if (-2...2).contains(where: { at(x, y + $0) < 0.6 }) { kept += 1 }
        }
        #expect(kept > 110, "\(kept) of 116")
    }

    /// The result against the same scene drawn over the new sky: no rim of the old one.
    @Test func noPaleRimIsLeft() throws {
        let (d, _, scene) = try run(settings, try document())
        #expect(scene.hasSky)
        let got = pixels(d)
        var over: [Float] = []
        for y in 20..<600 { for x in 0..<Self.W {
            let i = y * Self.W + x, a = Self.truth[i]
            guard a > 0.05, a < 0.95 else { continue }                              // only the mixed pixels
            // what is in front here is dark: a pixel brighter than sky and front together is a halo
            over.append(max(got.rgb[i * 3] - 0.45, 0))
        } }
        #expect(over.count > 1000)
        over.sort()
        // (the last thousandth is the corner under the eaves, cut off by a branch: that sky is missed)
        let mean = over.reduce(0, +) / Float(over.count), most = over[over.count * 999 / 1000]
        #expect(most < 0.2 && mean < 0.002, "red up to \(most + 0.45) in mixed pixels, mean excess \(mean)")
    }

    @Test func aRoomHasNoSkyUnlessItsWindowsDo() throws {
        // nothing that could be sky: plain grey-brown
        let id = try package.addAsset(image: TestImages.cgImage(300, 200) { x, y in (UInt8(90 + x % 7), 70, UInt8(50 + y % 5)) }, format: .legacy)
        let canvas = DocCanvas(width: 300, height: 200)
        var d = PhotonDocument(canvas: canvas, layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 300, pixelHeight: 200, transform: .centred(in: canvas))))])
        #expect(throws: SkyReplacementError.noSky) { try SkyReplacement.run(settings, active: d.layers[0].id, in: &d, renderer: renderer, library: library) }
        // unless the Sky Brush says where it is
        let s = SkyStroke(stroke: BrushStroke(points: [CurvePoint(0.2, 0.2), CurvePoint(0.8, 0.2)], size: 0.2, hardness: 1), overlay: false)
        _ = try SkyReplacement.run(settings, strokes: [s], active: d.layers[0].id, in: &d, renderer: renderer, library: library)
        let p = pixels(d)
        #expect(p.pixel(150, 40).2 > 0.7 && p.pixel(150, 160).2 < 0.3)
    }

    // MARK: Settings

    @Test func shiftAndFadeEdge() throws {
        let scene = SkyScene.read(try document(), active: nil, renderer: renderer)
        func sum(_ f: (inout SkySettings) -> Void) -> (total: Double, soft: Int) {
            var s = settings; f(&s)
            let b = SelectionBitmap(scene.mask(s), width: Self.W, height: Self.H)
            return (b.pixels.reduce(0.0) { $0 + Double($1) }, b.pixels.filter { $0 > 25 && $0 < 230 }.count)
        }
        let base = sum { _ in }
        #expect(sum { $0.shiftEdge = 60 }.total > base.total && sum { $0.shiftEdge = -60 }.total < base.total)
        #expect(sum { $0.fadeEdge = 60 }.soft > base.soft * 2)
    }

    @Test func theBrushAddsAndRemovesAndOverlayFollowsThePicture() throws {
        let scene = SkyScene.read(try document(), active: nil, renderer: renderer)
        func at(_ x: Int, _ y: Int) -> Int { Int(scene.matte.sky[y * Self.W + x]) }
        let c = CGSize(width: Self.W, height: Self.H)
        func stroke(_ a: CGPoint, _ b: CGPoint, add: Bool, overlay: Bool) -> SkyStroke {
            SkyStroke(stroke: BrushStroke(points: [CurvePoint(a.x / c.width, a.y / c.height), CurvePoint(b.x / c.width, b.y / c.height)], size: 60 / c.width, hardness: 1), add: add, overlay: overlay)
        }
        // Normal takes the sky away under the brush; Undo (an empty list) brings it back
        scene.paint([stroke(CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 300), add: false, overlay: false)])
        #expect(at(150, 300) < 5 && at(150, 400) > 250)
        scene.paint([])
        #expect(at(150, 300) > 250)
        // Overlay starting on the garage door adds the door but not the wall beside it
        scene.paint([stroke(CGPoint(x: 480, y: 600), CGPoint(x: 660, y: 600), add: true, overlay: true)])
        #expect(at(500, 604) > 200 && at(640, 600) < 20)
    }

    @Test func placementScaleFlipAndMove() {
        let canvas = DocCanvas(width: 3000, height: 2000), size = CGSize(width: 6000, height: 3750)
        var s = SkySettings()
        let t = SkyReplacement.transform(size, bottom: 0.5, s, canvas: canvas)
        let b = t.bounds(content: size)
        #expect(b.minX <= 0 && b.maxX >= 3000 && b.minY <= 0 && b.maxY >= 1000)                 // covers the old sky
        #expect(b.maxY < 1200)                                                                  // with its horizon near the old one's
        s.scale = 200; s.flip = true; s.moveX = 0.1; s.moveY = -0.05
        let u = SkyReplacement.transform(size, bottom: 0.5, s, canvas: canvas)
        #expect(abs(u.scaleY / t.scaleY - 2) < 1e-9 && u.scaleX < 0 && abs(u.x - t.x - 300) < 1e-6)
        // a sky reaching the ground still gets covered
        #expect(SkyReplacement.transform(size, bottom: 1, SkySettings(), canvas: DocCanvas(width: 1000, height: 3000)).bounds(content: size).maxY >= 2999)
    }

    // MARK: Output

    @Test func newLayersMakesAnEditableGroup() throws {
        var s = settings
        s.brightness = 10; s.temperature = -20; s.foregroundLighting = 40; s.edgeLighting = 20; s.colorAdjustment = 50
        let start = try document()
        let (d, id, _) = try run(s, start)
        #expect(d.layers.count == 2 && d.layers[0] == start.layers[0])
        let g = try #require(d.layer(id))
        #expect(g.name == "Sky Replacement Group")
        #expect(g.children.map(\.name) == ["Foreground Edges", "Sky", "Sky Brightness", "Sky Temperature", "Foreground Lighting", "Edge Lighting", "Foreground Color"])
        let sky = g.children[1]
        guard case .image(let i) = sky.content else { Issue.record("the sky isn't a smart object"); return }
        #expect(i.originalName == "Deep Blue.png" && sky.mask?.linked == false && sky.mask?.enabled == true)
        #expect(g.children[2].clipped && g.children[3].clipped && g.children[4].blend == .multiply && g.children[4].mask != nil && g.children[6].mask != nil)
        // moving the sky layer moves the sky and not its mask
        var moved = d
        moved.update(sky.id) { $0.content.transform!.x += 40 }
        #expect(TestImages.pixels(renderer.maskImage(sky.id, in: moved, scale: 0.25)!).p == TestImages.pixels(renderer.maskImage(sky.id, in: d, scale: 0.25)!).p)
        // saved, cleaned and reopened: the same picture
        let want = pixels(d)
        let copy = try package.saveAs(to: folder.appendingPathComponent("Copy.photon"), d)
        let back = try copy.read()
        let img = DocumentRenderer(package: copy).render(back, scale: 1)
        let got = CAImage(ciImage: img, rect: img.extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        #expect(zip(want.rgb, got.rgb).allSatisfy { abs($0 - $1) < 0.012 })
        // a second one gets its own name
        let (e, id2, _) = try run(settings, d)
        #expect(e.layer(id2)?.name == "Sky Replacement Group 2" && e.layers.count == 3)       // above the first, not in it
    }

    @Test func duplicateLayerLooksTheSame() throws {
        var s = settings
        s.foregroundLighting = 30
        let start = try document()
        let a = pixels(try run(s, start).0)
        s.output = .duplicateLayer
        let (d, id, _) = try run(s, start)
        #expect(d.layers.count == 2 && d.layer(id)?.name == "Background copy")
        guard case .paint? = d.layer(id)?.content else { Issue.record("not a pixel layer"); return }
        #expect(zip(a.rgb, pixels(d).rgb).allSatisfy { abs($0 - $1) < 0.012 })
    }

    @Test func sixteenBitWideGamutDocumentsKeepTheirForeground() throws {
        let start = try document(bits: 16, space: .proPhotoRGB)
        let (d, id, _) = try run(settings, start)
        // the edge colours are stored at 16 bits in the document's profile
        guard case .paint(let p)? = d.layer(id)?.children.first?.content, let cg = package.bitmap(p.bitmapAssetID ?? "") else { Issue.record("no edges"); return }
        #expect(cg.bitsPerComponent == 16 && cg.colorSpace.flatMap(DocColorSpace.matching) == .proPhotoRGB)
        let a = pixels(start), b = pixels(d)
        for (x, y) in [(590, 400), (500, 460), (200, 700)] { #expect(abs(a.pixel(x, y).0 - b.pixel(x, y).0) < 0.006) }
    }

    // MARK: Walls the colour of the sky

    /// A pale house behind a tree, under a sky of just its colour: siding above, garden below.
    static func paleHouse(sky: CGFloat, wall: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        func g(_ v: CGFloat) -> CGColor { CGColor(srgbRed: v, green: v + 0.005, blue: v + 0.01, alpha: 1) }
        ctx.setFillColor(g(sky)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setFillColor(CGColor(srgbRed: 0.32, green: 0.42, blue: 0.22, alpha: 1)); ctx.fill(CGRect(x: 0, y: 620, width: W, height: 180))
        ctx.setFillColor(g(wall)); ctx.fill(CGRect(x: 500, y: 250, width: 700, height: 400))
        // a corner board and siding you can hardly see, a grey eave, two windows
        ctx.setFillColor(g(wall - 0.05)); ctx.fill(CGRect(x: 500, y: 250, width: 6, height: 400))
        ctx.setStrokeColor(g(wall - 0.03)); ctx.setLineWidth(1)
        for y in stride(from: 285, to: 650, by: 22) { ctx.move(to: CGPoint(x: 500, y: y)); ctx.addLine(to: CGPoint(x: 1200, y: y)) }
        ctx.strokePath()
        ctx.setFillColor(g(0.35)); ctx.fill(CGRect(x: 470, y: 232, width: 730, height: 22))
        for x in [600, 960] { ctx.fill(CGRect(x: x, y: 340, width: 110, height: 90)) }
        // the crown of a tree in front of the eave, sky and wall between its leaves
        var seed: UInt64 = 3
        func random() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.32, blue: 0.12, alpha: 1))
        for _ in 0..<900 { let a = random() * 6.283, r = random().squareRoot() * 150; ctx.fillEllipse(in: CGRect(x: 820 + cos(a) * r, y: 300 + sin(a) * r, width: 12 + random() * 10, height: 9 + random() * 8)) }
        ctx.fill(CGRect(x: 818, y: 420, width: 16, height: 240))
        return ctx.makeImage()!
    }

    /// The error nobody notices in time: a new sky on somebody's wall.
    @Test(arguments: [(0.93, 0.922), (0.93, 0.915), (0.90, 0.925), (0.985, 0.985)]) func aPaleWallIsNotSky(_ sky: Double, _ wall: Double) throws {
        let m = try #require(SkyMatte.find(in: CIImage(cgImage: Self.paleHouse(sky: sky, wall: wall))))
        func share(_ r: CGRect) -> Double {
            var s = 0.0, n = 0.0
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { s += Double(m.sky[y * Self.W + x]) / 255; n += 1 } }
            return s / n
        }
        #expect(share(CGRect(x: 20, y: 20, width: 1160, height: 120)) > 0.99, "the open sky")
        #expect(share(CGRect(x: 20, y: 200, width: 420, height: 400)) > 0.99, "beside the house")
        #expect(share(CGRect(x: 510, y: 262, width: 85, height: 350)) < 0.005, "the wall clear of the tree")
        #expect(share(CGRect(x: 720, y: 460, width: 90, height: 150)) < 0.005, "the wall under the tree")
        #expect(share(CGRect(x: 1080, y: 262, width: 115, height: 350)) < 0.005, "the wall right of it")
        #expect(m.leftOut >= 1)                                                      // and the dialog says there is something to look at
    }

    /// Sky that can't be told from a wall is left alone, and said.
    @Test func whatIsLeftOutIsSaid() throws {
        var m = SkyMatte(width: 1, height: 1, sky: [0], color: [1, 1, 1], bottom: 0, coverage: 0, edges: nil)
        #expect(m.leftOutNote == nil)
        m.leftOut = 1; #expect(m.leftOutNote == "1 area left out: paint it with the Sky Brush if it's sky.")
        m.leftOut = 3; #expect(m.leftOutNote == "3 areas left out: paint them with the Sky Brush if they're sky.")
        // a white bank beside a blue sky, cut off by a dark beam: cloud or wall
        let img = TestImages.cgImage(900, 600) { x, y in
            if y > 480 { return (70, 90, 50) }
            if (440..<475).contains(x) { return (40, 36, 34) }
            return x < 440 ? (UInt8(70 + y / 8), UInt8(130 + y / 10), 225) : (236, 238, 240)
        }
        let found = try #require(SkyMatte.find(in: CIImage(cgImage: img)))
        #expect(found.sky[200 * 900 + 200] > 250 && found.sky[200 * 900 + 700] < 5)
    }

    /// A window with the blue sky in it, in a wall that goes up out of the picture: no sky over it to give it away.
    @Test func aWindowWithTheSkyInItIsNotSky() throws {
        let img = TestImages.cgImage(1200, 800) { x, y in
            if y > 620 { return (70, 105, 50) }
            if x < 640 { return (UInt8(70 + y / 8), UInt8(130 + y / 10), 225) }
            if (640..<655).contains(x) { return (200, 198, 192) }                                                // the corner board
            if (860..<1000).contains(x), (90..<230).contains(y) {                                                // the window
                if x < 868 || x >= 992 || y < 98 || y >= 222 { return (60, 60, 62) }
                return (UInt8(78 + y / 8), UInt8(134 + y / 10), 218)
            }
            return y % 24 < 2 ? (222, 220, 212) : (240, 238, 230)                                                // siding
        }
        let m = try #require(SkyMatte.find(in: CIImage(cgImage: img)))
        #expect(m.sky[200 * 1200 + 300] > 250)
        #expect(m.sky[160 * 1200 + 930] < 5, "the window")
    }

    /// A picture without any sky in it has none.
    @Test func aLawnFromAboveHasNoSky() {
        var seed: UInt64 = 5
        let img = TestImages.cgImage(900, 600) { x, y in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let n = UInt8(seed >> 58)
            return (x / 60 + y / 45) % 3 == 0 ? (180 + n, 178 + n, 174 + n) : (60 + n, 90 + n, 40 + n)
        }
        #expect(SkyMatte.find(in: CIImage(cgImage: img)) == nil)
    }

    // MARK: The library

    @Test func presetsAreDrawnOnceAndAlikeEverywhere() throws {
        #expect(SkyPreset.all.count >= 12 && Set(SkyPreset.all.map(\.id)).count == SkyPreset.all.count)
        #expect(library.folders.prefix(3).map(\.name) == ["Blue Skies", "Spectacular", "Sunsets"])
        for p in SkyPreset.all {
            let px = TestImages.srgb8(p.image(width: 96, height: 60)).p
            #expect(px == TestImages.srgb8(p.image(width: 96, height: 60)).p)
            let mean = px.reduce(0) { $0 + Int($1) } / px.count
            #expect(mean > 50 && mean < 250, "\(p.id): \(mean)")
        }
        let blue = TestImages.srgb8(try #require(SkyPreset.named("Clear Blue")).image(width: 64, height: 40)).p
        #expect(blue[2] > blue[0] + 40)
        // the ones that pass for photographs come first, and are what the dialog starts with
        #expect(SkyPreset.all.prefix(3).map(\.name) == ["Clear Blue", "Wispy Blue", "Soft Overcast"])
        #expect(SkySettings().sky == "preset:clear-blue")
        let u = folder.appendingPathComponent("small.heic")
        try #require(SkyPreset.named("fair-weather")).write(to: u, width: 300, height: 188)
        #expect(CIImage(contentsOf: u)?.extent.size == CGSize(width: 300, height: 188))
    }

    @Test func importingAFolderOfOnesOwnSkies() throws {
        #expect(library.mine.map(\.name) == ["My photos"] && library.find("deep blue")?.id == "mine:My photos/Deep Blue.png")
        let src = folder.appendingPathComponent("Trip"), sub = src.appendingPathComponent("Evening")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for (u, v) in [(src.appendingPathComponent("a.jpg"), 90), (sub.appendingPathComponent("b.png"), 160)] {
            TestImages.write(TestImages.cgImage(40, 20) { _, _ in (UInt8(v), 100, 200) }, to: u, type: u.pathExtension == "jpg" ? .jpeg : .png)
        }
        try Data("not a picture".utf8).write(to: src.appendingPathComponent("notes.txt"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: src.path).sorted()
        #expect(try library.add([src]).map(\.name) == ["a", "b"])
        #expect(try library.add([src]).isEmpty)                                                 // the same files again: nothing new
        #expect(try FileManager.default.subpathsOfDirectory(atPath: src.path).sorted() == before)   // the originals are only read
        #expect(library.thumbnail(try #require(library.find("a")))?.width == 40)
        #expect(try library.add([sub.appendingPathComponent("b.png")]).first?.folder == SkyLibrary.myFolder)
        // damaged and missing files, empty folders and odd ids
        let bad = folder.appendingPathComponent("bad.jpg"); try Data("nope".utf8).write(to: bad)
        #expect(throws: SkyLibraryError.unreadable("bad.jpg")) { try library.add([bad]) }
        let empty = folder.appendingPathComponent("Empty"); try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: SkyLibraryError.nothingToImport("Empty")) { try library.add([empty]) }
        #expect(throws: SkyLibraryError.self) { try library.file(for: SkyItem(id: "mine:../../x.jpg", name: "x", folder: "..")) }
    }
}
