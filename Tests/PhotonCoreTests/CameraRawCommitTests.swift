import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

struct CameraRawCommitTests {
    func sample() -> (PhotonDocument, image: UUID, paint: UUID) {
        let canvas = DocCanvas(width: 400, height: 300)
        let image = DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: 200, pixelHeight: 100,
                                                 transform: LayerTransform(x: 120, y: 80, scaleX: 0.5, scaleY: 0.5))), name: "Photo")
        let paint = DocLayer(.paint(PaintContent(width: 400, height: 300, transform: .centred(in: canvas))), name: "Layer 1")
        var doc = PhotonDocument(canvas: canvas)
        doc.layers = [image, DocLayer(.group(GroupContent(children: [paint])), name: "Group 1")]
        return (doc, image.id, paint.id)
    }

    @Test func putsSettingsOnTheImageLayer() {
        var (doc, image, _) = sample()
        var e = EditSettings()
        e.light.exposure = 1.25
        let ok = doc.applyCameraRaw(e, size: CGSize(width: 200, height: 100), to: image)
        #expect(ok)
        #expect(doc.cameraRawSettings(of: image)?.light.exposure == 1.25)
        guard case .image(let c)? = doc.layer(image)?.content else { Issue.record("not an image"); return }
        #expect(c.pixelWidth == 200 && c.pixelHeight == 100)
    }

    @Test func sizeFollowsAndTransformStays() {
        var (doc, image, _) = sample()
        let before = doc.layer(image)?.content.transform
        let ok = doc.applyCameraRaw(EditSettings(), size: CGSize(width: 100, height: 200), to: image)
        #expect(ok)
        guard case .image(let c)? = doc.layer(image)?.content else { Issue.record("not an image"); return }
        #expect(c.pixelWidth == 100 && c.pixelHeight == 200)
        #expect(c.transform == before)
    }

    @Test func refusesOtherLayers() {
        var (doc, _, paint) = sample()
        let original = doc
        let paintOK = doc.applyCameraRaw(EditSettings(), size: nil, to: paint)
        let missingOK = doc.applyCameraRaw(EditSettings(), size: nil, to: UUID())
        #expect(!paintOK && !missingOK)
        #expect(doc == original)
        #expect(doc.cameraRawSettings(of: paint) == nil)
    }
}
