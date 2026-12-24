import CoreGraphics
import Foundation

// The Patch and Content-Aware Move tools on an alpha channel or a layer mask: the channel is worked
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

    private static func rework(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                               _ body: (inout PhotonDocument, UUID?) throws -> Void) throws {
        var d = try document(of: id, in: doc, package: renderer.package)
        try body(&d, d.layers.last?.id)
        try take(d, into: id, in: &doc, renderer: renderer)
    }
}
