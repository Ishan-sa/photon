import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. The stroke being painted, drawn over the canvas while the pointer is down,
// so a drag never re-renders the document. Dabs are stamped incrementally into tiles at screen
// resolution (clipped to the selection), which the canvas shows as layers (StrokeTiles.swift); the
// stroke's opacity cap is the layer's opacity, as Photoshop builds a stroke up to its opacity. On
// release the stroke is committed as one item and the preview stays up until the canvas shows that
// revision.

extension Notification.Name {
    /// Posted by the canvas view when it shows a render: userInfo "doc" (UUID), "revision" (Int).
    static let psCanvasShowedRevision = Notification.Name("PSCanvasShowedRevision")
}

@MainActor final class PaintPreview {
    static let shared = PaintPreview()
    /// A tile's side, preview px.
    static let side = 256

    private(set) var docID: UUID?
    private(set) var opacity: Double = 1
    /// Preview px per canvas px: the screen's resolution, never more than the document's.
    private(set) var k: CGFloat = 1

    private struct Tile { var ctx: CGContext; var image: CGImage? }
    private var tiles: [StrokeTileIndex: Tile] = [:]
    /// The whole preview, preview px.
    private var size = CGSize.zero
    private var clip: CGImage?
    private var color = RGB(0, 0, 0)
    private var active = false
    private var dabber = PaintRaster.Dabber(spacing: 1)
    private var radius: CGFloat = 1
    private var aliased = false
    private var flow: Double = 1
    private var gradient: CGGradient?
    /// A brush with settings: its paint so far, built by the engine at the preview's size.
    private var build: BrushBuild?
    private var waitRevision: Int?
    private var observer: NSObjectProtocol?
    private var generation = 0

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .psCanvasShowedRevision, object: nil, queue: .main) { n in
            let doc = n.userInfo?["doc"] as? UUID, rev = n.userInfo?["revision"] as? Int
            MainActor.assumeIsolated {
                let me = PaintPreview.shared
                if let w = me.waitRevision, doc == me.docID, let rev, rev >= w { me.clear() }
            }
        }
    }

    /// Starts a stroke preview on `doc` (canvas px diameter, the stroke's colour and settings).
    /// `selection` (canvas-normalised) clips it.
    func begin(doc: DocumentModel, color: RGB, diameter: Double, hardness: Double, flow: Double, opacity: Double,
               spacing: Double?, aliased: Bool, selection: Mask?) {
        let c = doc.document.canvas
        let k = min(1, max(doc.viewScale, 0.01) * PSView.backing)
        begin(doc: doc, k: k, size: CGSize(width: max(1, (CGFloat(c.width) * k).rounded()), height: max(1, (CGFloat(c.height) * k).rounded())), selection: selection)
        self.color = color
        self.opacity = min(max(opacity, 0), 1)
        self.aliased = aliased
        self.flow = flow
        radius = max(CGFloat(diameter) / 2 * k, 0.5)
        dabber = PaintRaster.Dabber(spacing: PaintRaster.dabSpacing(radius: radius, hardness: aliased ? 1 : hardness, spacing: spacing))
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!, f = CGFloat(min(max(flow, 0.01), 1)), hard = CGFloat(min(max(hardness, 0), 0.99))
        gradient = CGGradient(colorSpace: cs, colorComponents: [CGFloat(color.r), CGFloat(color.g), CGFloat(color.b), f,
                                                                 CGFloat(color.r), CGFloat(color.g), CGFloat(color.b), f,
                                                                 CGFloat(color.r), CGFloat(color.g), CGFloat(color.b), 0],
                              locations: [0, hard, 1], count: 3)
    }

    /// The same for a brush with settings (Brushes/BrushState.swift).
    func begin(doc: DocumentModel, mark: BrushMark, color: RGB, diameter: Double, flow: Double, opacity: Double, aliased: Bool, selection: Mask?) {
        let c = doc.document.canvas
        let k = min(1, max(doc.viewScale, 0.01) * PSView.backing)
        begin(doc: doc, k: k, size: CGSize(width: max(1, (CGFloat(c.width) * k).rounded()), height: max(1, (CGFloat(c.height) * k).rounded())), selection: selection)
        self.color = mark.strokeColor(color)
        self.opacity = min(max(opacity, 0), 1)
        build = BrushBuild(mark, size: diameter * Double(k), flow: flow, opacity: 1, aliased: aliased, color: color, W: Double(size.width), H: Double(size.height),
                           area: CGRect(origin: .zero, size: size))
    }

    /// Paints on to canvas px `p` with the brush of `begin(doc:mark:…)`.
    func add(_ p: CGPoint, pen: PenPoint) {
        guard active, let build else { return }
        show(build.add(CGPoint(x: p.x * k, y: p.y * k), pen))
    }

    /// The part of `build` in `rect` (preview px, top-left) shows.
    private func show(_ rect: CGRect) {
        guard let build, !rect.isNull else { return }
        let c = CGColor(srgbRed: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b), alpha: 1)
        replace(rect) { ctx, a in
            guard let part = build.picture(a) else { return }
            let here = CGRect(origin: .zero, size: a.size)
            ctx.interpolationQuality = .none
            ctx.clip(to: here, mask: part.mask)
            if let own = part.colour { ctx.draw(own, in: here) } else { ctx.setFillColor(c); ctx.fill(here) }
        }
    }

    /// Starts a preview whose pixels come from `replace` (Blur, Smudge…), `size` px for the canvas.
    func begin(doc: DocumentModel, k: CGFloat, size: CGSize, selection: Mask?) {
        clear()
        self.k = k
        self.size = size
        opacity = 1; aliased = false; flow = 1
        if let sel = selection, !DocumentSelection.isAll(sel) {
            // the selection's edge, at most 4096 px across
            let s = min(1, 4096 / max(size.width, size.height))
            clip = DocumentSelection.bitmap(sel, width: max(1, Int(size.width * s)), height: max(1, Int(size.height * s)),
                                            rasters: DocumentSelection.rasters(doc.package)).cgImage
        }
        docID = doc.id
        active = true
    }

    /// Draws the preview over again in `rect` (preview px, top-left origin). `draw` gets a bitmap
    /// `area` big with nothing in it, y up from the area's bottom-left.
    func replace(_ rect: CGRect, _ draw: (_ ctx: CGContext, _ area: CGRect) -> Void) {
        guard active else { return }
        let side = CGFloat(Self.side), r = rect.integral.intersection(CGRect(origin: .zero, size: size))
        guard !r.isEmpty else { return }
        var changed: Set<StrokeTileIndex> = []
        for y in Int(r.minY / side)...Int((r.maxY - 1) / side) {
            for x in Int(r.minX / side)...Int((r.maxX - 1) / side) {
                let t = StrokeTileIndex(x: x, y: y)
                if tiles[t] == nil { tiles[t] = make(t, clipped: false).map { Tile(ctx: $0) } }
                guard let ctx = tiles[t]?.ctx else { continue }
                let area = frame(of: t).intersection(r)
                ctx.saveGState()
                ctx.clip(to: area)
                ctx.clear(area)
                clipToSelection(ctx)
                ctx.translateBy(x: area.minX, y: area.maxY); ctx.scaleBy(x: 1, y: -1)
                draw(ctx, area)
                ctx.restoreGState()
                changed.insert(t)
            }
        }
        for t in changed { tiles[t]?.image = nil }
        for v in DocCanvasNSView.live.allObjects { v.strokeChanged(changed) }
    }

    var isActive: Bool { active }

    /// A tile's bitmap, made the first time a dab reaches it. Its origin is the preview's
    /// (top-left), so dabs are drawn at the same numbers in every tile.
    private func make(_ t: StrokeTileIndex, clipped: Bool = true) -> CGContext? {
        let side = CGFloat(Self.side)
        guard let cx = CGContext(data: nil, width: Self.side, height: Self.side, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cx.translateBy(x: -CGFloat(t.x) * side, y: CGFloat(t.y + 1) * side)
        cx.scaleBy(x: 1, y: -1)
        cx.clip(to: CGRect(origin: .zero, size: size))
        if clipped { clipToSelection(cx) }
        cx.setShouldAntialias(!aliased)
        cx.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                components: [CGFloat(color.r), CGFloat(color.g), CGFloat(color.b), CGFloat(min(max(flow, 0.01), 1))])!)
        return cx
    }

    private func clipToSelection(_ cx: CGContext) {
        guard let clip else { return }
        // masks are drawn bottom-up
        cx.translateBy(x: 0, y: size.height); cx.scaleBy(x: 1, y: -1)
        cx.clip(to: CGRect(origin: .zero, size: size), mask: clip)
        cx.scaleBy(x: 1, y: -1); cx.translateBy(x: 0, y: -size.height)
    }

    /// Stamps the dabs up to canvas px `p`.
    func add(_ p: CGPoint, pressure: Double = 1) {
        guard active else { return }
        let dabs = dabber.add(CGPoint(x: p.x * k, y: p.y * k), pressure: CGFloat(pressure))
        var changed: Set<StrokeTileIndex> = []
        let side = CGFloat(Self.side), lastX = Int((size.width - 1) / side), lastY = Int((size.height - 1) / side)
        for (c, pr) in dabs {
            let r = max(radius * pr, 0.5)
            let x0 = max(0, Int(((c.x - r - 1) / side).rounded(.down))), x1 = min(lastX, Int(((c.x + r + 1) / side).rounded(.down)))
            let y0 = max(0, Int(((c.y - r - 1) / side).rounded(.down))), y1 = min(lastY, Int(((c.y + r + 1) / side).rounded(.down)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    // a tile past the round tip's reach
                    let near = CGPoint(x: min(max(c.x, CGFloat(x) * side), CGFloat(x + 1) * side), y: min(max(c.y, CGFloat(y) * side), CGFloat(y + 1) * side))
                    guard hypot(near.x - c.x, near.y - c.y) <= r + 1 else { continue }
                    let t = StrokeTileIndex(x: x, y: y)
                    if tiles[t] == nil { tiles[t] = make(t).map { Tile(ctx: $0) } }
                    guard let ctx = tiles[t]?.ctx else { continue }
                    if aliased {
                        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                    } else if let gradient {
                        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
                    }
                    changed.insert(t)
                }
            }
        }
        guard !changed.isEmpty else { return }
        for t in changed { tiles[t]?.image = nil }
        for v in DocCanvasNSView.live.allObjects { v.strokeChanged(changed) }
    }

    /// A tile's picture, made when the screen (or a snapshot) asks for it.
    func tile(_ t: StrokeTileIndex) -> CGImage? {
        if let i = tiles[t]?.image { return i }
        let i = tiles[t]?.ctx.makeImage()
        tiles[t]?.image = i
        return i
    }

    /// Where a tile goes, preview px from the top-left.
    func frame(of t: StrokeTileIndex) -> CGRect {
        CGRect(x: t.x * Self.side, y: t.y * Self.side, width: Self.side, height: Self.side)
    }

    var allTiles: Set<StrokeTileIndex> { Set(tiles.keys) }

    /// The stroke was committed as `revision`: keep showing it until the canvas has caught up.
    func finish(revision: Int) {
        if let build { show(build.finish()) }                 // a click whose dab waited for a direction
        build = nil
        active = false
        guard !tiles.isEmpty else { clear(); return }
        waitRevision = revision
        generation += 1
        let g = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))      // never leave a stale stroke up
            if self.generation == g { self.clear() }
        }
    }

    func clear() {
        let had = !tiles.isEmpty
        active = false
        tiles = [:]
        build = nil
        clip = nil
        docID = nil
        waitRevision = nil
        if had { for v in DocCanvasNSView.live.allObjects { v.strokeCleared() } }
    }
}
