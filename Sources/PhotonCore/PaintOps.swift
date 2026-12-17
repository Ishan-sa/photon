import CoreGraphics
import Foundation

/// Painting onto paint layers as pure document edits (the app wraps each in one History step).
public enum PaintOps {
    /// The space a paint layer's items live in: its own content, normalised.
    public static func space(_ layer: DocLayer, in d: PhotonDocument) -> DocumentMaskSpace {
        DocumentMaskSpace(layer: layer, in: d, linked: true)
    }

    /// The selection (canvas-normalised) as a clip in `layer`'s content space, or nil when there
    /// is no selection or it selects everything. A layer that sits exactly on the canvas uses the
    /// selection as it is; otherwise vector selections are mapped and pixel ones re-frozen.
    public static func clip(_ selection: Mask?, for layer: DocLayer, in d: PhotonDocument, package: DocumentPackage) throws -> Mask? {
        guard let sel = selection, !DocumentSelection.isAll(sel) else { return nil }
        let sp = space(layer, in: d)
        if sp.isCanvas || (sp.size == d.size && sp.toCanvas.isIdentity) { return sel }
        return try DocumentSelection.mask(sel, in: sp, canvas: d.size, package: package)
    }

    /// Appends `item` to paint layer `id`; false if it isn't a paint layer.
    @discardableResult
    public static func append(_ item: PaintItem, to id: UUID, in d: inout PhotonDocument) -> Bool {
        var ok = false
        d.update(id) { l in
            guard case .paint(var p) = l.content else { return }
            p.items.append(item)
            l.content = .paint(p)
            ok = true
        }
        return ok
    }

    /// A stroke through canvas-px `points` on paint layer `layer` (diameter in canvas px).
    public static func stroke(_ points: [CGPoint], pressures: [Double]? = nil, layer: DocLayer, in d: PhotonDocument,
                              color: RGB, diameter: Double, hardness: Double, opacity: Double, flow: Double,
                              spacing: Double?, aliased: Bool, erase: Bool, clip: Mask?,
                              mode: BlendMode = .normal, behind: Bool = false) -> PaintStroke {
        let sp = space(layer, in: d)
        return PaintStroke(stroke: sp.stroke(points, diameter: diameter, hardness: aliased ? 1 : hardness, flow: flow, opacity: opacity),
                           color: color, erase: erase, aliased: aliased, spacing: spacing, pressures: pressures, clip: clip,
                           mode: mode, behind: behind)
    }

    /// A gradient dragged from `a` to `b` (canvas px) on paint layer `layer`.
    public static func gradient(_ g: GradientFill, from a: CGPoint, to b: CGPoint, layer: DocLayer, in d: PhotonDocument,
                                opacity: Double, area: Mask?) -> PaintGradient {
        let sp = space(layer, in: d)
        return PaintGradient(gradient: g, from: sp.normalised(a), to: sp.normalised(b), opacity: opacity, area: area)
    }

    /// Photoshop's foreground → background gradient.
    public static func foregroundToBackground(_ fg: RGB, _ bg: RGB, style: GradientStyle, reverse: Bool) -> GradientFill {
        var g = GradientFill()
        g.stops = [GradientStop(0, fg), GradientStop(1, bg)]
        g.style = style
        g.reverse = reverse
        return g
    }
}
