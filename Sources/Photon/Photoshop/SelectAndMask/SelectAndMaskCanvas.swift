import AppKit
import PhotonCore
import SwiftUI

/// Select and Mask's canvas: the composited view mode over a checkerboard, with its own zoom and
/// pan, the marching ants, the brush outline and the live strokes; the pointer goes to the
/// workspace's tools.
struct SMCanvas: NSViewRepresentable {
    let model: SelectAndMaskModel

    func makeNSView(context: Context) -> SMCanvasNSView {
        let v = SMCanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: SMCanvasNSView, context: Context) {
        // read what the drawing depends on, so SwiftUI redraws when it changes
        _ = (model.preview, model.ants, model.liveStroke, model.liveBox, model.hover, model.zoom, model.pan,
             model.view, model.brushSize, model.tool, model.spaceHand, model.loaded)
        v.model = model
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
}

final class SMCanvasNSView: NSView {
    weak var model: SelectAndMaskModel?
    /// The views alive (the harness snapshots them).
    nonisolated(unsafe) static var live = NSHashTable<SMCanvasNSView>.weakObjects()

    private enum Drag { case none, pan(start: CGPoint, pan: CGSize), quick, brush, lasso, box(CGPoint) }
    private var drag = Drag.none
    private var subtractDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.live.add(self)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        if let m = model, m.viewSize != bounds.size { m.viewSize = bounds.size }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    // MARK: Drawing

    private static let checker: NSColor = {
        let s = PSLook.checkSize
        let img = NSImage(size: NSSize(width: s * 2, height: s * 2), flipped: false) { r in
            PSLook.checkLight.setFill(); r.fill()
            PSLook.checkDark.setFill()
            NSRect(x: 0, y: 0, width: s, height: s).fill()
            NSRect(x: s, y: s, width: s, height: s).fill()
            return true
        }
        return NSColor(patternImage: img)
    }()

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        PSLook.pasteboard.setFill()
        bounds.fill()
        guard let m = model, m.loaded else { return }
        if m.viewSize != bounds.size { m.viewSize = bounds.size }
        let c = m.canvasSize, s = m.scale, o = m.origin
        let rect = CGRect(x: o.x, y: o.y, width: c.width * s, height: c.height * s)
        // checkerboard under transparency
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.patternPhase = NSPoint(x: rect.minX, y: rect.minY)
        Self.checker.setFill()
        rect.intersection(bounds).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let img = m.preview {
            ctx.saveGState()
            ctx.interpolationQuality = s * PSView.backing / m.k > 2 ? .none : .high
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        let toView = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: o.x, ty: o.y)
        if m.view == .marchingAnts, let ants = m.ants {
            let p = CGMutablePath()
            p.addPath(ants, transform: toView)
            ctx.addPath(p); ctx.setLineWidth(1); ctx.setStrokeColor(NSColor.black.cgColor); ctx.strokePath()
            ctx.addPath(p); ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineDash(phase: 0, lengths: [4, 4]); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        // live strokes
        if !m.liveStroke.isEmpty {
            let pts = m.liveStroke.map(m.toView)
            ctx.addLines(between: pts)
            if m.tool == .lasso {
                ctx.setLineWidth(1); ctx.setStrokeColor(NSColor.black.cgColor); ctx.strokePath()
                ctx.addLines(between: pts)
                ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineDash(phase: 0, lengths: [4, 4]); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            } else {
                ctx.setLineCap(.round); ctx.setLineJoin(.round)
                ctx.setLineWidth(max(1, m.brushSize * s))
                ctx.setStrokeColor(NSColor(white: 1, alpha: 0.35).cgColor)
                ctx.strokePath()
            }
        }
        if let b = m.liveBox {
            let r = CGRect(origin: m.toView(b.origin), size: CGSize(width: b.width * s, height: b.height * s)).standardized
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.cgColor); ctx.stroke(r)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineDash(phase: 0, lengths: [4, 4]); ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        // brush outline
        if m.tool.hasBrush, !m.spaceHand, let h = m.hover {
            let p = m.toView(h), d = max(2, m.brushSize * s)
            let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor); ctx.strokeEllipse(in: r.insetBy(dx: -0.5, dy: -0.5))
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.strokeEllipse(in: r)
            // + / − for the mode
            ctx.move(to: CGPoint(x: p.x - 4, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 4, y: p.y))
            if !m.subtract { ctx.move(to: CGPoint(x: p.x, y: p.y - 4)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 4)) }
            ctx.strokePath()
        }
    }

    /// The canvas as drawn, for the harness's window snapshot.
    func snapshotImage() -> CGImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    // MARK: Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    private var cursor: NSCursor {
        guard let m = model else { return .arrow }
        if m.spaceHand || m.tool == .hand { return .openHand }
        switch m.tool {
        case .zoom: return .crosshair
        case .quickSelection, .brush, .refineEdge: return .crosshair
        default: return .crosshair
        }
    }

    // MARK: Pointer

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with e: NSEvent) { model?.hover = model?.toCanvas(point(e)) }
    override func mouseExited(with e: NSEvent) { model?.hover = nil }

    override func mouseDown(with e: NSEvent) {
        guard let m = model, m.loaded, m.busy == nil else { return }
        window?.makeFirstResponder(self)
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        subtractDrag = e.modifierFlags.contains(.option) != m.subtract
        let tool: SMTool = m.spaceHand ? .hand : m.tool
        switch tool {
        case .hand:
            drag = .pan(start: v, pan: m.zoom == nil ? .zero : m.pan)
            if m.zoom == nil { m.zoom = m.scale }
            NSCursor.closedHand.set()
        case .zoom:
            m.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: v)
            drag = .none
        case .quickSelection:
            m.quickBegan(at: p, subtract: subtractDrag)
            drag = .quick
        case .brush, .refineEdge:
            m.brushBegan(at: p, subtract: subtractDrag)
            drag = .brush
        case .lasso:
            m.liveStroke = [p]
            drag = .lasso
        case .objectSelection:
            m.liveBox = CGRect(origin: p, size: .zero)
            drag = .box(p)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let m = model else { return }
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        switch drag {
        case .none: break
        case .pan(let start, let pan): m.pan = CGSize(width: pan.width + v.x - start.x, height: pan.height + v.y - start.y)
        case .quick: m.quickDragged(to: p, subtract: subtractDrag)
        case .brush: m.brushDragged(to: p, subtract: subtractDrag)
        case .lasso: m.liveStroke.append(p)
        case .box(let a): m.liveBox = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard let m = model else { return }
        switch drag {
        case .none: break
        case .pan: NSCursor.openHand.set()
        case .quick: m.quickEnded(subtract: subtractDrag)
        case .brush: m.brushEnded()
        case .lasso: m.lassoEnded(subtract: subtractDrag)
        case .box:
            if let b = m.liveBox { m.objectSelect(b, subtract: subtractDrag) }
            m.liveBox = nil
        }
        drag = .none
    }

    override func scrollWheel(with e: NSEvent) {
        guard let m = model else { return }
        if !e.modifierFlags.intersection([.option, .command]).isEmpty {
            let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            m.setZoom(m.scale * exp(d * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), anchor: point(e))
        } else {
            if m.zoom == nil { m.zoom = m.scale }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            m.pan = CGSize(width: m.pan.width + e.scrollingDeltaX * k, height: m.pan.height + e.scrollingDeltaY * k)
        }
    }

    override func magnify(with e: NSEvent) {
        guard let m = model else { return }
        m.setZoom(m.scale * (1 + e.magnification), anchor: point(e))
    }
}
