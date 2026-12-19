import CoreImage
import Foundation
import PhotonCore

/// What masks on a document read ("what a mask sees", in the design doc): the layer's own pixels
/// for image layers, the composite below for every other kind. Plain functions on values, so
/// they run off the main thread.
enum DocMaskEngine {
    // What a mask reads is shared with the agents (PhotonCore's DocumentMaskBase).

    /// Every layer under `id` in stacking order, groups included (what Retouch samples and what a
    /// mask on a non-image layer reads).
    static func idsBelow(_ id: UUID, in doc: PhotonDocument) -> Set<UUID> { DocumentMaskBase.idsBelow(id, in: doc) }

    static func isRAW(_ name: String) -> Bool { DocumentMaskBase.isRAW(name) }

    /// An image layer's own developed pixels at about `maxEdge` (extent at the origin, content aspect).
    static func layerPixels(_ ic: ImageContent, package: DocumentPackage, maxEdge: CGFloat) -> CIImage? {
        DocumentMaskBase.layerPixels(ic, package: package, maxEdge: maxEdge)
    }

    /// What `layer`'s mask reads, on the canvas at `scale` (Core Image coordinates, extent at the origin).
    static func canvasBase(for layer: DocLayer, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CIImage {
        DocumentMaskBase.canvasBase(for: layer, doc: doc, renderer: renderer, scale: scale)
    }

    /// What `layer`'s mask reads, in the mask's own space at about `maxEdge` px on the long side.
    static func base(for layer: DocLayer, space: DocumentMaskSpace, doc: PhotonDocument,
                     renderer: DocumentRenderer, maxEdge: CGFloat) -> CIImage {
        DocumentMaskBase.base(for: layer, space: space, doc: doc, renderer: renderer, maxEdge: maxEdge)
    }

    /// The layer's mask on the canvas (grey, extent canvas × scale), as the overlay and mask
    /// thumbnail show it. Uses the compositor's when it has one.
    static func maskOnCanvas(_ layerID: UUID, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CIImage? {
        if let m = renderer.maskImage(layerID, in: doc, scale: scale) { return m }
        guard let layer = doc.layer(layerID), let lm = layer.mask else { return nil }
        let base = DocumentMasks.readsImage(lm.mask) ? canvasBase(for: layer, doc: doc, renderer: renderer, scale: scale) : nil
        var m = DocumentMasks.render(lm, layer: layer, canvas: doc.canvas, scale: scale, base: base,
                                     package: renderer.package, key: layerID.uuidString)
        if !lm.enabled { m = CIImage(color: .white).cropped(to: m.extent) }
        return m
    }

    /// A Photoshop-style red overlay (red where the mask hides), as a CGImage of the canvas at `scale`.
    static func redOverlay(_ layerID: UUID, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CGImage? {
        guard let m = maskOnCanvas(layerID, doc: doc, renderer: renderer, scale: scale) else { return nil }
        let red = m.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: -0.5, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 0, z: 0, w: 0.5),
        ]).cropped(to: m.extent)
        return DocumentRenderer.context.createCGImage(red, from: m.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
