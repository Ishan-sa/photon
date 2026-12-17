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
    /// `preserveAlpha` nil follows the layer's Lock Transparent Pixels. With it on, an erase stroke
    /// paints `color` instead (Photoshop's Eraser paints the background colour on a layer whose
    /// transparency is locked: pass the background colour as `color` when erasing).
    /// `square`: the Eraser's Block mode (hard, aliased, square dabs; `diameter` is the side).
    public static func stroke(_ points: [CGPoint], pressures: [Double]? = nil, layer: DocLayer, in d: PhotonDocument,
                              color: RGB, diameter: Double, hardness: Double, opacity: Double, flow: Double,
                              spacing: Double?, aliased: Bool, erase: Bool, clip: Mask?,
                              mode: BlendMode = .normal, behind: Bool = false, preserveAlpha: Bool? = nil,
                              square: Bool = false, pressure: PenPressure = .size) -> PaintStroke {
        let sp = space(layer, in: d)
        let locked = preserveAlpha ?? layer.locks.transparency
        let hard = aliased || square
        return PaintStroke(stroke: sp.stroke(points, diameter: diameter, hardness: hard ? 1 : hardness, flow: square ? 1 : flow,
                                             opacity: square ? 1 : opacity),
                           color: color, erase: erase && !locked, aliased: hard, spacing: square ? 0.25 : spacing,
                           pressures: pressures, clip: clip, mode: locked && erase ? .normal : mode, behind: behind && !locked,
                           preserveAlpha: locked, square: square, pressure: pressure)
    }

    /// A gradient dragged from `a` to `b` (canvas px) on paint layer `layer`; `preserveAlpha` nil
    /// follows the layer's Lock Transparent Pixels.
    public static func gradient(_ g: GradientFill, from a: CGPoint, to b: CGPoint, layer: DocLayer, in d: PhotonDocument,
                                opacity: Double, area: Mask?, preserveAlpha: Bool? = nil) -> PaintGradient {
        let sp = space(layer, in: d)
        return PaintGradient(gradient: g, from: sp.normalised(a), to: sp.normalised(b), opacity: opacity, area: area,
                             preserveAlpha: preserveAlpha ?? layer.locks.transparency)
    }

    /// Why a painting tool can't change layer `l`'s pixels, as Photoshop words it, or nil when it can.
    /// (Lock Transparent Pixels doesn't refuse: painting keeps the layer's alpha.)
    public static func refusal(_ l: DocLayer, tool: String) -> String? {
        if l.locks.all { return "Could not use the \(tool) because the layer “\(l.name)” is locked." }
        if l.locks.pixels { return "Could not use the \(tool) because the layer “\(l.name)” has its pixels locked." }
        return nil
    }

    /// Eraser tips (Photoshop's options-bar Mode for the Eraser).
    public enum EraserMode: String, CaseIterable, Codable, Sendable {
        /// A brush: size, hardness, opacity and flow.
        case brush
        /// A pencil: hard, aliased round dabs; size and opacity.
        case pencil
        /// A fixed-size hard square; no opacity, flow or hardness.
        case block

        public var label: String { rawValue.capitalized }
        /// The Block's side on screen, px (Photoshop's block stays this size whatever the zoom).
        public static let blockScreenSize: Double = 16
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
