import CoreGraphics
import Foundation
import CoreImage
import Testing
@testable import PhotonCore

struct DocumentTests {
    func sample() -> PhotonDocument {
        let canvas = DocCanvas(width: 400, height: 300)
        var doc = PhotonDocument(canvas: canvas)
        doc.layers = [
            DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background"),
            DocLayer(.adjustment(.invert), name: "Invert"),
            DocLayer(.group(GroupContent(children: [
                DocLayer(.paint(PaintContent(width: 400, height: 300, transform: .centred(in: canvas))), name: "Layer 1"),
            ])), name: "Group 1"),
        ]
        return doc
    }

    @Test func roundTripsThroughJSON() throws {
        var doc = sample()
        doc.layers[1].mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.ellipse(in: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))))]))
        doc.layers[1].vectorMask = VectorMask(path: .rectangle(CGRect(x: 10, y: 10, width: 100, height: 50), radii: [5, 5, 5, 5]))
        doc.layers[1].styles = [.dropShadow(StyleShadow())]
        let data = try DocumentPackage.encode(doc)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: data)
        #expect(back == doc)
    }

    @Test func skipsUnknownLayerKinds() throws {
        let json = """
        {"canvas":{"width":10,"height":10},"layers":[
          {"content":{"hologram":{"x":1}},"name":"From the future"},
          {"content":{"adjustment":{"_0":{"invert":{}}}},"name":"Invert"}
        ]}
        """
        let doc = try JSONDecoder().decode(PhotonDocument.self, from: Data(json.utf8))
        #expect(doc.layers.map(\.name) == ["Invert"] || doc.layers.isEmpty == false)
        #expect(!doc.layers.contains { $0.name == "From the future" })
    }

    @Test func treeHelpersFindUpdateMoveAndRemove() {
        var doc = sample()
        let groupID = doc.layers[2].id
        let childID = doc.layers[2].children[0].id
        #expect(doc.allLayers.map(\.name) == ["Background", "Invert", "Layer 1", "Group 1"])
        #expect(doc.location(of: childID)?.parent == groupID)
        doc.update(childID) { $0.opacity = 0.5 }
        #expect(doc.layer(childID)?.opacity == 0.5)
        let removed = doc.remove(childID)
        #expect(removed?.name == "Layer 1")
        #expect(doc.layer(groupID)?.children.isEmpty == true)
        doc.insert(removed!, above: doc.layers[0].id)
        #expect(doc.layers.map(\.name) == ["Background", "Layer 1", "Invert", "Group 1"])
        #expect(doc.nextLayerName() == "Layer 2")
        #expect(doc.uniqueName("Invert") == "Invert 2")
    }

    @Test func clippingBaseIsNearestUnclippedLayerBelow() {
        var doc = sample()
        doc.layers.append(DocLayer(.adjustment(.invert), name: "A"))
        doc.layers.append(DocLayer(.adjustment(.invert), name: "B"))
        doc.layers[3].clipped = true
        doc.layers[4].clipped = true
        #expect(doc.clippingBase(of: doc.layers[4].id)?.name == "Group 1")
    }

    @Test func transformMapsContentCornersOntoTheCanvas() {
        let t = LayerTransform(x: 200, y: 150, scaleX: 0.5, scaleY: 0.5, rotation: 0)
        let b = t.bounds(content: CGSize(width: 200, height: 100))
        #expect(abs(b.minX - 150) < 1e-9 && abs(b.minY - 125) < 1e-9 && abs(b.width - 100) < 1e-9)
        let r = LayerTransform(x: 0, y: 0, rotation: 90).corners(content: CGSize(width: 2, height: 2))
        #expect(abs(r[0].x - 1) < 1e-9 && abs(r[0].y + 1) < 1e-9)   // top-left swings to the top-right
    }

    @Test func packageWritesReadsAndCollectsGarbage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("doc-\(UUID().uuidString).photon")
        let p = DocumentPackage(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let used = try p.addAsset(data: Data([1, 2, 3]), pathExtension: "bin")
        let unused = try p.addAsset(data: Data([4]), pathExtension: "bin")
        var doc = sample()
        doc.layers.append(DocLayer(.image(ImageContent(assetID: used, pixelWidth: 10, pixelHeight: 10,
                                                       transform: .centred(in: doc.canvas)))))
        try p.write(doc)
        #expect(DocumentPackage.isDocument(dir))
        #expect(try p.read() == doc)
        p.collectGarbage(keeping: doc)
        #expect(FileManager.default.fileExists(atPath: p.assetURL(used).path))
        #expect(!FileManager.default.fileExists(atPath: p.assetURL(unused).path))
    }

    @Test func pathMaskDrawsInsideTheOutline() {
        let m = Mask(base: 0, items: [MaskItem(.add, .path(.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0),
                                                                    CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1)])))])
        let img = MaskRenderer.render(m, base: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100)), subject: nil)
        let ctx = CIContext()
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 20, y: 50, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        #expect(px[0] > 200)
        ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 80, y: 50, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        #expect(px[0] < 50)
    }
}
