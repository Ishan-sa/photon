import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Apply Image.
struct ApplyImageTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("AI.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    typealias Px = (Int, Int) -> (Float, Float, Float)

    func layer(_ canvas: DocCanvas, _ name: String, alpha: ((Int, Int) -> Float)? = nil, _ f: Px) throws -> DocLayer {
        let w = canvas.width, h = canvas.height
        var im = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v = f(x, y), i = y * w + x
            im.rgb[i * 3] = v.0; im.rgb[i * 3 + 1] = v.1; im.rgb[i * 3 + 2] = v.2
            if let alpha { im.alpha[i] = alpha(x, y) }
        } }
        let id = try package.addAsset(image: try #require(im.cgImage(format: canvas.pixelFormat)), format: canvas.pixelFormat)
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: id)), name: name)
    }

    func numbers(_ d: PhotonDocument, only: UUID? = nil) -> CAImage {
        let img = only.map { renderer.render(d, layers: [$0], scale: 1) } ?? renderer.render(d, scale: 1)
        return CAImage(ciImage: img, rect: img.extent, format: DocPixelFormat(space: d.canvas.colorSpace, bits: 16))
    }

    func largest(_ a: CAImage, _ b: CAImage) -> Float { zip(a.rgb, b.rgb).map { abs($0 - $1) }.max() ?? 1 }

    static func photo(_ x: Int, _ y: Int) -> (Float, Float, Float) {
        let t = Float((x * 7 + y * 13) % 11) / 40
        return (0.35 + t + Float(x) / 300, 0.3 + t, 0.55 - t)
    }

    // MARK: Frequency separation

    /// The low layer is blurred, the high one is Apply Image of it into a copy, set to Linear Light:
    /// together they're the photo again.
    @Test(arguments: [(DocColorSpace.sRGB, 8), (.sRGB, 16), (.displayP3, 16), (.adobeRGB, 16), (.proPhotoRGB, 16)])
    func frequencySeparationGoesBackTogether(_ space: DocColorSpace, _ bits: Int) throws {
        let canvas = DocCanvas(width: 60, height: 40, colorSpace: space, bitDepth: bits)
        let photo = try layer(canvas, "Photo", Self.photo)
        let low = try layer(canvas, "Low") { x, y in (0.45 + Float(x) / 300, 0.42, 0.43) }
        let high = try layer(canvas, "High", Self.photo)
        let original = numbers(PhotonDocument(canvas: canvas, layers: [photo]))
        var d = PhotonDocument(canvas: canvas, layers: [low, high])
        var a = ApplyImage()
        a.source = .init(layer: low.id)
        if bits == 8 { a.blending = .subtract; a.scale = 2; a.offset = 128 } else { a.source.invert = true; a.blending = .add; a.scale = 2 }
        try a.apply(to: high.id, in: &d, renderer: renderer)
        d.update(high.id) { $0.blend = .linearLight }
        // Photoshop's 8-bit recipe is one level off at 128, and each layer rounds
        let off = largest(numbers(d), original)
        #expect(off < (bits == 8 ? 3.1 / 255 : 0.003), "\(space) \(bits)-bit: \(off)")
        #expect(d.layer(low.id) == low, "only the target changes")
    }

    // MARK: Modes

    /// Every mode gives what a layer in that mode over the target gives.
    @Test(arguments: [DocColorSpace.sRGB, .displayP3, .proPhotoRGB]) func blendsAsALayerInThatModeWould(_ space: DocColorSpace) throws {
        let canvas = DocCanvas(width: 30, height: 20, colorSpace: space, bitDepth: 16)
        let below = try layer(canvas, "Below", Self.photo)
        let top = try layer(canvas, "Top") { x, y in (Float(x) / 29, Float(y) / 19, 0.4) }
        let plain = (numbers(PhotonDocument(canvas: canvas, layers: [below])), numbers(PhotonDocument(canvas: canvas, layers: [top])))
        for b in ApplyImage.Blending.all {
            guard case .mode(let m) = b else { continue }
            var stacked = PhotonDocument(canvas: canvas, layers: [below, top])
            stacked.update(top.id) { $0.blend = m; $0.opacity = 0.6 }
            var d = PhotonDocument(canvas: canvas, layers: [below, top])
            var a = ApplyImage(); a.source = .init(layer: top.id); a.blending = b; a.opacity = 60
            try a.apply(to: below.id, in: &d, renderer: renderer)
            let got = numbers(d, only: below.id), want = numbers(stacked)
            // Hard Mix jumps from black to white where the two add up to 1: a value right on that edge may go either way
            let edge = m == .hardMix ? zip(plain.0.rgb, plain.1.rgb).map { abs($0 + $1 - 1) < 0.002 } : [Bool](repeating: false, count: got.rgb.count)
            #expect(edge.filter { $0 }.count < 20)
            let off = zip(zip(got.rgb, want.rgb), edge).map { $1 ? 0 : abs($0.0 - $0.1) }.max() ?? 1
            #expect(off < 0.004, "\(space) \(b.label): \(off)")
        }
    }

    @Test func addAndSubtractTakeScaleAndOffset() throws {
        let canvas = DocCanvas(width: 8, height: 8, bitDepth: 16)
        let t = try layer(canvas, "T") { _, _ in (0.6, 0.5, 0.2) }, s = try layer(canvas, "S") { _, _ in (0.2, 0.7, 0.1) }
        func run(_ b: ApplyImage.Blending, _ scale: Double, _ offset: Double) throws -> (Float, Float, Float) {
            var d = PhotonDocument(canvas: canvas, layers: [s, t])
            var a = ApplyImage(); a.source = .init(layer: s.id); a.blending = b; a.scale = scale; a.offset = offset
            try a.apply(to: t.id, in: &d, renderer: renderer)
            return numbers(d, only: t.id).pixel(4, 4)
        }
        func near(_ a: (Float, Float, Float), _ b: (Float, Float, Float)) -> Bool { abs(a.0 - b.0) < 0.003 && abs(a.1 - b.1) < 0.003 && abs(a.2 - b.2) < 0.003 }
        let add = try run(.add, 2, 51), sub = try run(.subtract, 1, 0), mid = try run(.subtract, 2, 127.5)
        #expect(near(add, (0.6, 0.8, 0.35)), "(t + s) / 2 + 0.2: \(add)")
        #expect(near(sub, (0.4, 0, 0.1)), "t − s, black at the least: \(sub)")
        #expect(near(mid, (0.7, 0.4, 0.55)), "(t − s) / 2 + 0.5: \(mid)")
    }

    // MARK: Channels

    @Test(arguments: [DocColorSpace.sRGB, .adobeRGB]) func channelsAreTheDocumentsOwnNumbers(_ space: DocColorSpace) throws {
        let canvas = DocCanvas(width: 10, height: 10, colorSpace: space, bitDepth: 16)
        let s = try layer(canvas, "S") { _, _ in (0.8, 0.4, 0.2) }, t = try layer(canvas, "T") { _, _ in (0.1, 0.1, 0.1) }
        for (c, v) in [(ApplyImage.Channel.red, Float(0.8)), (.green, 0.4), (.blue, 0.2)] {
            for invert in [false, true] {
                var d = PhotonDocument(canvas: canvas, layers: [s, t])
                var a = ApplyImage(); a.source = .init(layer: s.id, channel: c, invert: invert); a.blending = .mode(.normal)
                try a.apply(to: t.id, in: &d, renderer: renderer)
                let p = numbers(d, only: t.id).pixel(5, 5), want = invert ? 1 - v : v
                #expect(abs(p.0 - want) < 0.003 && abs(p.1 - want) < 0.003 && abs(p.2 - want) < 0.003, "\(space) \(c.label) \(invert): \(p)")
            }
        }
    }

    @Test func maskSelectionAndSavedChannelLimitIt() throws {
        let canvas = DocCanvas(width: 40, height: 10, bitDepth: 16)
        let s = try layer(canvas, "S") { _, _ in (1, 1, 1) }, t = try layer(canvas, "T") { _, _ in (0, 0, 0) }
        var d = PhotonDocument(canvas: canvas, layers: [s, t])
        let left = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 20, height: 10), canvas: d.size)
        d.savedSelections = [NamedSelection(name: "Left", mask: left)]
        let saved = d.savedSelections[0].id
        var a = ApplyImage(); a.source = .init(layer: s.id); a.blending = .mode(.normal)
        func result(_ a: ApplyImage, _ sel: Mask? = nil) throws -> (Float, Float) {
            var o = d
            try a.apply(to: t.id, in: &o, renderer: renderer, selection: sel)
            let n = numbers(o, only: t.id)
            return (n.pixel(10, 5).0, n.pixel(30, 5).0)
        }
        a.mask = .init(channel: .saved(saved))
        var r = try result(a)
        #expect(r.0 > 0.99 && r.1 < 0.01)
        a.mask?.invert = true
        r = try result(a)
        #expect(r.0 < 0.01 && r.1 > 0.99)
        a.mask = nil
        r = try result(a, left)
        #expect(r.0 > 0.99 && r.1 < 0.01)
        // the saved channel as the source itself
        a.source = .init(channel: .saved(saved))
        r = try result(a)
        #expect(r.0 > 0.99 && r.1 < 0.01)
        #expect(ApplyImage.channels(of: nil, in: d) == [.rgb, .red, .green, .blue, .saved(saved)])
        #expect(ApplyImage.label(.saved(saved), in: d) == "Left")
    }

    // MARK: Transparency

    @Test func preserveTransparencyKeepsTheLayersShape() throws {
        let canvas = DocCanvas(width: 30, height: 10, bitDepth: 16)
        let s = try layer(canvas, "S") { _, _ in (0.9, 0.2, 0.2) }
        var t = try layer(canvas, "T", alpha: { x, _ in x < 10 ? 0 : x < 20 ? 0.5 : 1 }) { _, _ in (0.2, 0.2, 0.9) }
        var a = ApplyImage(); a.source = .init(layer: s.id); a.blending = .mode(.normal)
        func alpha(_ a: ApplyImage) throws -> CAImage {
            var d = PhotonDocument(canvas: canvas, layers: [s, t])
            try a.apply(to: t.id, in: &d, renderer: renderer)
            return numbers(d, only: t.id)
        }
        #expect(try alpha(a).alpha.allSatisfy { $0 > 0.99 }, "the source fills the empty part")
        a.preserveTransparency = true
        let kept = try alpha(a)
        #expect(kept.alpha[5 * 30 + 5] < 0.001 && abs(kept.alpha[5 * 30 + 15] - 0.5) < 0.003 && kept.alpha[5 * 30 + 25] > 0.99)
        #expect(abs(kept.pixel(25, 5).0 - 0.9) < 0.003)
        // Lock Transparent Pixels does the same
        a.preserveTransparency = false; t.locks.transparency = true
        #expect(try alpha(a).alpha[5 * 30 + 5] < 0.001)
        // a layer's transparency as a channel
        var d = PhotonDocument(canvas: canvas, layers: [t, s])
        a.source = .init(layer: t.id, channel: .transparency)
        try a.apply(to: s.id, in: &d, renderer: renderer)
        let n = numbers(d, only: s.id)
        #expect(n.pixel(5, 5).0 < 0.003 && abs(n.pixel(15, 5).0 - 0.5) < 0.005 && n.pixel(25, 5).0 > 0.99)
    }

    // MARK: Masks

    /// A luminosity mask: the picture's brightness put into a mask, on a layer that's been moved too.
    @Test(arguments: [true, false]) func appliesToALayerMask(_ linked: Bool) throws {
        let canvas = DocCanvas(width: 50, height: 20)
        let photo = try layer(canvas, "Photo") { x, _ in let v = Float(x) / 49; return (v, v, v) }
        var t = try layer(canvas, "T") { _, _ in (0.5, 0.5, 0.5) }
        t.mask = LayerMask(Mask(base: 1), linked: linked)
        var d = PhotonDocument(canvas: canvas, layers: [photo, t])
        var a = ApplyImage(); a.source = .init(layer: photo.id); a.blending = .mode(.normal)
        try a.apply(to: t.id, target: .mask, in: &d, renderer: renderer)
        let m = CAMask(try #require(renderer.maskImage(t.id, in: d, scale: 1)))
        for x in stride(from: 2, to: 48, by: 5) { #expect(abs(m[x, 10] - Float(x) / 49) < 0.012, "\(x): \(m[x, 10])") }
        #expect(d.layer(t.id)?.content == t.content && d.layer(t.id)?.mask?.linked == linked)
        // Multiply again: squared
        a.blending = .mode(.multiply)
        try a.apply(to: t.id, target: .mask, in: &d, renderer: renderer)
        let sq = CAMask(try #require(renderer.maskImage(t.id, in: d, scale: 1)))
        #expect(abs(sq[25, 10] - pow(25.0 / 49, 2)) < 0.015)
        // the mask read back as a channel
        a.source = .init(layer: t.id, channel: .layerMask); a.blending = .mode(.normal)
        try a.apply(to: photo.id, in: &d, renderer: renderer)
        #expect(abs(numbers(d, only: photo.id).pixel(25, 10).0 - sq[25, 10]) < 0.01)
        #expect(throws: ApplyImage.Failure.noMask("Photo")) { try a.apply(to: photo.id, target: .mask, in: &d, renderer: renderer) }
    }

    /// Edits that only turn or move the mask leave it in a file, not in memory.
    @Test func aMaskEditIsStored() throws {
        let canvas = DocCanvas(width: 50, height: 20)
        var t = try layer(canvas, "T") { _, _ in (0.5, 0.5, 0.5) }
        t.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]), linked: true)
        t.mask?.feather = 2; t.mask?.mask.density = 0.8
        var d = PhotonDocument(canvas: canvas, layers: [t])
        let r = renderer
        func stored() -> Bool {
            DocumentSelection.rasterIDs(d.layer(t.id)!.mask!.mask).allSatisfy { FileManager.default.fileExists(atPath: r.package.maskURL(MaskRasterPlacement.file($0)).path) }
        }
        try DocumentChannels.onMask(of: t.id, in: &d, renderer: r) { try DocumentChannels.invert($0, in: &$1, package: r.package) }
        let m = try #require(DocumentChannels.maskPicture(of: t.id, in: d, width: 50, height: 20, renderer: r))
        #expect(m.pixels[10 * 50 + 10] == 0 && m.pixels[10 * 50 + 40] == 255 && stored())
        #expect(d.layer(t.id)?.mask?.feather == 2 && d.layer(t.id)?.mask?.mask.density == 0.8)
        let same = d
        try DocumentChannels.onMask(of: t.id, in: &d, renderer: r) { _, _ in }
        #expect(d == same)
        try DocumentChannels.onMask(of: t.id, in: &d, renderer: r) { id, doc in
            let i = doc.savedSelections.firstIndex { $0.id == id }!
            doc.savedSelections[i].mask = DocumentSelection.translated(doc.savedSelections[i].mask, dx: 5, dy: 0, canvas: doc.size) ?? doc.savedSelections[i].mask
        }
        #expect(stored())
    }

    /// What's outside the canvas keeps its mask: moved back in, the layer shows it as it was.
    @Test func aMaskOutsideTheCanvasStays() throws {
        let canvas = DocCanvas(width: 50, height: 20)
        let photo = try layer(canvas, "Photo") { x, _ in let v = Float(x) / 49; return (v, v, v) }
        var t = try layer(canvas, "T") { _, _ in (0.5, 0.5, 0.5) }
        t.mask = LayerMask(Mask(base: 1), linked: true)
        func move(_ l: inout DocLayer, _ dx: Double) { if case .paint(var p) = l.content { p.transform.x += dx; l.content = .paint(p) } }
        move(&t, 25)                                    // its right half is off the canvas
        var d = PhotonDocument(canvas: canvas, layers: [photo, t])
        var a = ApplyImage(); a.source = .init(layer: photo.id); a.blending = .mode(.normal)
        for _ in 0..<3 { try a.apply(to: t.id, target: .mask, in: &d, renderer: renderer) }
        let on = CAMask(try #require(renderer.maskImage(t.id, in: d, scale: 1)))
        for x in [27, 35, 47] { #expect(abs(on[x, 10] - Float(x) / 49) < 0.012, "\(x): \(on[x, 10])") }
        #expect(d.layer(t.id)?.mask?.mask.items.count ?? 9 <= 2)          // again and again, it doesn't pile up
        d.update(t.id) { move(&$0, -25) }
        let back = CAMask(try #require(renderer.maskImage(t.id, in: d, scale: 1)))
        #expect(abs(back[10, 10] - Float(35) / 49) < 0.012 && back[30, 10] > 0.99 && back[45, 10] > 0.99, "\(back[10, 10]) \(back[30, 10]) \(back[45, 10])")
    }

    struct CAMask {
        let w: Int, v: [Float]
        init(_ i: CIImage) {
            w = Int(i.extent.width)
            var b = [Float](repeating: 0, count: w * Int(i.extent.height))
            TestImages.ctx.render(i, toBitmap: &b, rowBytes: w * 4, bounds: i.extent, format: .Rf, colorSpace: nil)
            v = b
        }
        subscript(x: Int, y: Int) -> Float { v[y * w + x] }
    }

    // MARK: Documents and refusals

    @Test func anotherDocumentMustBeTheSameSize() throws {
        let canvas = DocCanvas(width: 20, height: 10, bitDepth: 16)
        let t = try layer(canvas, "T") { _, _ in (0.2, 0.2, 0.2) }
        var d = PhotonDocument(canvas: canvas, layers: [t])
        let otherPackage = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Other.photon", isDirectory: true))
        try otherPackage.ensureFolders()
        let r = DocumentRenderer(package: otherPackage)
        let fill = DocLayer(.fill(FillContent(.solid(RGB(0.7, 0.3, 0.1)))), name: "Fill")
        var a = ApplyImage(); a.blending = .mode(.normal)
        try a.apply(to: t.id, in: &d, renderer: renderer, source: .init(PhotonDocument(canvas: canvas, layers: [fill]), r))
        #expect(abs(numbers(d).pixel(5, 5).0 - 0.7) < 0.004)
        let small = PhotonDocument(canvas: DocCanvas(width: 10, height: 10), layers: [fill]), was = d
        #expect(throws: ApplyImage.Failure.self) { try a.apply(to: t.id, in: &d, renderer: renderer, source: .init(small, r)) }
        #expect(d == was)
    }

    @Test func smartObjectsLocksAndOddSources() throws {
        let canvas = DocCanvas(width: 20, height: 20)
        let id = try package.addAsset(image: TestImages.cgImage(20, 20) { x, _ in (UInt8(100 + x), 90, 80) }, format: .legacy)
        let so = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 20, pixelHeight: 20, transform: .centred(in: canvas))), name: "Photo")
        let curves = DocLayer(.adjustment(.exposure(ExposureAdjust())), name: "Exposure")
        var d = PhotonDocument(canvas: canvas, layers: [so, curves])
        var a = ApplyImage()
        #expect(throws: PixelAdjustError.smartObject("Photo")) { try a.apply(to: so.id, in: &d, renderer: renderer) }
        a.source.layer = curves.id
        #expect(throws: ApplyImage.Failure.self) { try a.apply(to: so.id, in: &d, renderer: renderer, rasterize: true) }
        a.source.layer = UUID()
        #expect(throws: ApplyImage.Failure.self) { try a.apply(to: so.id, in: &d, renderer: renderer, rasterize: true) }
        a.source = .init(layer: so.id)
        try a.apply(to: so.id, in: &d, renderer: renderer, rasterize: true)
        guard case .paint = d.layers[0].content else { Issue.record("not pixels"); return }
        d.layers[0].locks.pixels = true
        #expect(throws: PixelAdjustError.locked("Photo")) { try a.apply(to: so.id, in: &d, renderer: renderer) }
        #expect(ApplyImage.layers(in: d).map(\.name) == ["Photo"])
    }

    /// The dialog's reduced preview looks like the result.
    @Test func thePreviewMatchesTheResult() throws {
        let canvas = DocCanvas(width: 400, height: 200, bitDepth: 16)
        let s = try layer(canvas, "S") { x, _ in (Float(x) / 399, 0.4, 0.6) }, t = try layer(canvas, "T") { _, y in (0.8, Float(y) / 199, 0.5) }
        let d = PhotonDocument(canvas: canvas, layers: [s, t])
        var a = ApplyImage(); a.source = .init(layer: s.id)
        let o = ApplyImage.Origin(d, renderer)
        let i = try a.inputs(for: t.id, target: .pixels, in: o, source: o, maxEdge: 100)
        var p = d, f = d
        let l = try a.applied(i, to: t.id, in: d, renderer: renderer)
        p.update(t.id) { $0 = l }
        try a.apply(to: t.id, in: &f, renderer: renderer)
        let x = numbers(p, only: t.id), y = numbers(f, only: t.id)
        for (cx, cy) in [(50, 50), (200, 100), (350, 150)] {
            let q = x.pixel(cx, cy), r = y.pixel(cx, cy)
            #expect(abs(q.0 - r.0) < 0.01 && abs(q.1 - r.1) < 0.01 && abs(q.2 - r.2) < 0.01, "\(q) \(r)")
        }
    }
}
