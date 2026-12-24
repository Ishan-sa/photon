import CoreGraphics
import CoreImage
import Foundation

/// Photoshop's History Brush, non-destructively: a stroke on a paint layer carries the id of an
/// embedded raster of that layer as it was at the source History state (or snapshot), frozen into
/// the package when painting starts, and its dabs paint those pixels back (`PaintStroke.sourceAssetID`).
/// On any other kind of layer it paints the source state's composite into a new pixel layer at the
/// top of the stack, so the painted areas look as they did then and nothing is rasterized.
public enum DocHistoryBrush {
    /// Where the strokes go.
    public enum Target: Equatable, Sendable {
        /// The active paint layer, from its own earlier pixels.
        case layer(UUID)
        /// A new pixel layer at the top, from the source state's composite.
        case newLayer
        /// A History Brush layer made earlier (only composite strokes on it): more of the same.
        case composite(UUID)
    }

    public enum Refusal: Error, LocalizedError, Equatable {
        case noCorrespondingLayer
        case noCorrespondingChannel
        case canvasChanged
        case unreadable
        public var errorDescription: String? {
            switch self {
            case .noCorrespondingLayer: "Could not use the history brush because the history state does not contain a corresponding layer."
            case .noCorrespondingChannel: "Could not use the history brush because the history state does not contain a corresponding channel."
            case .canvasChanged: "Could not use the history brush because the history state has a different canvas size."
            case .unreadable: "Could not use the history brush because the history state couldn't be rendered."
            }
        }
    }

    /// The same refusal from Edit ▸ Fill ▸ History.
    struct FillRefusal: Error, LocalizedError {
        let why: Refusal
        var errorDescription: String? {
            why.errorDescription?.replacingOccurrences(of: "Could not use the history brush", with: "Could not complete the Fill command")
        }
    }

    /// Runs `body`, with Fill's words for what the History Brush refuses.
    static func filling<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as Refusal { throw FillRefusal(why: e) }
    }

    /// What painting layer `active` from `source` does: its own pixels when it is a paint layer that
    /// already existed in the source state as a paint layer, else a new layer from the composite.
    public static func target(active: UUID?, current: PhotonDocument, source: PhotonDocument) throws -> Target {
        let sameCanvas = source.canvas.width == current.canvas.width && source.canvas.height == current.canvas.height
        if let id = active, let l = current.layer(id), case .paint(let p) = l.content {
            if let then = source.layer(id), case .paint = then.content { return .layer(id) }
            if isCompositeLayer(p, canvas: current.canvas) {
                guard sameCanvas else { throw Refusal.canvasChanged }
                return .composite(id)
            }
            throw Refusal.noCorrespondingLayer
        }
        guard sameCanvas else { throw Refusal.canvasChanged }
        return .newLayer
    }

    /// A canvas-sized pixel layer holding only History Brush strokes and History fills (one these made).
    static func isCompositeLayer(_ p: PaintContent, canvas: DocCanvas) -> Bool {
        p.bitmapAssetID == nil && !p.items.isEmpty && p.width == canvas.width && p.height == canvas.height
            && p.transform == .centred(in: canvas)
            && p.items.allSatisfy { $0.sourceAssetID != nil }
    }

    /// Paint layer `id` as it was in `source`, drawn at `width`×`height` (the layer's content size
    /// now): the embedded bitmap and every item, nothing else (no mask, styles or opacity).
    public static func layerRaster(_ id: UUID, in source: PhotonDocument, width: Int, height: Int, renderer: DocumentRenderer) -> CGImage? {
        guard let l = source.layer(id), case .paint(let p) = l.content else { return nil }
        return renderer.paintPicture(p, w: max(1, width), h: max(1, height), format: source.canvas.pixelFormat)
    }

    /// The raster a History Brush stroke on `target` samples, frozen into the package; its asset id.
    public static func freezeSource(for target: Target, current: PhotonDocument, source: PhotonDocument,
                                    renderer: DocumentRenderer) throws -> String {
        switch target {
        case .layer(let id):
            guard let l = current.layer(id), case .paint(let p) = l.content else { throw Refusal.noCorrespondingLayer }
            guard let img = layerRaster(id, in: source, width: p.width, height: p.height, renderer: renderer) else { throw Refusal.unreadable }
            return try renderer.package.addAsset(image: img, format: current.canvas.pixelFormat)
        case .newLayer, .composite:
            return try DocumentLayerOps.renderAsset(source, ids: nil, renderer: renderer)
        }
    }

    /// Edit ▸ Fill ▸ History: `area` (canvas-normalised) of the layer as it was in `source`, or of the
    /// composite on a new layer at the top. Returns the layer that got it.
    public static func fill(_ area: Mask, active: UUID?, source: PhotonDocument, opacity: Double = 1, preserveTransparency: Bool = false,
                            how: FillMode = .normal, channels: ColorChannels? = nil, in d: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        let (target, picture): (Target, String) = try filling {
            let t: Target = try Self.target(active: active, current: d, source: source)
            return (t, try freezeSource(for: t, current: d, source: source, renderer: renderer))
        }
        let id: UUID
        switch target {
        case .layer(let l), .composite(let l): id = l
        case .newLayer:
            if how.needsTransparency { throw FillMode.Refusal.needsTransparency }
            id = insertLayer(in: &d)
            // it has nothing of its own to mix with: it mixes with what is under it
            if case .blend(let m) = how, m != .normal { d.update(id) { $0.blend = m } }
        }
        return try DocumentSelection.paintFill(area, color: .black, opacity: opacity, layer: id, in: &d, package: renderer.package,
                                               preserveTransparency: preserveTransparency, channels: channels,
                                               how: target == .newLayer ? .normal : how, source: picture)
    }

    /// The new pixel layer the composite is painted into ("History Brush"), canvas-sized, at the top.
    @discardableResult
    public static func insertLayer(in doc: inout PhotonDocument) -> UUID {
        var l = DocumentLayerOps.makePixelLayer(in: doc)
        l.name = doc.uniqueName("History Brush")
        doc.layers.append(l)
        return l.id
    }

    /// A History Brush stroke through canvas-px `points` on paint layer `layer`, painting `source`.
    /// The Eraser's Erase to History paints these too, with its Pencil (`aliased`) or Block
    /// (`square`) tip. A layer with Lock Transparent Pixels gets colours back, not transparency.
    public static func stroke(_ points: [CGPoint], pressures: [Double]? = nil, layer: DocLayer, in d: PhotonDocument,
                              source: String, diameter: Double, hardness: Double, opacity: Double, flow: Double,
                              spacing: Double?, clip: Mask?, aliased: Bool = false, square: Bool = false,
                              pressure: PenPressure = .size) -> PaintStroke {
        var s = PaintOps.stroke(points, pressures: pressures, layer: layer, in: d, color: .black, diameter: diameter,
                                hardness: hardness, opacity: opacity, flow: flow, spacing: spacing, aliased: aliased,
                                erase: false, clip: clip, square: square, pressure: pressure)
        s.sourceAssetID = source
        return s
    }
}
