import CoreImage
import Foundation
import PhotonCore

/// What masks on a document read ("what a mask sees", in the design doc): the layer's own pixels
/// for image layers, the composite below for every other kind. Plain functions on values, so
/// they run off the main thread.
enum DocMaskEngine {
    /// Every layer under `id` in stacking order, groups included (what Retouch samples and what a
    /// mask on a non-image layer reads).
    static func idsBelow(_ id: UUID, in doc: PhotonDocument) -> Set<UUID> {
        let all = doc.allLayers
        guard let i = all.firstIndex(where: { $0.id == id }) else { return [] }
        return Set(all[..<i].map(\.id))
    }

    static func isRAW(_ name: String) -> Bool {
        PhotoScanner.rawExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// An image layer's own developed pixels at about `maxEdge` (extent at the origin, content aspect).
    static func layerPixels(_ ic: ImageContent, package: DocumentPackage, maxEdge: CGFloat) -> CIImage? {
        let url = package.assetURL(ic.assetID)
        guard let src = try? SourceImage(url: url, isRAW: isRAW(ic.assetID)) else { return nil }
        let img = Pipeline.render(src, ic.settings, maxDimension: maxEdge)
        let e = img.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let k = min(1, maxEdge / max(ic.contentSize.width, ic.contentSize.height))
        let w = (ic.contentSize.width * k).rounded(), h = (ic.contentSize.height * k).rounded()
        return img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: w / e.width, y: h / e.height)))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// What `layer`'s mask reads, on the canvas at `scale` (Core Image coordinates, extent at the origin).
    static func canvasBase(for layer: DocLayer, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CIImage {
        if case .image = layer.content {
            return renderer.render(doc, layers: [layer.id], scale: scale)
        }
        return renderer.render(doc, layers: idsBelow(layer.id, in: doc), scale: scale)
    }

    /// What `layer`'s mask reads, in the mask's own space at about `maxEdge` px on the long side.
    static func base(for layer: DocLayer, space: DocumentMaskSpace, doc: PhotonDocument,
                     renderer: DocumentRenderer, maxEdge: CGFloat) -> CIImage {
        let k = min(1, maxEdge / max(space.size.width, space.size.height))
        let rect = CGRect(x: 0, y: 0, width: max(1, (space.size.width * k).rounded()), height: max(1, (space.size.height * k).rounded()))
        if case .image(let ic) = layer.content, !space.isCanvas,
           let px = layerPixels(ic, package: renderer.package, maxEdge: max(rect.width, rect.height)) {
            return px.transformed(by: CGAffineTransform(scaleX: rect.width / px.extent.width, y: rect.height / px.extent.height))
                .cropped(to: rect)
        }
        // on the canvas, then (for layer-space masks) pulled back into the layer's space
        let canvasScale = space.isCanvas ? k : min(1, k / space.scale)
        let onCanvas = canvasBase(for: layer, doc: doc, renderer: renderer, scale: canvasScale)
        if space.isCanvas { return onCanvas.cropped(to: rect) }
        let t = space.ciTransform(maskScale: k, canvasHeight: CGFloat(doc.canvas.height), scale: canvasScale)
        return onCanvas.clampedToExtent().transformed(by: t.inverted()).cropped(to: rect)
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
