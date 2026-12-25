import CoreGraphics
import Foundation

// Layer ▸ New Layer Based Slice: a slice round everything a layer shows, effects included, that
// follows the layer when it moves or changes. Promote makes it a user slice of that size.

extension DocLayer {
    /// How far the layer's effects reach past its pixels, canvas px, y down (all 0 or more).
    func effectReach(globalLight: Double) -> (left: Double, top: Double, right: Double, bottom: Double) {
        var l = 0.0, t = 0.0, r = 0.0, b = 0.0
        func grow(_ d: Double, _ dx: Double = 0, _ dy: Double = 0) { l = max(l, d - dx); r = max(r, d + dx); t = max(t, d - dy); b = max(b, d + dy) }
        for s in styles where s.enabled {
            switch s {
            case .dropShadow(let d):
                let a = (d.useGlobalLight ? globalLight : d.angle) * .pi / 180
                grow(d.size, -cos(a) * d.distance, sin(a) * d.distance)
            case .outerGlow(let g): grow(g.size)
            case .stroke(let k): grow(k.position == .outside ? k.width : k.position == .center ? k.width / 2 : 0)
            case .bevel(let v): if v.style != .innerBevel { grow(v.size) }
            default: break
            }
        }
        return (l, t, r, b)
    }
}

extension DocumentRenderer {
    /// The layer's box with its effects; nil when it shows nothing.
    public func boundsWithEffects(of l: DocLayer, in doc: PhotonDocument) -> CGRect? {
        let inside: CGRect? = l.isGroup ? Self.union(l.children.filter(\.visible).compactMap { boundsWithEffects(of: $0, in: doc) }) : visibleBounds(of: l, in: doc)
        guard let b = inside else { return nil }
        let e = l.effectReach(globalLight: doc.globalLightAngle)
        return CGRect(x: b.minX - e.left, y: b.minY - e.top, width: b.width + e.left + e.right, height: b.height + e.top + e.bottom)
    }
}

extension SliceOps {
    /// The part of the canvas a layer's slice covers.
    static func area(of l: DocLayer, in doc: PhotonDocument, renderer: DocumentRenderer) -> CGRect? {
        guard let r = renderer.boundsWithEffects(of: l, in: doc)?.integral.intersection(doc.canvasRect), !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        return r
    }

    /// Whether New Layer Based Slice has a layer to work on (cheap: menus ask).
    public static func canSlice(_ ids: [UUID], in doc: PhotonDocument) -> Bool {
        ids.contains { id in doc.layer(id).map { !$0.isBackground && DocumentRenderer.mayHaveBounds($0, in: doc) } ?? false }
    }

    /// A slice for each layer; one that has a slice already keeps it. Returns the slices.
    @discardableResult
    public static func addLayerSlices(_ ids: [UUID], in doc: inout PhotonDocument, renderer: DocumentRenderer) -> [UUID] {
        ids.compactMap { id in
            if let had = doc.slices.first(where: { $0.layer == id }) { return had.id }
            guard let l = doc.layer(id), !l.isBackground, let r = area(of: l, in: doc, renderer: renderer) else { return nil }
            var s = DocSlice(rect: r)
            s.layer = id
            doc.slices.append(s)
            return s.id
        }
    }

    /// Brings layer-based slices to where their layers are now. One goes with its layer; one whose
    /// layer shows nothing at the moment stays as it was.
    public static func follow(_ doc: inout PhotonDocument, renderer: DocumentRenderer) {
        guard doc.slices.contains(where: { $0.layer != nil }) else { return }
        doc.slices = doc.slices.compactMap { s in
            guard let id = s.layer else { return s }
            guard let l = doc.layer(id), !l.isBackground else { return nil }
            var s = s
            if let r = area(of: l, in: doc, renderer: renderer), r != s.rect { s.rect = r }
            return s
        }
    }

    /// Promote to User Slice, for layer-based ones: they stay where they are from now on.
    public static func promote(layerSlices ids: [UUID], in doc: inout PhotonDocument) {
        for i in doc.slices.indices where ids.contains(doc.slices[i].id) { doc.slices[i].layer = nil }
    }

    /// Slices that can be moved, resized, divided, combined and arranged: Photoshop does none of
    /// these to a layer-based slice until it's promoted.
    public static func free(_ ids: [UUID], in doc: PhotonDocument) -> Bool {
        !ids.isEmpty && !doc.slices.contains { ids.contains($0.id) && $0.layer != nil }
    }
}
