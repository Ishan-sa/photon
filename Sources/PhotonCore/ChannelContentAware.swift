import CoreGraphics
import Foundation

// Content-Aware Fill, Patch and Content-Aware Move on an alpha channel or a layer mask: the channel is worked
// on as a picture of its own (`document(of:)`), so both read and change only its greys.

extension DocumentChannels {
    /// The Patch tool: `sel` dragged by `offset` canvas px.
    public static func patch(_ sel: Mask, offset: CGPoint, options: ContentAwarePatchOp.Options, on id: UUID, in doc: inout PhotonDocument,
                             renderer: DocumentRenderer) throws {
        try rework(id, in: &doc, renderer: renderer) { d, active in
            let p = try ContentAwareTools.patch(sel, offset: offset, options: options, in: d, active: active, renderer: renderer)
            try ContentAwareTools.addPatch(p, options: options, active: active, in: &d, package: renderer.package)
        }
    }

    /// The Content-Aware Move tool (Move or Extend).
    public static func contentAwareMove(_ sel: Mask, offset: CGPoint, options: ContentAwareMoveOp.Options, on id: UUID, in doc: inout PhotonDocument,
                                        renderer: DocumentRenderer) throws {
        try rework(id, in: &doc, renderer: renderer) { d, active in
            let p = try ContentAwareTools.move(sel, offset: offset, options: options, in: d, active: active, renderer: renderer)
            try ContentAwareTools.addMove(p, options: options, active: active, in: &d, renderer: renderer)
        }
    }

    /// Edit ▸ Fill ▸ Content-Aware: `sel` filled from the rest of the channel, with the Fill dialog's Mode and Opacity.
    public static func contentAwareFill(_ sel: Mask, settings: ContentAwareFillSettings = .init(), strokes: [ContentAwareSamplingStroke] = [],
                                        mode: BlendMode = .normal, opacity: Double = 1, on id: UUID, in doc: inout PhotonDocument,
                                        renderer: DocumentRenderer) throws {
        try rework(id, in: &doc, renderer: renderer) { d, active in
            let fmt = d.canvas.pixelFormat
            let comp = ContentAwareDocument.composite(d, upTo: active, renderer: renderer)
            let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: renderer.package)
            let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: settings, strokes: strokes,
                                                   maxEdge: ContentAwareFillOp.fullQualityEdge, composite: comp, format: fmt)
            let patch = try ContentAwareFillOp.synthesised(plan, composite: comp, settings: settings, format: fmt).patch
            let made = try ContentAwareDocument.applyFill(patch, selection: sel, output: .newLayer, active: active, in: &d, renderer: renderer)
            d.update(made) { $0.blend = mode; $0.opacity = opacity }
        }
    }

    private static func rework(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                               _ body: (inout PhotonDocument, UUID?) throws -> Void) throws {
        var d = try document(of: id, in: doc, package: renderer.package)
        try body(&d, d.layers.last?.id)
        try take(d, into: id, in: &doc, renderer: renderer)
    }
}
