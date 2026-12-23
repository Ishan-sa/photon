import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Frames: made empty, filled, sized, moved with and without their picture, and taken off.
struct LayerFramesTests {
    static let box = CGRect(x: 20, y: 30, width: 100, height: 60)

    func doc() throws -> (PhotonDocument, UUID) {
        var d = PhotonDocument(canvas: DocCanvas(width: 300, height: 200))
        let f = try FrameOps.empty(.rectangle(Self.box), shape: .rectangle, in: d)
        d.insert(f)
        return (d, f.id)
    }
    func image(_ w: Int, _ h: Int, name: String = "Photo") -> DocLayer {
        DocLayer(.image(ImageContent(assetID: "a.png", originalName: name + ".png", pixelWidth: w, pixelHeight: h, transform: LayerTransform(x: 150, y: 100))), name: name)
    }
    func rect(_ d: PhotonDocument, _ id: UUID) -> CGRect? { d.layer(id).flatMap { FrameOps.rect(of: $0, in: d) } }
    func near(_ a: CGRect?, _ b: CGRect) -> Bool { a.map { abs($0.minX - b.minX) + abs($0.minY - b.minY) + abs($0.width - b.width) + abs($0.height - b.height) < 1e-6 } ?? false }

    @Test func emptyOne() throws {
        let (d, id) = try doc()
        let l = try #require(d.layer(id))
        #expect(l.isEmptyFrame && l.name == "Frame 1" && l.kindLabel == "Frame" && near(rect(d, id), Self.box))
        #expect(FrameOps.nextName(in: d) == "Frame 2")
        #expect(FrameOps.frame(at: CGPoint(x: 30, y: 40), in: d)?.id == id && FrameOps.frame(at: CGPoint(x: 5, y: 5), in: d) == nil)
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d)) == d)
        #expect(throws: FrameOps.FrameError.self) { try FrameOps.empty(.rectangle(.zero), shape: .rectangle, in: d) }
    }

    @Test func filledAndSized() throws {
        var (d, id) = try doc()
        try FrameOps.place(image(400, 400), in: id, doc: &d)
        var l = try #require(d.layer(id))
        #expect(l.isFrame && !l.isEmptyFrame && l.name == "Photo Frame" && l.id == id && near(rect(d, id), Self.box))
        #expect(near(DocumentRenderer.bounds(of: l, in: d), CGRect(x: 20, y: 10, width: 100, height: 100)))      // covers it
        try FrameOps.fit(.fit, id, in: &d)
        l = d.layer(id)!
        #expect(near(DocumentRenderer.bounds(of: l, in: d), CGRect(x: 40, y: 30, width: 60, height: 60)) && near(rect(d, id), Self.box))
        // the frame's new box leaves the picture alone
        try FrameOps.setRect(id, CGRect(x: 10, y: 10, width: 200, height: 50), in: &d)
        #expect(near(rect(d, id), CGRect(x: 10, y: 10, width: 200, height: 50)) && near(DocumentRenderer.bounds(of: d.layer(id)!, in: d), CGRect(x: 40, y: 30, width: 60, height: 60)))
        // another picture takes its place, and the name; a name given stays
        try FrameOps.place(image(10, 20, name: "Two"), in: id, doc: &d)
        #expect(d.layer(id)?.name == "Two Frame")
        d.update(id) { $0.name = "Hero" }
        try FrameOps.place(image(10, 20, name: "Three"), in: id, doc: &d)
        #expect(d.layer(id)?.name == "Hero")
        try FrameOps.clear(id, in: &d)
        #expect(d.layer(id)?.isEmptyFrame == true && near(rect(d, id), CGRect(x: 10, y: 10, width: 200, height: 50)))
        #expect(throws: FrameOps.FrameError.self) { try FrameOps.fit(.fill, id, in: &d) }
    }

    @Test func movedTogetherOrInside() throws {
        var (d, id) = try doc()
        try FrameOps.place(image(400, 400), in: id, doc: &d)
        d.update(id) { $0.content.transform?.x += 15 }
        #expect(near(rect(d, id), Self.box.offsetBy(dx: 15, dy: 0)))
        var l = d.layer(id)!
        try DocumentMaskOps.setVectorMaskLinked(false, layer: &l, in: d)
        d.update(id) { $0 = l }
        #expect(near(rect(d, id), Self.box.offsetBy(dx: 15, dy: 0)))
        d.update(id) { $0.content.transform?.x += 40 }
        #expect(near(rect(d, id), Self.box.offsetBy(dx: 15, dy: 0)))
    }

    @Test func overALayerAndOffAgain() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 300, height: 200))
        let i = image(100, 100)
        d.insert(i)
        try FrameOps.mask(i.id, with: .ellipse(in: Self.box), shape: .ellipse, in: &d)
        #expect(d.layer(i.id)?.isFrame == true && d.layer(i.id)?.frame?.shape == .ellipse && d.layer(i.id)?.content == i.content)
        #expect(throws: FrameOps.FrameError.self) { try FrameOps.mask(i.id, with: .rectangle(Self.box), shape: .rectangle, in: &d) }
        try FrameOps.remove(i.id, in: &d)
        #expect(d.layer(i.id) == i)
        // the mask deleted some other way: no frame either
        try FrameOps.mask(i.id, with: .rectangle(Self.box), shape: .rectangle, in: &d)
        d.update(i.id) { $0.vectorMask = nil }
        #expect(d.layer(i.id)?.frame == nil)
        let e = try FrameOps.empty(.rectangle(Self.box), shape: .rectangle, in: d)
        d.insert(e)
        try FrameOps.remove(e.id, in: &d)
        #expect(d.layer(e.id) == nil)
    }

    @Test func fromAShape() throws {
        var d = PhotonDocument(canvas: DocCanvas(width: 300, height: 200))
        let tri = VectorPath(subpaths: [.init(nodes: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 0, y: 40)].map { PathNode($0) }, closed: true)])
        let s = DocLayer(.shape(ShapeContent(path: tri, fill: FillContent(.solid(.black)), transform: LayerTransform(x: 100, y: 100))), name: "Tri")
        d.insert(s)
        try FrameOps.convert(s.id, in: &d)
        #expect(d.layer(s.id)?.isEmptyFrame == true && d.layer(s.id)?.frame?.shape == .custom && near(rect(d, s.id), CGRect(x: 75, y: 80, width: 50, height: 40)))
        let g = DocLayer(.fill(FillContent(.solid(.black))), name: "F")
        d.insert(g)
        #expect(throws: FrameOps.FrameError.self) { try FrameOps.convert(g.id, in: &d) }
    }

    @Test func recordedInActions() throws {
        var (d, id) = try doc()
        let was = d.layer(id)!
        try FrameOps.place(image(400, 400), in: id, doc: &d)
        d.update(id) { $0.frame = LayerFrame(.ellipse) }
        let patch = try #require(DocLayerPatch.between(was, d.layer(id)!))
        var l = was
        patch.apply(to: &l)
        #expect(l == d.layer(id))
    }

    /// Drawn: the picture inside the outline only; an empty frame draws nothing.
    @Test func drawn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = DocumentPackage(directory: dir)
        try p.ensureFolders()
        let ctx = CIContext()
        let red = ctx.createCGImage(CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 50)), from: CGRect(x: 0, y: 0, width: 50, height: 50))!
        var (d, id) = try doc()
        func alpha(_ x: Int, _ y: Int) throws -> UInt8 {
            let img = DocumentRenderer(package: p).render(d, scale: 1)
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 199 - y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return px[3]
        }
        #expect(try alpha(60, 60) == 0)
        try FrameOps.place(DocumentFactory.imageLayer(for: red, name: "Red", canvas: d.canvas, into: p), in: id, doc: &d)
        let inside = try alpha(60, 60), above = try alpha(60, 20), left = try alpha(10, 60)
        #expect(inside == 255 && above == 0 && left == 0)
    }
}
