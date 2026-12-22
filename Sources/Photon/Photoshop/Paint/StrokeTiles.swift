import AppKit
import PhotonCore

// The stroke being painted, as the canvas shows it: small tiles, so a pointer move only sends the
// screen the few it touched. (One picture of the whole stroke meant copying up to 44 MB each time.)

/// A tile's place in the preview.
struct StrokeTileIndex: Hashable { var x: Int, y: Int }

/// The stroke's tiles on one canvas. Contents are handed over in `layoutSublayers`, which Core
/// Animation runs once per frame however many pointer events came in between.
@MainActor final class StrokeTileLayer: CALayer {
    private var tiles: [StrokeTileIndex: CALayer] = [:]
    private var changed: Set<StrokeTileIndex> = []

    override init() { super.init(); setUp() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        anchorPoint = .zero
        allowsGroupOpacity = true
        actions = ["sublayers": NSNull(), "opacity": NSNull(), "transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
    }

    func touch(_ t: Set<StrokeTileIndex>) {
        changed.formUnion(t)
        setNeedsLayout()
    }

    func reset() {
        guard !tiles.isEmpty || !changed.isEmpty else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in tiles.values { l.removeFromSuperlayer() }
        CATransaction.commit()
        tiles = [:]; changed = []
    }

    /// Fits the preview's pixels to the canvas, `scale` view points to a canvas pixel.
    func place(scale: CGFloat) {
        let k = PaintPreview.shared.k
        CATransaction.begin(); CATransaction.setDisableActions(true)
        setAffineTransform(CGAffineTransform(scaleX: scale / k, y: scale / k))
        opacity = Float(PaintPreview.shared.opacity)
        CATransaction.commit()
    }

    nonisolated override func layoutSublayers() {
        super.layoutSublayers()
        MainActor.assumeIsolated { update() }
    }

    private func update() {
        guard !changed.isEmpty else { return }
        let p = PaintPreview.shared
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for t in changed {
            guard let img = p.tile(t) else { continue }
            let l = tiles[t] ?? {
                let l = CALayer()
                l.frame = p.frame(of: t)
                l.edgeAntialiasingMask = []                    // neighbours meet without a seam
                l.magnificationFilter = .nearest               // as the picture under it
                l.minificationFilter = .linear
                l.actions = ["contents": NSNull()]
                addSublayer(l)
                tiles[t] = l
                return l
            }()
            l.contents = img
        }
        changed = []
        CATransaction.commit()
    }
}
