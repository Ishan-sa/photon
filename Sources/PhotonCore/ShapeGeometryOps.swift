import CoreGraphics
import Foundation

// Shape layer commands that touch the document (owner: shapes agent): editing a shape so its
// masks stay put, and Layer ▸ Rasterize ▸ Shape.

extension ShapeGeometry {
    /// Changes a shape layer's content. A shape's own space is its path's bounds, so when they
    /// change the layer's linked masks are re-expressed to stay where they are on the canvas.
    @discardableResult
    public static func update(_ id: UUID, in doc: inout PhotonDocument, _ change: (inout ShapeContent) -> Void) -> Bool {
        guard let l = doc.layer(id), case .shape(var s) = l.content else { return false }
        let before = s
        change(&s)
        guard s != before else { return true }
        var out = l
        out.content = .shape(s)
        if s.path.bounds.size != before.path.bounds.size || s.transform != before.transform {
            keepMasks(from: l, to: &out, in: doc)
        }
        doc.update(id) { $0 = out }
        return true
    }

    /// Gives layer `id` other content; its linked masks stay where they are on the canvas.
    public static func replaceContent(of id: UUID, with content: LayerContent, in doc: inout PhotonDocument, package: DocumentPackage?) {
        guard let l = doc.layer(id) else { return }
        var out = l
        out.content = content
        keepMasks(from: l, to: &out, in: doc, package: package)
        doc.update(id) { $0 = out }
    }

    /// Re-expresses `new`'s linked masks (copied from `old`) for its new content space.
    static func keepMasks(from old: DocLayer, to new: inout DocLayer, in doc: PhotonDocument, package: DocumentPackage? = nil) {
        if let m = old.mask, m.linked {
            let a = DocumentMaskSpace(layer: old, in: doc, linked: true), b = DocumentMaskSpace(layer: new, in: doc, linked: true)
            if a != b, let c = try? DocumentMaskOps.convert(m, from: a, to: b, canvas: doc.size, package: package) { new.mask = c }
        }
        if let m = old.filterMask, m.linked, new.filterMask != nil {
            let a = DocumentMaskSpace(layer: old, in: doc, linked: true), b = DocumentMaskSpace(layer: new, in: doc, linked: true)
            if a != b, let c = try? DocumentMaskOps.convert(m, from: a, to: b, canvas: doc.size, package: package) { new.filterMask = c }
        }
        if let vm = old.vectorMask, vm.linked, let p = PathEditing.canvasPath(ofVectorMaskOf: old, in: doc) {
            new.vectorMask = PathEditing.vectorMask(canvasPath: p, for: new, in: doc)
        }
    }

    /// Layer ▸ Rasterize ▸ Shape: the shape becomes a pixel layer holding its rendered fill and
    /// stroke (smart filters baked in). Name, opacity, Fill, blend, masks and styles stay on the layer.
    @discardableResult
    public static func rasterize(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Bool {
        guard let l = doc.layer(id), case .shape = l.content else { return false }
        try LayerRasterize.content(id, in: &doc, renderer: renderer)
        return true
    }
}
