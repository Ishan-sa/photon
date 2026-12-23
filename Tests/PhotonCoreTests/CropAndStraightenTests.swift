import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite struct CropAndStraightenTests {
    struct Print { var center: CGPoint; var size: CGSize; var angle: Double }

    /// A made-up scan: prints with a pattern and a coloured dot near their top-left corner, on a lid.
    static func scan(_ w: Int, _ h: Int, lid: CGFloat = 0.95, bits: Int = 8, noise: Bool = false, _ prints: [Print], extra: (CGContext) -> Void = { _ in }) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info))
        c.setFillColor(CGColor(srgbRed: lid, green: lid, blue: lid, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)          // from the top left
        for p in prints {
            c.saveGState()
            c.translateBy(x: p.center.x, y: p.center.y); c.rotate(by: p.angle * .pi / 180)
            let r = CGRect(x: -p.size.width / 2, y: -p.size.height / 2, width: p.size.width, height: p.size.height)
            c.setFillColor(CGColor(srgbRed: 0.2, green: 0.35, blue: 0.5, alpha: 1)); c.fill(r)
            c.setFillColor(CGColor(srgbRed: 0.5, green: 0.4, blue: 0.2, alpha: 1)); c.fill(CGRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2))
            c.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)); c.fill(CGRect(x: r.minX + 10, y: r.minY + 10, width: 20, height: 20))
            c.restoreGState()
        }
        extra(c)
        if noise {
            let n = c.data!.assumingMemoryBound(to: UInt8.self)
            var g = SystemRandomNumberGenerator()
            for y in 0..<h { for x in 0..<w { let v = Int.random(in: -5...5, using: &g); for k in 0..<3 { let i = y * c.bytesPerRow + x * 4 + k; n[i] = UInt8(min(255, max(0, Int(n[i]) + v))) } } }
        }
        return try #require(c.makeImage())
    }

    static func document(_ cg: CGImage, bits: Int = 8, ppi: Double = 300) throws -> (PhotonDocument, DocumentPackage, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("straighten-\(UUID().uuidString)", isDirectory: true)
        let p = DocumentPackage(directory: dir.appendingPathComponent("scan.photon"))
        var d = PhotonDocument(canvas: DocCanvas(width: cg.width, height: cg.height, ppi: ppi, colorSpace: .sRGB, bitDepth: bits))
        d.layers = [DocumentLayerOps.bitmapLayer(asset: try p.addAsset(image: cg, format: d.canvas.pixelFormat), name: "Scan", canvas: d.canvas)]
        return (d, p, dir)
    }
    static func make(_ d: PhotonDocument, _ p: DocumentPackage, layer: UUID? = nil, selection: Mask? = nil) throws -> [CropAndStraighten.Made] {
        try CropAndStraighten.documents(from: d, layer: layer, selection: selection, renderer: DocumentRenderer(package: p)) { n in
            DocumentPackage(directory: p.directory.deletingLastPathComponent().appendingPathComponent("\(n).photon"))
        }
    }
    static func pixels(_ m: CropAndStraighten.Made) throws -> (Int, Int) -> [Int] {
        let r = DocumentRenderer(package: m.package), W = m.document.canvas.width, H = m.document.canvas.height
        var b = [UInt8](repeating: 0, count: W * H * 4)
        DocumentRenderer.context.render(r.render(m.document, scale: 1), toBitmap: &b, rowBytes: W * 4, bounds: CGRect(x: 0, y: 0, width: W, height: H), format: .RGBA8, colorSpace: DocumentPixels.srgb)
        return { x, y in (0..<4).map { Int(b[((y < 0 ? H + y : y) * W + (x < 0 ? W + x : x)) * 4 + $0]) } }
    }
    static func isLid(_ p: [Int]) -> Bool { p[0] > 200 && p[1] > 200 && p[2] > 200 }

    static let four = [
        Print(center: CGPoint(x: 700, y: 520), size: CGSize(width: 900, height: 600), angle: 3.2),
        Print(center: CGPoint(x: 1800, y: 560), size: CGSize(width: 600, height: 900), angle: -7.5),
        Print(center: CGPoint(x: 700, y: 1800), size: CGSize(width: 1000, height: 700), angle: 0),
        Print(center: CGPoint(x: 1850, y: 1850), size: CGSize(width: 700, height: 500), angle: 22),
    ]

    @Test func findsEachPrintWithItsAngle() throws {
        for (lid, noise) in [(0.95, false), (0.95, true), (0.03, false)] {
            let (d, p, dir) = try Self.document(Self.scan(2500, 2500, lid: lid, noise: noise, Self.four))
            defer { try? FileManager.default.removeItem(at: dir) }
            let found = try CropAndStraighten.find(in: d, renderer: DocumentRenderer(package: p))
            try #require(found.count == 4)
            for (f, t) in zip(found, Self.four) {
                #expect(abs(f.angle - t.angle) < 0.08, "\(f) \(t)")
                #expect(hypot(f.center.x - t.center.x, f.center.y - t.center.y) < 2, "\(f) \(t)")
                #expect(abs(f.size.width - t.size.width) < 3.5 && abs(f.size.height - t.size.height) < 3.5, "\(f) \(t)")
            }
        }
    }

    @Test func eachBecomesAnUprightDocumentWithoutLid() throws {
        let (d, p, dir) = try Self.document(Self.scan(2500, 2500, Self.four), ppi: 600)
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = d
        let made = try Self.make(d, p)
        #expect(made.count == 4 && d == before)
        for (m, t) in zip(made, Self.four) {
            let c = m.document.canvas
            #expect(c.ppi == 600 && m.document.layers.count == 1 && m.document.layers[0].isBackground)
            #expect(abs(c.width - Int(t.size.width)) <= 4 && abs(c.height - Int(t.size.height)) <= 4, "\(c) \(t)")
            let px = try Self.pixels(m)
            // the dot is at the top left, the lower half brown, and no lid along any side
            let dot = px(20, 20), low = px(c.width / 2, -40)
            #expect(dot[0] > 200 && dot[1] < 60 && low[0] > low[2], "\(dot) \(low)")
            for i in stride(from: 20, to: min(c.width, c.height) - 20, by: 37) {
                #expect(!Self.isLid(px(i, 0)) && !Self.isLid(px(i, -1)) && !Self.isLid(px(0, i)) && !Self.isLid(px(-1, i)), "\(t) \(i)")
            }
        }
    }

    @Test func anUnturnedPrintKeepsItsPixels() throws {
        var g = SystemRandomNumberGenerator()
        let cg = try Self.scan(900, 700, [Print(center: CGPoint(x: 450, y: 350), size: CGSize(width: 500, height: 400), angle: 0)]) { c in
            for x in stride(from: 210.0, to: 690, by: 6) { for y in stride(from: 160.0, to: 540, by: 6) {
                c.setFillColor(CGColor(srgbRed: .random(in: 0...0.7, using: &g), green: 0.3, blue: .random(in: 0...0.7, using: &g), alpha: 1)); c.fill(CGRect(x: x, y: y, width: 6, height: 6))
            } }
        }
        let (d, p, dir) = try Self.document(cg)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m = try #require(try Self.make(d, p).first)
        #expect(m.document.canvas.width == 500 && m.document.canvas.height == 400)
        let scan = try Self.pixels(.init(document: d, package: p, photo: m.photo)), cut = try Self.pixels(m)
        #expect(stride(from: 0, to: 400, by: 7).allSatisfy { y in stride(from: 0, to: 500, by: 7).allSatisfy { cut($0, y) == scan($0 + 200, y + 150) } })
    }

    /// Dust, a hair between two prints, the dark line of a scanner's edge, a print whose sky is the lid's white.
    @Test func whatIsNotAPhotoIsLeftOut() throws {
        let two = [Print(center: CGPoint(x: 500, y: 500), size: CGSize(width: 600, height: 500), angle: 2), Print(center: CGPoint(x: 1300, y: 500), size: CGSize(width: 600, height: 500), angle: -2)]
        let cg = try Self.scan(1800, 1500, two) { c in
            c.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for i in 0..<30 { c.fill(CGRect(x: Double(i * 57 % 1700) + 20, y: Double(900 + i * 41 % 400), width: 3, height: 3)) }
            c.fill(CGRect(x: 700, y: 500, width: 400, height: 2))
            c.fill(CGRect(x: 0, y: 0, width: 1800, height: 8)); c.fill(CGRect(x: 0, y: 0, width: 8, height: 1500))
            // half of the second print's top is as white as the lid
            c.saveGState(); c.translateBy(x: 1300, y: 500); c.rotate(by: -2 * .pi / 180)
            c.setFillColor(CGColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1)); c.fill(CGRect(x: -200, y: -260, width: 330, height: 120)); c.restoreGState()
        }
        let (d, p, dir) = try Self.document(cg)
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = try CropAndStraighten.find(in: d, renderer: DocumentRenderer(package: p))
        try #require(found.count == 2)
        for (f, t) in zip(found, two) {
            #expect(abs(f.angle - t.angle) < 0.15 && abs(f.size.width - 600) < 5 && abs(f.size.height - 500) < 5, "\(f)")
        }
    }

    /// Prints whose corners overlap, and prints with a soft shadow on the lid.
    @Test func touchingPrintsPartAndShadowsGo() throws {
        let three = [Print(center: CGPoint(x: 500, y: 450), size: CGSize(width: 700, height: 500), angle: 2), Print(center: CGPoint(x: 1150, y: 930), size: CGSize(width: 700, height: 500), angle: -3),
                     Print(center: CGPoint(x: 1500, y: 350), size: CGSize(width: 500, height: 500), angle: 0)]
        var (d, p, dir) = try Self.document(Self.scan(2000, 1400, three))
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = try CropAndStraighten.find(in: d, renderer: DocumentRenderer(package: p))
        try #require(found.count == 3)
        for t in three {
            #expect(found.contains { hypot($0.center.x - t.center.x, $0.center.y - t.center.y) < 4 && abs($0.angle - t.angle) < 0.3 && abs($0.size.width - t.size.width) < 8 }, "\(found)")
        }

        let one = Print(center: CGPoint(x: 700, y: 600), size: CGSize(width: 800, height: 600), angle: 3)
        let shaded = try Self.scan(1500, 1200, noise: true, []) { c in
            c.translateBy(x: one.center.x, y: one.center.y); c.rotate(by: one.angle * .pi / 180)
            c.setShadow(offset: CGSize(width: 6, height: -6), blur: 14, color: CGColor(gray: 0, alpha: 0.4))
            c.setFillColor(CGColor(srgbRed: 0.2, green: 0.35, blue: 0.5, alpha: 1)); c.fill(CGRect(x: -400, y: -300, width: 800, height: 600))
        }
        (d, p, _) = try Self.document(shaded)
        defer { try? FileManager.default.removeItem(at: p.directory.deletingLastPathComponent()) }
        let m = try #require(try Self.make(d, p).first)
        #expect(abs(m.document.canvas.width - 800) <= 3 && abs(m.document.canvas.height - 600) <= 3, "\(m.document.canvas)")
        let px = try Self.pixels(m)
        for i in stride(from: 20, to: 580, by: 31) { for q in [px(i, 0), px(i, -1), px(0, i), px(-1, i)] { #expect(q[2] - q[0] > 40, "\(q)") } }
    }

    /// Shaving the edges off eats a print that has white parts long before it leaves its neighbours.
    @Test func touchingPrintsWithWhiteParts() throws {
        let two = [Print(center: CGPoint(x: 450, y: 700), size: CGSize(width: 560, height: 700), angle: -1), Print(center: CGPoint(x: 850, y: 1330), size: CGSize(width: 360, height: 660), angle: 0.5)]
        let car = Print(center: CGPoint(x: 1240, y: 660), size: CGSize(width: 440, height: 800), angle: 11)
        let (d, p, dir) = try Self.document(Self.scan(1700, 1800, two + [car]) { c in
            c.translateBy(x: car.center.x, y: car.center.y); c.rotate(by: car.angle * .pi / 180)
            c.setFillColor(CGColor(gray: 0.95, alpha: 1))
            for r in [CGRect(x: -220, y: -300, width: 380, height: 70), CGRect(x: -220, y: -170, width: 330, height: 110), CGRect(x: -200, y: 0, width: 300, height: 60)] { c.fill(r) }
        })
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = try CropAndStraighten.find(in: d, renderer: DocumentRenderer(package: p))
        try #require(found.count == 3, "\(found)")
        for t in two + [car] {
            #expect(found.contains { hypot($0.center.x - t.center.x, $0.center.y - t.center.y) < 8 && abs($0.angle - t.angle) < 0.4 && abs($0.size.width - t.size.width) < 14 && abs($0.size.height - t.size.height) < 14 }, "\(found)")
        }
    }

    @Test func onlyWhatIsSelected() throws {
        let (d, p, dir) = try Self.document(Self.scan(2500, 2500, Self.four))
        defer { try? FileManager.default.removeItem(at: dir) }
        let sel = DocumentSelection.rect(CGRect(x: 1200, y: 50, width: 1250, height: 1050), canvas: CGSize(width: 2500, height: 2500))
        let made = try Self.make(d, p, selection: sel)
        #expect(made.count == 1)
        #expect(abs((made.first?.photo.angle ?? 0) + 7.5) < 0.1)
        let empty = DocumentSelection.rect(CGRect(x: 1220, y: 1150, width: 120, height: 200), canvas: CGSize(width: 2500, height: 2500))
        #expect(throws: CropAndStraighten.Failure.none(selection: true)) { try Self.make(d, p, selection: empty) }
    }

    @Test func cutOutPhotosOnNothing() throws {
        var (d, p, dir) = try Self.document(Self.scan(900, 700, [Print(center: CGPoint(x: 450, y: 350), size: CGSize(width: 500, height: 400), angle: 0)]), bits: 16)
        defer { try? FileManager.default.removeItem(at: dir) }
        // the active layer: just a small turned picture; everything: the scan under it
        let c = try Self.scan(300, 200, lid: 0.95, [])
        var l = DocumentLayerOps.bitmapLayer(asset: try p.addAsset(image: c, format: d.canvas.pixelFormat), name: "White card", canvas: DocCanvas(width: 300, height: 200))
        l.content.transform = LayerTransform(x: 450, y: 350); l.content.transform?.rotation = 10
        d.layers.append(l)
        let made = try Self.make(d, p, layer: l.id)
        try #require(made.count == 1)
        #expect(abs(made[0].photo.angle - 10) < 0.2 && made[0].document.canvas.bitDepth == 16)
        #expect(abs(made[0].document.canvas.width - 300) <= 4 && abs(made[0].document.canvas.height - 200) <= 4)
        #expect(Self.isLid(try Self.pixels(made[0])(150, 100)))
    }

    @Test func nothingToFind() throws {
        for cg in [try Self.scan(600, 400, []), try Self.scan(600, 400, [Print(center: CGPoint(x: 300, y: 200), size: CGSize(width: 700, height: 500), angle: 0)])] {
            let (d, p, dir) = try Self.document(cg)
            defer { try? FileManager.default.removeItem(at: dir) }
            #expect(throws: CropAndStraighten.Failure.none(selection: false)) { try Self.make(d, p) }
        }
    }
}
