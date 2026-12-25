import CoreGraphics
import CoreImage
import Foundation

/// Layer ▸ Mask All Objects: finds every object in a layer and makes a group for each, masked to it,
/// above the layer. What goes into a group shows only on its object.
public enum ObjectMasks {
    public enum Problem: LocalizedError {
        case nothingFound, notAPicture
        public var errorDescription: String? {
            switch self {
            case .nothingFound: "No objects were found in this layer."
            case .notAPicture: "Mask All Objects needs one visible layer with a picture on it."
            }
        }
    }

    public static func canRun(_ l: DocLayer?) -> Bool {
        guard let l, l.visible, !l.isArtboard else { return false }
        switch l.content {
        case .adjustment, .fill, .text, .shape: return false
        case .group(let g): return !g.children.isEmpty
        default: return true
        }
    }

    /// The layer's objects as grey masks of the canvas (white = the object), biggest first.
    static func objects(in base: CIImage) -> [CIImage] {
        let ext = base.extent, k = min(1, 1024 / max(ext.width, ext.height, 1))
        guard let img = MaskRGB(base, w: max(8, Int((ext.width * k).rounded())), h: max(8, Int((ext.height * k).rounded()))) else { return [] }
        return separate(AIMasks.foregroundInstances(img.cg, w: img.w, h: img.h)).map { AIMasks.place($0.ciImage(), on: base) }
    }

    /// Without specks and repeats, biggest first.
    static func separate(_ all: [MaskPlane]) -> [MaskPlane] {
        let sized = all.map { p in (p, p.v.reduce(into: 0) { if $1 > 0.5 { $0 += 1 } }) }.filter { $0.1 * 2000 >= $0.0.count }.sorted { $0.1 > $1.1 }
        var out: [(MaskPlane, Int)] = []
        for (p, n) in sized {
            let repeated = out.contains { q, m in
                var both = 0
                for i in 0..<p.count where p.v[i] > 0.5 && q.v[i] > 0.5 { both += 1 }
                return Double(both) > 0.9 * Double(max(n, m))
            }
            if !repeated { out.append((p, n)) }
        }
        return out.map(\.0)
    }

    /// Makes the groups, "Object 1" the biggest and on top, and returns them top to bottom.
    @discardableResult
    public static func maskAll(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> [UUID] {
        let g = try groups(for: id, in: doc, renderer: renderer)
        insert(g, above: id, in: &doc)
        return g.map(\.id)
    }

    /// The slow part: an empty group with a layer mask per object, top to bottom.
    public static func groups(for id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> [DocLayer] {
        guard let l = doc.layer(id), canRun(l) else { throw Problem.notAPicture }
        let s = SmartSelectionEngine.size(doc.canvas, maxEdge: DocumentMasks.frozenMaxEdge)
        let base = renderer.render(doc, layers: [id], scale: s.k).cropped(to: CGRect(x: 0, y: 0, width: s.w, height: s.h))
        let found = objects(in: base)
        guard !found.isEmpty else { throw Problem.nothingFound }
        return try found.enumerated().map { i, m in
            let raster = try SmartSelectionEngine.freeze(SelectionMatte(ciImage: m.cropped(to: base.extent)), into: renderer.package)
            var g = DocLayer(.group(GroupContent()), name: "Object \(i + 1)")
            g.mask = LayerMask(SmartSelectionEngine.mask(raster))
            return g
        }
    }

    /// Puts them above the layer and what's clipped to it, the first on top.
    public static func insert(_ groups: [DocLayer], above id: UUID, in doc: inout PhotonDocument) {
        guard let at = doc.location(of: id) else { return }
        let siblings = doc.children(of: at.parent)
        var below = at.index
        while below + 1 < siblings.count, siblings[below + 1].clipped { below += 1 }
        for g in groups { doc.insert(g, above: siblings[below].id) }          // each goes under the one before
    }
}
