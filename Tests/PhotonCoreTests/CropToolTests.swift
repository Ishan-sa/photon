import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The Crop tool's options bar and box: fields, presets, geometry, and the commit.
struct CropToolTests {
    let canvas = DocCanvas(width: 600, height: 400, ppi: 300)
    var picture: CGRect { CGRect(x: 0, y: 0, width: 600, height: 400) }

    // MARK: Fields

    @Test func lengthsAreReadWithTheirUnits() {
        #expect(CropLength.parse("1200") == CropLength(1200, .px))
        #expect(CropLength.parse("8.5 in") == CropLength(8.5, .inch) && CropLength.parse("8,5\"") == CropLength(8.5, .inch))
        #expect(CropLength.parse("20", unit: .cm) == CropLength(20, .cm) && CropLength.parse("25.4mm")?.pixels(ppi: 300) == 300)
        for bad in ["", "0", "-4", "abc", "12 miles", "1.2.3", "in"] { #expect(CropLength.parse(bad) == nil, "\(bad)") }
        #expect(CropLength(8.5, .inch).text == "8.5 in" && CropLength(1200).text == "1200 px")
    }

    @Test func aRatioKeepsThePixelsAndASizeResamplesThem() {
        #expect(CropSpec.ratio(16, 9).output(boxWidth: 600, boxHeight: 337.5, ppi: 300) == .init(width: 600, height: 338, ppi: 300))
        let print = CropSpec.size(CropLength(4, .inch), CropLength(5, .inch), ppi: 300)
        #expect(print.output(boxWidth: 320, boxHeight: 400, ppi: 72) == .init(width: 1200, height: 1500, ppi: 300))
        // no resolution: inches set the resolution and leave the pixels
        #expect(CropSpec.size(CropLength(4, .inch), CropLength(5, .inch)).output(boxWidth: 320, boxHeight: 400, ppi: 72) == .init(width: 320, height: 400, ppi: 80))
        // one side given: the other follows the box
        #expect(CropSpec.size(CropLength(300), nil).output(boxWidth: 600, boxHeight: 400, ppi: 300) == .init(width: 300, height: 200, ppi: 300))
        // only a resolution: the same print size
        #expect(CropSpec.size(nil, nil, ppi: 150).output(boxWidth: 600, boxHeight: 400, ppi: 300) == .init(width: 300, height: 200, ppi: 150))
        #expect(CropSpec(.size).output(boxWidth: 600, boxHeight: 400, ppi: 300) == .init(width: 600, height: 400, ppi: 300))
        #expect(print.swapped.aspect(ppi: 72) == 1.25 && CropSpec(.ratio, width: CropLength(4)).aspect(ppi: 72) == nil)
    }

    // MARK: Presets

    @Test func presetsAreFoundByNameAndSaved() throws {
        #expect(CropPreset.named("16:9", canvas: canvas)?.spec == .ratio(16, 9) && CropPreset.named("1:1", canvas: canvas)?.spec == .ratio(1, 1))
        #expect(CropPreset.named("4x5in300ppi", canvas: canvas)?.spec.resolution == 300)
        #expect(CropPreset.named("original ratio", canvas: canvas)?.spec == .ratio(3, 2))
        #expect(CropPreset.named("Front Image", canvas: canvas)?.spec == .size(CropLength(600), CropLength(400), ppi: 300))
        #expect(CropPreset.named("nope", canvas: canvas) == nil)

        let lib = CropPresetLibrary(file: TestImages.dir().appendingPathComponent("crop-\(UUID().uuidString).json"))
        try lib.add(CropPreset("MLS", .size(CropLength(1200), CropLength(800), ppi: 72)))
        try lib.add(CropPreset("Reel", .ratio(9, 16)))
        try lib.add(CropPreset("MLS", .size(CropLength(2048), CropLength(1365), ppi: 72)))         // the same name again replaces it
        #expect(lib.saved.map(\.name) == ["Reel", "MLS"] && lib.saved.last?.spec.width?.value == 2048)
        #expect(CropPreset.named("mls", canvas: canvas, saved: lib.saved)?.spec.width?.value == 2048)
        try lib.remove("Reel")
        #expect(lib.saved.map(\.name) == ["MLS"])
    }

    @Test func settingsKeepWhatTheyCanRead() throws {
        var s = CropSettings()
        s.spec = .ratio(4, 5); s.overlay = .goldenSpiral; s.classic = true; s.shieldColor = RGB(1, 0, 0); s.fill = .contentAware
        #expect(try JSONDecoder().decode(CropSettings.self, from: JSONEncoder().encode(s)) == s)
        let odd = try JSONDecoder().decode(CropSettings.self, from: Data(#"{"classic":true,"overlay":"from the future","shieldOpacity":9}"#.utf8))
        #expect(odd.classic && odd.overlay == .thirds && odd.shieldOpacity == 1 && !odd.deletePixels)
    }

    // MARK: The box

    @Test func theBoxStartsAsTheLargestOfItsRatio() {
        #expect(CropBoxGeometry.start(CropSpec(), canvas: canvas) == TransformBox(rect: picture))
        #expect(CropBoxGeometry.start(.ratio(1, 1), canvas: canvas).uprightRect == CGRect(x: 100, y: 0, width: 400, height: 400))
        #expect(CropBoxGeometry.start(.ratio(3, 1), canvas: canvas).uprightRect == CGRect(x: 0, y: 100, width: 600, height: 200))
    }

    @Test(arguments: [-170.0, -90, -31.7, -3, 0.5, 12, 45, 88, 180]) func turningKeepsTheBoxOnThePicture(_ angle: Double) {
        let b = CropBoxGeometry.turned(TransformBox(rect: picture), to: angle, canvas: picture)
        #expect(CropBoxGeometry.isInside(b, picture) && b.rotation == angle)
        #expect(abs(b.width / b.height - 1.5) < 1e-9)
        // as large as it can be: some corner touches an edge
        #expect(b.corners.contains { abs($0.x) < 0.01 || abs($0.x - 600) < 0.01 || abs($0.y) < 0.01 || abs($0.y - 400) < 0.01 })
        // to be filled, or already past the edge: the size stays
        #expect(CropBoxGeometry.turned(TransformBox(rect: picture), to: angle, canvas: picture, keepSize: true).width == 600)
        #expect(CropBoxGeometry.turned(TransformBox(rect: picture.insetBy(dx: -50, dy: 0)), to: angle, canvas: picture).width == 700)
    }

    @Test func straighteningLevelsOrUprightsTheLine() throws {
        func a(_ x: Double, _ y: Double) -> Double? { CropBoxGeometry.straightenAngle(from: .zero, to: CGPoint(x: x, y: y)) }
        let right = try #require(a(100, 5)), left = try #require(a(-100, -5)), up = try #require(a(5, 100))
        #expect(abs(right - 2.8624) < 1e-3 && abs(left - 2.8624) < 1e-3)     // either way along it
        #expect(abs(up + 2.8624) < 1e-3)                                      // nearer upright
        #expect(a(100, 0) == 0 && a(0, 70) == 0 && a(0, 0) == nil)
        // the line comes out level
        let ang = try #require(a(200, 30))
        let m = DocumentOps.cropRemap(PhotonDocument(canvas: canvas, layers: []), to: picture, angle: ang).map
        #expect(abs(CGPoint(x: 100, y: 100).applying(m).y - CGPoint(x: 300, y: 130).applying(m).y) < 1e-6)
    }

    @Test func drawnBoxesHoldTheRatio() {
        #expect(CropBoxGeometry.drawn(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 40, y: 90), aspect: nil) == CGRect(x: 40, y: 90, width: 60, height: 10))
        let r = CropBoxGeometry.drawn(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 20, y: 90), aspect: 2)
        #expect(r == CGRect(x: 20, y: 60, width: 80, height: 40))
        #expect(CropBoxGeometry.drawn(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 120, y: 105), aspect: 1, fromCenter: true) == CGRect(x: 80, y: 80, width: 40, height: 40))
    }

    @Test func guidesFitTheBoxesShape() {
        for g in CropGuide.allCases {
            for o in 0..<g.orientations {
                for (a, b) in g.lines(orientation: o, aspect: 1.5) { #expect([a.x, a.y, b.x, b.y].allSatisfy { $0 >= -1e-9 && $0 <= 1 + 1e-9 }, "\(g)") }
                for p in g.spiral(orientation: o) ?? [] { #expect(p.x >= -1e-9 && p.x <= 1 + 1e-9 && p.y >= -1e-9 && p.y <= 1 + 1e-9) }
            }
        }
        // Diagonal at 45° on the picture; Triangle's short sides square to the long one
        for (a, b) in CropGuide.diagonal.lines(orientation: 0, aspect: 1.5) { #expect(abs(abs(b.x - a.x) * 1.5 - abs(b.y - a.y)) < 1e-9) }
        for o in 0...1 {
            let t = CropGuide.triangle.lines(orientation: o, aspect: 1.5).map { CGPoint(x: ($0.1.x - $0.0.x) * 1.5, y: $0.1.y - $0.0.y) }
            #expect(abs(t[0].x * t[1].x + t[0].y * t[1].y) < 1e-9 && abs(t[0].x * t[2].x + t[0].y * t[2].y) < 1e-9)
        }
        // the spiral is one unbroken curve
        let s = CropGuide.goldenSpiral.spiral() ?? []
        #expect(s.count > 50 && zip(s, s.dropFirst()).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.14 })
    }

    // MARK: Commit

    /// A 60×40 document: a pixel layer, its left half red and its right half blue.
    func painted() throws -> (PhotonDocument, DocumentRenderer, UUID) {
        let c = DocCanvas(width: 60, height: 40, ppi: 72)
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Crop-\(UUID().uuidString).photon", isDirectory: true))
        try p.ensureFolders()
        let l = DocLayer(.paint(PaintContent(width: 60, height: 40, transform: .centred(in: c))), name: "Px")
        var d = PhotonDocument(canvas: c, layers: [l])
        for (x, rgb) in [(0.0, RGB(1, 0, 0)), (30.0, RGB(0, 0, 1))] {
            PaintOps.append(.fill(PaintFill(color: rgb, area: DocumentSelection.rect(CGRect(x: x, y: 0, width: 30, height: 40), canvas: d.size))), to: l.id, in: &d)
        }
        return (d, DocumentRenderer(package: p), l.id)
    }
    func alpha(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Int, _ y: Int) -> Float {
        let w = d.canvas.width, h = d.canvas.height
        let p = TestImages.pixels(r.render(d, scale: 1).composited(over: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))))
        return p.p[(y * p.w + x) * 4 + 3]
    }

    @Test func croppingKeepsOrDeletesWhatsOutside() async throws {
        let (d, r, _) = try painted()
        let box = CGRect(x: 20, y: 10, width: 20, height: 20)
        for delete in [false, true] {
            let c = try await CropCommit(rect: box, deletePixels: delete).apply(to: d, renderer: r)
            #expect(c.doc.canvas.width == 20 && c.doc.canvas.height == 20 && c.trimmed.count == (delete ? 1 : 0))
            #expect(alpha(c.doc, r, 1, 1) > 0.99 && alpha(c.doc, r, 18, 18) > 0.99)
            // Reveal All: the rest is there, or it isn't
            let all = DocumentOps.revealAllRemap(c.doc)?.newSize ?? c.doc.size
            #expect(all == (delete ? CGSize(width: 20, height: 20) : CGSize(width: 60, height: 40)))
        }
    }

    @Test func aSizeResamplesAndSetsTheResolution() async throws {
        let (d, r, _) = try painted()
        let c = CropCommit(rect: CGRect(x: 10, y: 0, width: 40, height: 40), spec: .size(CropLength(1, .inch), CropLength(1, .inch), ppi: 100))
        #expect(!c.isSlow)
        let g = c.geometry(d).doc
        #expect(g.canvas.width == 100 && g.canvas.height == 100 && g.canvas.ppi == 100)
        #expect(alpha(g, r, 50, 50) > 0.99)
    }

    @Test func contentAwareFillsOnlyPastThePicture() async throws {
        let (d, r, _) = try painted()
        let c = try await CropCommit(rect: CGRect(x: -10, y: 0, width: 80, height: 40), fill: .contentAware).apply(to: d, renderer: r)
        #expect(c.doc.canvas.width == 80 && c.fillLayer != nil && c.doc.layers.count == 2)
        for x in [1, 5, 40, 75, 78] { #expect(alpha(c.doc, r, x, 20) > 0.99, "\(x)") }
        // inside the picture there's nothing to fill
        let inside = try await CropCommit(rect: CGRect(x: 5, y: 5, width: 20, height: 20), fill: .contentAware).apply(to: d, renderer: r)
        #expect(inside.fillLayer == nil && inside.doc.layers.count == 1)
        // turned past the edges: the four corners
        let turned = try await CropCommit(rect: CGRect(x: 0, y: 0, width: 60, height: 40), angle: 10, fill: .contentAware).apply(to: d, renderer: r)
        #expect(turned.fillLayer != nil)
        for (x, y) in [(0, 0), (59, 0), (0, 39), (59, 39)] { #expect(alpha(turned.doc, r, x, y) > 0.9, "\(x),\(y)") }
    }
}
