import CoreGraphics
import Foundation

/// The Mode of Edit ▸ Fill, Edit ▸ Stroke, the Paint Bucket and the Gradient tool: how the paint mixes with the pixels already on the layer.
/// A blend mode, Behind (only where the layer is transparent) or Clear (takes the pixels away).
public enum FillMode: Hashable, Sendable {
    case blend(BlendMode)
    case behind
    case clear

    public static let normal = FillMode.blend(.normal)

    /// A mode by name: behind, clear, or a blend mode (`BlendMode.parse`).
    public static func parse(_ s: String) -> FillMode? {
        switch s.lowercased() {
        case "behind": .behind
        case "clear": .clear
        default: BlendMode.parse(s).map { .blend($0) }
        }
    }

    /// Behind and Clear change transparency: they need a pixel layer whose transparent pixels aren't locked.
    public var needsTransparency: Bool { if case .blend = self { false } else { true } }

    public enum Refusal: Error, LocalizedError, Equatable {
        case needsTransparency
        public var errorDescription: String? {
            "Behind and Clear need a pixel layer whose transparent pixels aren't locked."
        }
    }
}

/// Paint with a Mode, stored so that files without one read as Normal.
public protocol PaintWithMode {
    var mode: BlendMode? { get set }
    var behind: Bool? { get set }
    var erase: Bool? { get set }
}

extension PaintFill: PaintWithMode {}
extension PaintGradient: PaintWithMode {}

extension PaintWithMode {
    /// Its Mode.
    public var how: FillMode {
        get { behind == true ? .behind : erase == true ? .clear : .blend(mode ?? .normal) }
        set {
            mode = nil; behind = nil; erase = nil
            switch newValue {
            case .blend(let m): mode = m == .normal ? nil : m
            case .behind: behind = true
            case .clear: erase = true
            }
        }
    }
}

extension PaintItem {
    /// The embedded picture the item paints: a History Brush stroke's, or a History fill's.
    public var sourceAssetID: String? {
        get {
            switch self {
            case .stroke(let s): s.sourceAssetID
            case .fill(let f): f.sourceAssetID
            case .gradient: nil
            }
        }
        set {
            switch self {
            case .stroke(var s): s.sourceAssetID = newValue; self = .stroke(s)
            case .fill(var f): f.sourceAssetID = newValue; self = .fill(f)
            case .gradient: break
            }
        }
    }
}

extension PaintRaster {
    /// A fill or a gradient that isn't plain Normal paint: in another Mode, or (`replacing`) from an
    /// earlier picture, whose transparency comes back too. `paint` draws what it paints with over the
    /// whole context, at full strength. `area` nil = everywhere; `atop`: the layer's alpha stays.
    static func fill(_ how: FillMode, opacity o: Double, atop: Bool, replacing: Bool = false, area m: CGImage?, in ctx: CGContext, full: CGRect, lab: Bool = false,
                     paint: (CGContext) -> Void) {
        let opacity = CGFloat(min(max(o, 0), 1))
        if atop, how.needsTransparency { return }                   // nothing there can change
        /// What it fills with, through the area at its opacity.
        func layer(_ c: CGContext, _ mode: CGBlendMode) {
            c.saveGState()
            if let m { c.clip(to: full, mask: m) }
            c.setAlpha(opacity)
            c.setBlendMode(mode)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.setAlpha(1)
            c.setBlendMode(.normal)
            paint(c)
            c.endTransparencyLayer()
            c.restoreGState()
        }
        func takeAway() {
            ctx.saveGState()
            if let m { ctx.clip(to: full, mask: m) }
            ctx.setBlendMode(.destinationOut)
            ctx.setFillColor(gray: 0, alpha: opacity)
            ctx.fill(full)
            ctx.restoreGState()
        }
        switch how {
        case .clear: takeAway()
        case .behind: layer(ctx, .destinationOver)
        case .blend(.normal):
            if atop { layer(ctx, .sourceAtop); return }
            // towards the earlier pixels, their transparency too: D·(1−m), then + S·m
            if replacing { takeAway(); layer(ctx, .plusLighter) } else { layer(ctx, .normal) }
        case .blend(let mode):
            func body() {
                if !lab, let cg = cgMode(mode) { layer(ctx, cg); return }
                guard let dst = WorkingPixels(ctx), let c = LayerRaster.rgbaContext(ctx.width, ctx.height, wide: dst.half), let src = WorkingPixels(c) else { return }
                layer(c, .normal)
                BlendMath.composite(src, w: ctx.width, h: ctx.height, onto: dst, x0: 0, y0: 0, mode: mode, seed: 0, lab: lab)
            }
            if atop { preservingAlpha(ctx, in: full, body) } else { body() }
        }
    }
}
