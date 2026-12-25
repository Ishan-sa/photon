import CoreGraphics
import CoreImage
import Foundation

// Layer menu commands that work on the layers themselves: Delete ▸ Hidden Layers, Arrange ▸
// Reverse, Combine Shapes and Layer Mask ▸ From Transparency.

extension DocumentLayerOps {
    /// Delete ▸ Hidden Layers: the layers whose own eye is off (a hidden group counts once).
    public static func hiddenLayers(in doc: PhotonDocument) -> [UUID] {
        topmost(doc.allLayers.filter { !$0.visible }.map(\.id), in: doc)
    }

    /// Arrange ▸ Reverse needs two selected layers in one group.
    public static func canReverse(_ ids: [UUID], in doc: PhotonDocument) -> Bool {
        var seen: Set<UUID?> = []
        return topmost(ids, in: doc).contains { id in
            guard let l = doc.layer(id), !l.isBackground, let at = doc.location(of: id) else { return false }
            return !seen.insert(at.parent).inserted
        }
    }

    // MARK: Combine Shapes

    /// The shape layers Combine Shapes would join, bottom to top; nil when it can't run (two or
    /// more, all shapes, all in one group).
    public static func combinableShapes(_ ids: [UUID], in doc: PhotonDocument) -> [UUID]? {
        let ids = topmost(ids, in: doc)
        guard ids.count > 1 else { return nil }
        let places = ids.compactMap { doc.location(of: $0) }
        guard places.count == ids.count, Set(places.map(\.parent)).count == 1 else { return nil }
        for id in ids {
            guard let l = doc.layer(id), case .shape(let s) = l.content, !s.path.isEmpty, !l.locks.all, !l.locks.position else { return nil }
        }
        return doc.children(of: places[0].parent).map(\.id).filter(ids.contains)
    }

    /// Combine Shapes: one shape layer, where the topmost was and looking like it, whose components
    /// are all of theirs. The front ones work on what's below them by `op`. Returns its id.
    @discardableResult
    public static func combineShapes(_ ids: [UUID], _ op: PathOperation, in doc: inout PhotonDocument) -> UUID? {
        guard let ids = combinableShapes(ids, in: doc), let last = ids.last, var top = doc.layer(last), case .shape(var s) = top.content else { return nil }
        let shapes = ids.compactMap { id -> VectorPath? in
            guard case .shape(let one) = doc.layer(id)?.content else { return nil }
            var p = ShapeGeometry.canvasPath(one)
            p.subpaths.removeAll { $0.nodes.isEmpty }
            return p
        }
        let path = combined(shapes, op)
        let A = ShapeGeometry.toCanvas(s)
        guard abs(A.a * A.d - A.b * A.c) > 1e-12 else { return nil }         // squeezed flat: there is no way back to its own space
        _ = ShapeGeometry.setCanvasPath(path, on: &s)
        s.live = nil; s.arrows = nil; s.psd = nil
        top.content = .shape(s)
        let out = top
        doc.update(last) { $0 = out }
        delete(ids.dropLast().map { $0 }, in: &doc)
        return last
    }

    /// Paths, bottom to top, as one. Every component stays as it was drawn when that can say it;
    /// a front shape of several components that work on each other makes it one outline.
    static func combined(_ paths: [VectorPath], _ op: PathOperation) -> VectorPath {
        func simple(_ p: VectorPath) -> Bool {
            p.subpaths.count == 1 || op == .combine && !p.evenOdd && p.subpaths.dropFirst().allSatisfy { $0.operation == .combine }
        }
        guard let first = paths.first else { return VectorPath() }
        if !first.evenOdd, paths.dropFirst().allSatisfy(simple) {
            var out = first
            for p in paths.dropFirst() {
                for var sub in p.subpaths { sub.operation = op; out.subpaths.append(sub) }
            }
            return out
        }
        let whole = paths.dropFirst().reduce(first.outline) { $0.taking($1.outline, op) }
        // contours that never cross: each one turns what's inside it over, so holes stay holes
        var subs = TypeLayout.subpaths(of: whole)
        for i in subs.indices { subs[i].operation = i == 0 ? .combine : .exclude }
        return VectorPath(subpaths: subs)
    }
}

extension VectorPath {
    /// The area its components make together.
    public var outline: CGPath {
        let rule: CGPathFillRule = evenOdd ? .evenOdd : .winding
        var out: CGPath = CGMutablePath()
        for (i, s) in subpaths.enumerated() where !s.nodes.isEmpty {
            let one = VectorPath(subpaths: [s]).cgPath.normalized(using: rule)
            out = i == 0 ? one : out.taking(one, s.operation)
        }
        return out
    }
}

private extension CGPath {
    func taking(_ p: CGPath, _ op: PathOperation) -> CGPath {
        switch op {
        case .combine: union(p)
        case .subtract: subtracting(p)
        case .intersect: intersection(p)
        case .exclude: symmetricDifference(p)
        }
    }
}

extension PixelAdjust {
    /// Layer Mask ▸ From Transparency: why it can't run; nil = it can.
    public static func transparencyBlocker(_ l: DocLayer) -> PixelAdjustError? {
        if let b = blocker(l) { return b }
        if l.isBackground { return .failed("The Background has no transparency.") }
        if l.mask != nil { return .failed("“\(l.name)” already has a layer mask.") }
        return nil
    }

    /// The layer's transparency becomes its layer mask, and its pixels solid. What was see-through
    /// takes the nearest colour, so softening or painting back the mask shows no edge.
    public static func maskFromTransparency(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { throw PixelAdjustError.failed("No such layer.") }
        if let b = transparencyBlocker(l) { throw b }
        let f = frame(l, in: doc), package = renderer.package
        let whole = DocumentPixelMove.layerPixels([l], frame: f, in: doc, renderer: renderer)
        let p = read(whole, frame: f, maxEdge: .infinity)
        let site = Matting.nearest(p.width, p.height) { p.px[$0 * 4 + 3] > 0 }.site
        func solid(_ p: Pixels) -> CIImage {
            var out = p
            for i in 0..<p.count {
                if p.px[i * 4 + 3] <= 0, site[i] >= 0 { for c in 0..<3 { out.px[i * 4 + c] = p.px[Int(site[i]) * 4 + c] } }
                out.px[i * 4 + 3] = 1
            }
            return image(out)
        }
        let img = whole.carriedInk.map { $0.map { solid(read($0, frame: f, maxEdge: .infinity)) }.look } ?? solid(p)
        guard let cg = DocumentPixels.cgImage(img, doc.canvas.pixelFormat) else { throw PixelAdjustError.failed("Couldn't render the layer's pixels.") }
        let asset = try package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        let mask = try DocumentSelection.freeze(grey((0..<p.count).map { min(max(p.px[$0 * 4 + 3], 0), 1) }, p), into: package)
        try place(asset, p, on: l, in: &doc, renderer: renderer)
        doc.update(id) { $0.mask = LayerMask(SmartSelectionEngine.mask(mask), linked: true) }
    }
}
