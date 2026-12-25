import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// A made-up scene that can be looked at anywhere, not only at whole pixels, so a picture of it moved,
/// turned or seen by a turned camera is exact and nothing is resampled.
struct AlignScene {
    var discs: [(x: Double, y: Double, r: Double, c: (Double, Double, Double))] = []
    var seed: UInt64
    init(seed: UInt64 = 5, width: Double = 1400, height: Double = 1000) {
        self.seed = seed
        var s = seed &* 0x9E3779B97F4A7C15 | 1
        func rnd() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
        for _ in 0..<Int(width * height / 9000) {
            discs.append((rnd() * width * 1.6 - 0.3 * width, rnd() * height * 1.6 - 0.3 * height, 5 + 26 * rnd() * rnd(), (0.1 + 0.8 * rnd(), 0.1 + 0.8 * rnd(), 0.1 + 0.8 * rnd())))
        }
    }
    private func hash(_ x: Int, _ y: Int, _ k: Int) -> Double {
        var v = UInt64(bitPattern: Int64(x &* 73856093 ^ y &* 19349663 ^ k &* 83492791)) &+ seed
        v ^= v >> 33; v = v &* 0xff51afd7ed558ccd; v ^= v >> 33; v = v &* 0xc4ceb9fe1a85ec53; v ^= v >> 33
        return Double(v % 4096) / 4096
    }
    private func noise(_ x: Double, _ y: Double, _ cell: Double, _ k: Int) -> Double {
        let gx = x / cell, gy = y / cell, x0 = gx.rounded(.down), y0 = gy.rounded(.down)
        func s(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        let fx = s(gx - x0), fy = s(gy - y0), i = Int(x0), j = Int(y0)
        return (hash(i, j, k) * (1 - fx) + hash(i + 1, j, k) * fx) * (1 - fy) + (hash(i, j + 1, k) * (1 - fx) + hash(i + 1, j + 1, k) * fx) * fy
    }
    /// Encoded sRGB numbers, 0…1.
    func color(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        let n = (noise(x, y, 6, 1) - 0.5) * 0.16 + (noise(x, y, 19, 2) - 0.5) * 0.14 + (noise(x, y, 90, 3) - 0.5) * 0.2
        var c = (0.45 + n, 0.5 + n * 0.9, 0.55 + n * 0.8)
        for d in discs where abs(x - d.x) < d.r + 1 && abs(y - d.y) < d.r + 1 {
            let a = min(max(d.r - hypot(x - d.x, y - d.y) + 0.5, 0), 1)
            c = (c.0 + (d.c.0 + n - c.0) * a, c.1 + (d.c.1 + n - c.1) * a, c.2 + (d.c.2 + n - c.2) * a)
        }
        return c
    }
    /// What a `w` × `h` picture sees when its point p shows the scene's `at(p)` (nil: nothing, transparent), `ev` stops brighter.
    func picture(_ w: Int, _ h: Int, ev: Double = 0, bits: Int = 8, gray: Bool = false, tone: ((Double, Double) -> (Double, Double, Double))? = nil,
                 _ at: @escaping (Double, Double) -> (Double, Double)?) -> CGImage {
        var px = [UInt16](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let o = b.baseAddress!
            nonisolated(unsafe) let at = at, tone = tone
            let gain = pow(2, ev / 2.2)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    var s = (0.0, 0.0, 0.0), n = 0.0
                    for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                        guard let p = at(Double(x) + dx, Double(y) + dy) else { continue }
                        let c = color(p.0, p.1)
                        s = (s.0 + c.0, s.1 + c.1, s.2 + c.2); n += 1
                    }
                    guard n == 4 else { continue }
                    let t = tone?(Double(x), Double(y)) ?? (1, 1, 1), i = (y * w + x) * 4
                    let q = [s.0 * t.0, s.1 * t.1, s.2 * t.2].map { UInt16((min(max($0 / 4 * gain, 0), 1) * 65535).rounded()) }
                    o[i] = q[0]; o[i + 1] = q[1]; o[i + 2] = q[2]; o[i + 3] = 65535
                }
            }
        }
        let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                         provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return cg
    }
}

