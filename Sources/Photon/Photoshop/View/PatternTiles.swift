import AppKit
import PhotonCore
import QuartzCore

// View ▸ Pattern Preview on the canvas: the picture drawn for the canvas, repeated round it. The
// canvas has a blue line round it, as in Photoshop.

extension DocumentModel {
    /// Artboards have no one tile, and a crop box being drawn needs its surroundings plain.
    var showsPattern: Bool { patternPreview && PatternPreview.canShow(document) && cropState.placement == nil }

    func togglePatternPreview() {
        guard patternPreview || PatternPreview.canShow(document) else { NSSound.beep(); return }
        patternPreview.toggle()
    }
}

final class PatternTileLayer: CALayer {
    private let checker = CALayer(), rows = CAReplicatorLayer(), columns = CAReplicatorLayer(), tile = CALayer(), edge = CALayer()
    static let edgeColor = CGColor(srgbRed: 0.2, green: 0.55, blue: 1, alpha: 1)

    var image: Any? { didSet { tile.contents = image } }

    override init() {
        super.init()
        isHidden = true
        tile.contentsGravity = .resize
        tile.magnificationFilter = .nearest
        tile.minificationFilter = .linear
        for l in [checker, rows, columns, tile] { l.anchorPoint = .zero }
        columns.addSublayer(tile); rows.addSublayer(columns)
        edge.borderColor = Self.edgeColor
        edge.borderWidth = 1
        addSublayer(checker); addSublayer(rows); addSublayer(edge)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// The tiles on screen: which columns and rows (0, 0 is the canvas). Never so many that they'd be a grey mush to draw.
    static func range(_ m: CanvasMapping, in view: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let c = [CGPoint(x: view.minX, y: view.minY), CGPoint(x: view.maxX, y: view.minY), CGPoint(x: view.minX, y: view.maxY), CGPoint(x: view.maxX, y: view.maxY)].map(m.toCanvas)
        func span(_ v: [CGFloat], _ n: CGFloat) -> ClosedRange<Int> {
            let a = max(-60, (v.min()! / n).rounded(.down)), b = min(60, (v.max()! / n).rounded(.up) - 1)
            return Int(min(a, 0))...Int(max(b, 0))
        }
        return (span(c.map(\.x), max(m.canvasSize.width, 1)), span(c.map(\.y), max(m.canvasSize.height, 1)))
    }

    func place(_ m: CanvasMapping, in view: CGRect, on: Bool, checker color: CGColor?) {
        isHidden = !on
        guard on, m.canvasSize.width > 0 else { return }
        let size = CGSize(width: m.canvasSize.width * m.scale, height: m.canvasSize.height * m.scale), r = Self.range(m, in: view)
        bounds = CGRect(origin: .zero, size: size)
        position = m.center
        setAffineTransform(m.turn)
        let all = CGRect(x: CGFloat(r.x.lowerBound) * size.width, y: CGFloat(r.y.lowerBound) * size.height, width: CGFloat(r.x.count) * size.width, height: CGFloat(r.y.count) * size.height)
        checker.backgroundColor = color
        checker.frame = all
        rows.frame = all
        columns.frame = CGRect(x: 0, y: 0, width: all.width, height: size.height)
        tile.frame = bounds
        columns.instanceCount = r.x.count; columns.instanceTransform = CATransform3DMakeTranslation(size.width, 0, 0)
        rows.instanceCount = r.y.count; rows.instanceTransform = CATransform3DMakeTranslation(0, size.height, 0)
        edge.frame = bounds.insetBy(dx: -1, dy: -1)
    }

    /// The same for a snapshot (Core Animation doesn't draw into one).
    func draw(in ctx: CGContext, _ m: CanvasMapping, _ view: CGRect, _ img: CGImage?) {
        let size = CGSize(width: m.canvasSize.width * m.scale, height: m.canvasSize.height * m.scale), r = Self.range(m, in: view)
        ctx.saveGState()
        ctx.translateBy(x: m.center.x, y: m.center.y)
        ctx.concatenate(m.turn)
        ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
        for y in r.y {
            for x in r.x where x != 0 || y != 0 {
                let box = CGRect(x: CGFloat(x) * size.width, y: CGFloat(y) * size.height, width: size.width, height: size.height)
                ctx.setFillColor(PSLook.checkLight.cgColor); ctx.fill(box)
                guard let img else { continue }
                ctx.saveGState()
                ctx.translateBy(x: box.minX, y: box.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CGRect(origin: .zero, size: size))
                ctx.restoreGState()
            }
        }
        ctx.setStrokeColor(Self.edgeColor); ctx.setLineWidth(1)
        ctx.stroke(CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()
    }
}
