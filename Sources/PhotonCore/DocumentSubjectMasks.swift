import CoreImage
import Foundation

// What a document layer's mask reads, and Select Subject's engine for document masks that are
// written without the app (photon-cli / photon-mcp `doc mask … subject`). Shared by the app's
// mask tools (DocMaskEngine) and the agents, so both read the same pixels.

/// What masks on a document read ("what a mask sees", in the design doc): the layer's own pixels
/// for image layers, the composite below for every other kind. Plain functions on values, so
/// they run off the main thread.
public enum DocumentMaskBase {
    /// Every layer under `id` in stacking order, groups included.
    public static func idsBelow(_ id: UUID, in doc: PhotonDocument) -> Set<UUID> {
        let all = doc.allLayers
        guard let i = all.firstIndex(where: { $0.id == id }) else { return [] }
        return Set(all[..<i].map(\.id))
    }

    public static func isRAW(_ name: String) -> Bool {
        PhotoScanner.rawExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// An image layer's own developed pixels at about `maxEdge` (extent at the origin, content aspect).
    public static func layerPixels(_ ic: ImageContent, package: DocumentPackage, maxEdge: CGFloat) -> CIImage? {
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
    public static func canvasBase(for layer: DocLayer, doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat) -> CIImage {
        if case .image = layer.content {
            return renderer.render(doc, layers: [layer.id], scale: scale)
        }
        return renderer.render(doc, layers: idsBelow(layer.id, in: doc), scale: scale)
    }

    /// What `layer`'s mask reads, in the mask's own space at about `maxEdge` px on the long side.
    public static func base(for layer: DocLayer, space: DocumentMaskSpace, doc: PhotonDocument,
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
}

/// What freezing a mask's subject items did.
public struct DocumentSubjectFreeze: Sendable {
    /// Subject / Background items now frozen (0 when they stay live recipes for Apple Vision).
    public let frozen: Int
    /// The engine that worked the subject out ("vision", "model", "fal"…) and its name.
    public let engine: String
    public let engineName: String
    /// A fallback or a setting that couldn't be honoured, said the way the app says it.
    public let notice: String?
}

extension DocumentMasks {
    /// Select Subject and Select Background items of `layer`'s mask, worked out with the Select
    /// Subject engine `choice` (the app's setting for `.auto`, with the same fallback chain:
    /// cloud → device → Apple Vision) and frozen into the package the way the app's Select ▸
    /// Subject on a mask does: each becomes a raster with its recipe kept, so Properties ▸
    /// Recompute runs it again. When only Apple Vision would run, the items stay live recipes
    /// (the renderer runs Vision itself, as it always has) and `frozen` is 0.
    /// Returns the new mask and what happened, or nil if the mask has no such items.
    public static func freezeSubjectItems(of layer: DocLayer, in doc: PhotonDocument, package: DocumentPackage,
                                          choice: SubjectEngineChoice) async throws -> (LayerMask, DocumentSubjectFreeze)? {
        guard var lm = layer.mask else { return nil }
        let live = lm.mask.items.indices.filter { usesSubject(lm.mask.items[$0].shape) }
        guard !live.isEmpty else { return nil }
        let plan = SubjectEngines.plan(choice)
        if plan.isVisionOnly {
            return (lm, DocumentSubjectFreeze(frozen: 0, engine: plan.primary.id, engineName: plan.primary.name, notice: plan.note))
        }
        let space = DocumentMaskSpace(layer: layer, in: doc)
        let renderer = DocumentRenderer(package: package)
        let base = DocumentMaskBase.base(for: layer, space: space, doc: doc, renderer: renderer, maxEdge: frozenMaxEdge)
        guard let cg = SubjectEngines.cgImage(base, maxEdge: frozenMaxEdge) else {
            throw DocumentError.unreadable(package.directory, "couldn't render what the mask of “\(layer.name)” reads")
        }
        let run = await SubjectEngines.run(cg, plan: plan)
        // the subject for this one freeze: every subject / background item reads it
        let key = "doc-subject-" + UUID().uuidString
        SubjectMasker.prime(key, SubjectEngines.ciImage(run.mask))
        defer { SubjectMasker.forget(key) }
        let small = CIImage(cgImage: cg).cropped(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        for i in live {
            let shape = lm.mask.items[i].shape
            let m = compute(shape, base: small, key: key)
            let id = try package.freezeMask(m.cropped(to: small.extent))
            lm.mask.items[i].shape = .raster(id: id)
            lm.recipes[id] = shape
        }
        return (lm, DocumentSubjectFreeze(frozen: live.count, engine: run.engineID, engineName: run.engineName, notice: run.notice))
    }
}