/// A document of pixel layers, each a picture with its top left corner somewhere on the canvas.
struct AlignDoc {
    var doc: PhotonDocument
    let package: DocumentPackage
    let renderer: DocumentRenderer
    init(_ w: Int, _ h: Int, space: DocColorSpace = .sRGB, bits: Int = 8) throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("\(UUID().uuidString).photon"))
        try package.ensureFolders()
        doc = DocumentFactory.blank(width: w, height: h, ppi: 72, background: .transparent, colorSpace: space, bitDepth: bits)
        doc.layers = []
        renderer = DocumentRenderer(package: package)
    }
    @discardableResult
    mutating func add(_ cg: CGImage, _ name: String, x: Double = 0, y: Double = 0) throws -> UUID {
        let id = try package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        let l = DocLayer(.paint(PaintContent(width: cg.width, height: cg.height,
                                             transform: LayerTransform(x: x + Double(cg.width) / 2, y: y + Double(cg.height) / 2), bitmapAssetID: id)), name: name)
        doc.layers.append(l)
        return l.id
    }
    /// Where a layer's own pixel is on the canvas.
    func place(_ id: UUID, _ p: (Double, Double)) -> CGPoint {
        let l = doc.layer(id)!
        return l.content.transform!.toCanvas(CGPoint(x: p.0, y: p.1), content: DocumentRenderer.contentSize(of: l, in: doc))
    }
    /// The document, or some layers of it, as sRGB numbers 0…1 with alpha (premultiplied).
    func pixels(_ ids: Set<UUID>? = nil) -> (w: Int, h: Int, v: [Float]) {
        let img = ids.map { renderer.render(doc, layers: $0, scale: 1) } ?? renderer.render(doc, scale: 1)
        let w = doc.canvas.width, h = doc.canvas.height
        var v = [Float](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(img, toBitmap: &v, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return (w, h, v)
    }
}

@Suite struct AutoAlignTests {
    /// A grid of points inside a w × h picture.
    static func grid(_ w: Double, _ h: Double) -> [(Double, Double)] {
        let at = [0.05, 0.275, 0.5, 0.725, 0.95]
        var out: [(Double, Double)] = []
        for y in at { for x in at { out.append((w * x, h * y)) } }
        return out
    }
    /// How far the layers put the same bits of the scene apart, worst: `maps` take a layer's own pixel to the scene.
    static func worst(_ d: AlignDoc, _ a: UUID, _ b: UUID, size: (Double, Double), _ ab: (Double, Double) -> (Double, Double)?) -> Double {
        grid(size.0, size.1).compactMap { p -> Double? in
            guard let q = ab(p.0, p.1), q.0 >= 0, q.1 >= 0, q.0 <= size.0, q.1 <= size.1 else { return nil }
            let u = d.place(a, p), v = d.place(b, q)
            return Double(hypot(u.x - v.x, u.y - v.y))
        }.max() ?? .infinity
    }
    static func turn(_ deg: Double, scale: Double = 1, about c: (Double, Double), move: (Double, Double)) -> Matrix3 {
        let a = deg * .pi / 180, k = cos(a) * scale, s = sin(a) * scale
        return Matrix3.translate(c.0 + move.0, c.1 + move.1) * Matrix3([k, -s, 0, s, k, 0, 0, 0, 1]) * Matrix3.translate(-c.0, -c.1)
    }

    @Test func wholePixelMovesAreExactAndNothingIsResampled() throws {
        let s = AlignScene()
        var d = try AlignDoc(420, 300)
        let a = try d.add(s.picture(420, 300) { ($0 + 200, $1 + 200) }, "one")
        let b = try d.add(s.picture(420, 300) { ($0 + 237, $1 + 181) }, "two")
        let r = try AutoAlign.align([a, b], projection: .auto, in: &d.doc, renderer: d.renderer, reference: a)
        #expect(r.projection == .perspective && r.reference == a && r.unaligned.isEmpty && r.apart < 0.1)
        let t = try #require(d.doc.layer(b)?.content.transform)
        #expect(!t.isDistorted && t.scaleX == 1 && t.rotation == 0)
        // the second picture's (0, 0) is the scene's (237, 181): 37 right of the first's, 19 above
        let p = d.place(a, (0, 0)), q = d.place(b, (0, 0))
        #expect(q.x - p.x == 37 && q.y - p.y == -19)
        #expect(d.doc.canvas.width == 457 && d.doc.canvas.height == 319)                // the canvas grew to hold both
        #expect(r.moved.m[2] == 0 && r.moved.m[5] == 19)
        // the pixels both have are the same ones
        let x = d.pixels([a]), y = d.pixels([b])
        var most: Float = 0
        for j in 30..<290 { for i in 50..<410 { for c in 0..<3 { let k = (j * x.w + i) * 4 + c; most = max(most, abs(x.v[k] - y.v[k])) } } }
        #expect(most < 0.006)
    }

    @Test func aPartOfAPixelIsFound() throws {
        let s = AlignScene(seed: 8)
        var d = try AlignDoc(600, 420)
        let a = try d.add(s.picture(600, 420) { ($0 + 100, $1 + 100) }, "one")
        let b = try d.add(s.picture(600, 420) { ($0 + 124.37, $1 + 92.81) }, "two")
        let r = try AutoAlign.align([a, b], projection: .perspective, in: &d.doc, renderer: d.renderer)
        let e = Self.worst(d, a, b, size: (600, 420)) { ($0 - 24.37, $1 + 7.19) }
        #expect(e < 0.06, "\(e), \(r.apart)")
    }

    @Test func turnedResizedAndStretchedPicturesMeet() throws {
        let s = AlignScene(seed: 21), w = 640.0, h = 460.0
        // own pixels → scene
        let M: [(AutoAlign.Projection, Matrix3, Double)] = [
            (.collage, Self.turn(7, scale: 1.06, about: (320, 230), move: (118.4, 95.2)), 0.12),
            (.perspective, Matrix3([1.03, 0.04, 91.3, -0.03, 0.99, 122.6, 4e-5, -3e-5, 1]), 0.12),
            (.collage, Self.turn(-90, about: (320, 230), move: (100, 100)), 0.12),          // a phone held on its side
            (.collage, Self.turn(48, scale: 1.4, about: (320, 230), move: (100, 100)), 0.2),
        ]
        for (way, m, limit) in M {
            var d = try AlignDoc(640, 460)
            let a = try d.add(s.picture(640, 460) { ($0 + 100, $1 + 100) }, "one")
            let b = try d.add(s.picture(640, 460) { let p = m.apply($0, $1); return (p.x, p.y) }, "two")
            let r = try AutoAlign.align([a, b], projection: way, in: &d.doc, renderer: d.renderer, reference: a)
            let back = m.inverse()
            let e = Self.worst(d, a, b, size: (w, h)) { let q = back.apply($0 + 100, $1 + 100); return (q.x, q.y) }
            #expect(e < limit, "\(way) \(e) px (\(r.apart))")
            if way == .collage { #expect(d.doc.layer(b)?.content.transform?.isDistorted == false) }
        }
    }

    @Test func exposuresNoiseAndWhatMovedDontMatter() throws {
        let s = AlignScene(seed: 3)
        var d = try AlignDoc(600, 420)
        let m = Self.turn(0.8, about: (300, 210), move: (106.3, 94.4))
        let a = try d.add(s.picture(600, 420, ev: -1.6) { ($0 + 100, $1 + 100) }, "dark")
        // a fifth of the second picture shows something else
        let b = try d.add(s.picture(600, 420, ev: 0.6) { x, y in
            if x > 400, y > 200 { return (x * 1.3 + 700, y * 0.8 + 500) }
            let p = m.apply(x, y); return (p.x, p.y)
        }, "bright")
        try AutoAlign.align([a, b], in: &d.doc, renderer: d.renderer, reference: a)
        let back = m.inverse()
        let e = Self.worst(d, a, b, size: (600, 420)) { let q = back.apply($0 + 100, $1 + 100); return (q.x, q.y) }
        #expect(e < 0.12, "\(e)")
    }

    /// Frames of a camera that turns, and how a frame's pixel is another's.
    static func frames(_ s: AlignScene, _ yaws: [Double], w: Int = 420, h: Int = 560, f: Double = 700) -> (pics: [CGImage], K: Matrix3, R: [Matrix3]) {
        let K = Matrix3([f, 0, Double(w) / 2, 0, f, Double(h) / 2, 0, 0, 1])
        let R = yaws.enumerated().map { PhotoMergeSynth.rotation(yaw: $1, pitch: $0 % 2 == 0 ? 0.7 : -0.6, roll: $0 % 2 == 0 ? 0.4 : -0.5) }
        let pics = R.map { r -> CGImage in
            let Ki = K.inverse()
            return s.picture(w, h) { x, y in
                // the scene is painted on a cylinder round the camera
                let c = Ki.apply(x, y), v = r.apply3(c.x * c.w, c.y * c.w, c.w)
                return (700 + 700 * atan2(v.0, v.2), 500 + 700 * v.1 / hypot(v.0, v.2))
            }
        }
        return (pics, K, R)
    }

    @Test(arguments: [AutoAlign.Projection.perspective, .cylindrical, .spherical, .auto])
    func aPanoramaMeetsInEveryProjection(_ way: AutoAlign.Projection) throws {
        let yaws = way == .auto ? [-60.0, -40, -20, 0, 20, 40, 60] : [-20.0, 0, 20]
        let (pics, K, R) = Self.frames(AlignScene(seed: 14), yaws)
        var d = try AlignDoc(420, 560)
        let ids = try pics.enumerated().map { try d.add($1, "frame \($0 + 1)") }
        let r = try AutoAlign.align(ids, projection: way, in: &d.doc, renderer: d.renderer)
        #expect(r.unaligned.isEmpty)
        #expect(r.projection == (way == .auto ? .cylindrical : way))
        #expect(r.reference == ids[ids.count / 2])                                   // the middle one stays
        var e = 0.0
        for i in 1..<ids.count {
            let H = K * PanoSolver.transpose(R[i]) * R[i - 1] * K.inverse()
            e = max(e, Self.worst(d, ids[i - 1], ids[i], size: (420, 560)) { let q = H.apply($0, $1); return q.w > 0 ? (q.x, q.y) : nil })
        }
        #expect(e < 0.3, "\(way): \(e) px, \(r.apart)")
        if way == .cylindrical {
            #expect(d.doc.layer(ids[0])?.content.transform?.warp != nil)
            // level: the first and last frames' middles are at one height, and as far apart as they were turned
            let a = d.place(ids[0], (210, 280)), b = d.place(ids[2], (210, 280))
            #expect(abs(Double(b.x - a.x) - 700 * 40 * .pi / 180) < 6, "\(b.x - a.x)")
        }
        #expect(ids.allSatisfy { d.doc.canvasRect.insetBy(dx: -1, dy: -1).contains(d.doc.bounds(of: d.doc.layer($0)!)!) })
    }

    @Test func aLayerWithNothingInCommonStaysAndIsNamed() throws {
        let s = AlignScene(seed: 4), other = AlignScene(seed: 99)
        var d = try AlignDoc(420, 300)
        let a = try d.add(s.picture(420, 300) { ($0 + 200, $1 + 200) }, "one")
        let b = try d.add(s.picture(420, 300) { ($0 + 230.5, $1 + 210) }, "two")
        let c = try d.add(other.picture(420, 300) { ($0 + 200, $1 + 200) }, "stranger")
        let r = try AutoAlign.align([a, b, c], in: &d.doc, renderer: d.renderer)
        #expect(r.unaligned == [c] && Set(r.aligned) == [a, b])
        var e = try AlignDoc(420, 300)
        let x = try e.add(s.picture(420, 300) { ($0 + 200, $1 + 200) }, "one"), y = try e.add(other.picture(420, 300) { ($0 + 200, $1 + 200) }, "stranger")
        let before = e.doc
        #expect(throws: AutoAlign.Failure.self) { try AutoAlign.align([x, y], in: &e.doc, renderer: e.renderer) }
        #expect(e.doc == before)
    }

    @Test func theLockedLayerStaysAndTheBackgroundBecomesALayer() throws {
        let s = AlignScene(seed: 6)
        for (space, bits) in [(DocColorSpace.displayP3, 16), (.grayGamma22, 8)] {
            var d = try AlignDoc(420, 300, space: space, bits: bits)
            let a = try d.add(s.picture(420, 300) { ($0 + 200, $1 + 200) }, "Background")
            let b = try d.add(s.picture(420, 300) { ($0 + 212, $1 + 205) }, "two")
            d.doc.layers[0].isBackground = true; d.doc.layers[0].locks.position = true
            d.doc.layers[1].locks.position = true
            let r = try AutoAlign.align([a, b], in: &d.doc, renderer: d.renderer)
            #expect(r.reference == b)
            #expect(d.doc.layer(a)?.isBackground == false && d.doc.layer(a)?.name == "Layer 0")
            let p = d.place(a, (0, 0)), q = d.place(b, (0, 0))
            #expect(q.x - p.x == 12 && q.y - p.y == 5)
        }
    }

    @Test func whatCantBeAlignedSaysWhy() throws {
        let s = AlignScene()
        var d = try AlignDoc(200, 150)
        let a = try d.add(s.picture(200, 150) { ($0, $1) }, "one"), b = try d.add(s.picture(200, 150) { ($0 + 5, $1) }, "two")
        #expect(AutoAlign.refusal([a, b], in: d.doc) == nil)
        #expect(AutoAlign.refusal([a], in: d.doc)?.contains("two or more") == true)
        let f = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Color Fill 1")
        d.doc.layers.append(f)
        #expect(AutoAlign.refusal([a, f.id], in: d.doc)?.contains("Color Fill 1") == true)
        d.doc.layers[0].locks.all = true; d.doc.layers[1].locks.position = true
        #expect(AutoAlign.refusal([a, b], in: d.doc)?.contains("locked") == true)
        d.doc.layers[0].locks = LayerLocks()
        d.doc.canvas.bitDepth = 32
        #expect(AutoAlign.refusal([a, b], in: d.doc)?.contains("RGB/32") == true)
    }
}

extension Matrix3 {
    /// The matrix times a vector.
    func apply3(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double, Double) {
        (m[0] * x + m[1] * y + m[2] * z, m[3] * x + m[4] * y + m[5] * z, m[6] * x + m[7] * y + m[8] * z)
    }
}
