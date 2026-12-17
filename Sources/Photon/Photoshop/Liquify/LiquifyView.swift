import AppKit
import PhotonCore
import SwiftUI

/// The Liquify window's content: tool strip | preview | Properties.
struct LiquifyView: View {
    @Bindable var model: LiquifyModel
    let ok: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LiquifyToolStrip(model: model)
            Rectangle().fill(PSLook.line).frame(width: 1)
            ZStack(alignment: .bottomLeading) {
                LiquifyCanvas(model: model)
                HStack(spacing: 8) {
                    Text(model.zoomLabel)
                    Text(model.tool.label + (model.tool.isBrush ? " · \(Int(model.brush.size)) px" : ""))
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(PSLook.bar.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                .padding(8)
                .allowsHitTesting(false)
                if !model.loaded {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Rectangle().fill(PSLook.line).frame(width: 1)
            LiquifyProperties(model: model, ok: ok, cancel: cancel)
                .frame(width: 290)
        }
        .background(PSLook.deep)
        .preferredColorScheme(.dark)
    }
}

extension LiquifyTool {
    var symbol: String {
        switch self {
        case .forwardWarp: "hand.draw"
        case .reconstruct: "arrow.uturn.backward.circle"
        case .smooth: "water.waves"
        case .twirlClockwise: "arrow.clockwise.circle"
        case .pucker: "arrow.down.right.and.arrow.up.left"
        case .bloat: "arrow.up.left.and.arrow.down.right"
        case .pushLeft: "arrow.left.to.line"
        case .freezeMask: "snowflake"
        case .thawMask: "drop"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }

    var help: String {
        switch self {
        case .twirlClockwise: "\(label) (C); hold ⌥ for counter-clockwise"
        case .pushLeft: "\(label) (O); drag up to push left, down to push right; ⌥ reverses"
        default: "\(label) (\(String(key).uppercased()))"
        }
    }
}

private struct LiquifyToolStrip: View {
    @Bindable var model: LiquifyModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(LiquifyTool.allCases, id: \.self) { t in
                if t == .freezeMask || t == .hand { Divider().frame(width: 26).padding(.vertical, 2) }
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14))
                        .frame(width: 30, height: 28)
                        .background(model.tool == t ? Color(white: 0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.help)
            }
            Spacer()
        }
        .padding(.top, 8)
        .frame(width: PSLook.toolBarWidth)
        .background(PSLook.bar)
    }
}

// MARK: - Properties

private struct LiquifyProperties: View {
    @Bindable var model: LiquifyModel
    let ok: () -> Void
    let cancel: () -> Void
    @State private var open: Set<String> = ["brush", "reconstruct", "mask", "view"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Properties").font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section("brush", "Brush Tool Options") { brushOptions }
                    section("reconstruct", "Brush Reconstruct Options") { reconstruct }
                    section("mask", "Mask Options") { maskOptions }
                    section("view", "View Options") { viewOptions }
                }
                .padding(12)
            }
            Rectangle().fill(PSLook.line).frame(height: 1)
            footer
        }
        .background(PSLook.dock)
        .font(.system(size: 11))
    }

    private func section<C: View>(_ id: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if open.contains(id) { open.remove(id) } else { open.insert(id) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: open.contains(id) ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.contains(id) { content().padding(.leading, 14) }
            Divider()
        }
    }

    @ViewBuilder private var brushOptions: some View {
        LiquifySlider(title: "Size", value: $model.brush.size, range: 1...15000, curved: true)
        LiquifySlider(title: "Density", value: $model.brush.density, range: 0...100)
        LiquifySlider(title: "Pressure", value: $model.brush.pressure, range: 1...100)
        LiquifySlider(title: "Rate", value: $model.brush.rate, range: 0...100)
        Toggle("Pin Edges", isOn: $model.brush.pinEdges).toggleStyle(.checkbox)
    }

    @ViewBuilder private var reconstruct: some View {
        LiquifySlider(title: "Amount", value: $model.reconstructAmount, range: 0...100, suffix: "%")
        HStack {
            Button("Reconstruct") { model.reconstruct() }.help("Moves the whole mesh back toward the original by the Amount")
            Button("Restore All") { model.restoreAll() }.help("Removes every distortion, frozen areas too")
        }
        .controlSize(.small)
        .disabled(model.mesh.isIdentity)
    }

    @ViewBuilder private var maskOptions: some View {
        HStack {
            Button("None") { model.maskNone() }.help("Thaws every frozen area")
            Button("Mask All") { model.maskAll() }.help("Freezes the whole image")
            Button("Invert All") { model.maskInvert() }.help("Swaps frozen and thawed areas")
        }
        .controlSize(.small)
    }

    @ViewBuilder private var viewOptions: some View {
        Toggle("Show Image", isOn: $model.showImage).toggleStyle(.checkbox)
        HStack {
            Toggle("Show Mesh", isOn: $model.showMesh).toggleStyle(.checkbox)
            Spacer()
            Picker("", selection: $model.meshSize) {
                Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2)
            }
            .labelsHidden().controlSize(.small).frame(width: 90)
            .disabled(!model.showMesh)
        }
        Toggle("Show Mask", isOn: $model.showMask).toggleStyle(.checkbox)
        Toggle("Show Backdrop", isOn: $model.showBackdrop).toggleStyle(.checkbox)
        if model.showBackdrop {
            HStack {
                Text("Mode").foregroundStyle(.secondary)
                Picker("", selection: $model.backdropInFront) {
                    Text("Behind").tag(false); Text("In Front").tag(true)
                }
                .labelsHidden().controlSize(.small).frame(width: 100)
                Spacer()
            }
            LiquifySlider(title: "Opacity", value: $model.backdropOpacity, range: 0...100, suffix: "%")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox)
                Spacer()
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).disabled(!model.canUndo).help("Undo (⌘Z)")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(.borderless).disabled(!model.canRedo).help("Redo (⇧⌘Z)")
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button("OK", action: ok)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.loaded)
            }
            .controlSize(.regular)
        }
        .padding(12)
        .background(PSLook.bar)
    }
}

/// A Properties slider: title, value field, suffix, then the slider (curved for wide ranges).
private struct LiquifySlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var curved = false
    var suffix = ""

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number.precision(.fractionLength(0)))
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 52)
                if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary).frame(width: 18, alignment: .leading) }
            }
            Slider(value: Binding(get: { t(value) }, set: { value = v($0) }), in: 0...1)
                .controlSize(.mini)
        }
    }

    private func t(_ v: Double) -> Double {
        let x = (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        return curved ? pow(max(x, 0), 1.0 / 3) : x
    }
    private func v(_ t: Double) -> Double {
        let x = curved ? t * t * t : t
        return (range.lowerBound + x * (range.upperBound - range.lowerBound)).rounded()
    }
}

// MARK: - Canvas

struct LiquifyCanvas: NSViewRepresentable {
    let model: LiquifyModel

    func makeNSView(context: Context) -> LiquifyCanvasNSView {
        let v = LiquifyCanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: LiquifyCanvasNSView, context: Context) {
        // read what the drawing depends on, so SwiftUI redraws when it changes
        _ = (model.rendered, model.backdrop, model.loaded, model.mesh, model.hover, model.zoom, model.pan, model.tool,
             model.brush, model.spaceHand, model.showMesh, model.meshSize, model.showMask, model.showImage, model.showBackdrop,
             model.backdropOpacity, model.backdropInFront, model.preview, model.altDown)
        v.model = model
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
}

final class LiquifyCanvasNSView: NSView {
    weak var model: LiquifyModel?

    private enum Drag { case none, pan(start: CGPoint, pan: CGSize), brush }
    private var drag = Drag.none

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
        guard let m = model else { return }
        if m.viewSize != bounds.size { m.viewSize = bounds.size }
        let c = m.canvasSize, s = m.scale, o = m.origin
        let rect = CGRect(x: o.x, y: o.y, width: c.width * s, height: c.height * s)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.patternPhase = NSPoint(x: rect.minX, y: rect.minY)
        Self.checker.setFill()
        rect.intersection(bounds).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard m.loaded else { return }
        func image(_ img: CGImage?, alpha: CGFloat = 1) {
            guard let img else { return }
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.interpolationQuality = s * PSView.backing / m.k > 2 ? .none : .high
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        let backdrop = m.showBackdrop ? m.backdrop : nil
        let alpha = CGFloat(m.backdropOpacity / 100)
        if !m.backdropInFront { image(backdrop, alpha: alpha) }
        if m.showImage { image(m.preview ? (m.rendered ?? m.original) : m.original) }
        if m.backdropInFront { image(backdrop, alpha: alpha) }
        let toView = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: o.x, ty: o.y)
        // the freeze mask, red over frozen areas
        if m.showMask, let mask = m.maskImage() {
            let r = m.meshRect.applying(toView)
            // node centres sit on the rect's edges: the image reaches half a cell past them
            let cw = r.width / CGFloat(m.mesh.cols - 1), ch = r.height / CGFloat(m.mesh.rows - 1)
            let mr = r.insetBy(dx: -cw / 2, dy: -ch / 2)
            ctx.saveGState()
            ctx.clip(to: r)
            ctx.interpolationQuality = .high
            ctx.translateBy(x: mr.minX, y: mr.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(mask, in: CGRect(origin: .zero, size: mr.size))
            ctx.restoreGState()
        }
        if m.showMesh {
            let p = CGMutablePath()
            p.addPath(m.meshPath(), transform: toView)
            ctx.addPath(p)
            ctx.setLineWidth(0.6)
            ctx.setStrokeColor(NSColor(white: 0.55, alpha: 0.9).cgColor)
            ctx.strokePath()
        }
        // brush outline
        if m.tool.isBrush, !m.spaceHand, let h = m.hover {
            let p = m.toView(h), d = max(2, m.brush.size * s)
            let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor); ctx.strokeEllipse(in: r.insetBy(dx: -0.5, dy: -0.5))
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.strokeEllipse(in: r)
            // the dense core
            let core = d * min(max(m.brush.density / 100, 0), 1) * 0.9
            if core > 4 {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
                ctx.strokeEllipse(in: CGRect(x: p.x - core / 2, y: p.y - core / 2, width: core, height: core))
            }
        }
    }

    func snapshotImage() -> CGImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    // MARK: Cursor

    override func resetCursorRects() {
        guard let m = model else { addCursorRect(bounds, cursor: .arrow); return }
        let c: NSCursor = m.spaceHand || m.tool == .hand ? .openHand : m.tool == .zoom ? .crosshair : .crosshair
        addCursorRect(bounds, cursor: c)
    }

    // MARK: Pointer

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with e: NSEvent) { model?.hover = model?.toCanvas(point(e)) }
    override func mouseExited(with e: NSEvent) { model?.hover = nil }

    override func mouseDown(with e: NSEvent) {
        guard let m = model, m.loaded else { return }
        window?.makeFirstResponder(self)
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        let tool: LiquifyTool = m.spaceHand ? .hand : m.tool
        switch tool {
        case .hand:
            if m.zoom == nil { m.zoom = m.scale }
            drag = .pan(start: v, pan: m.pan)
            NSCursor.closedHand.set()
        case .zoom:
            m.zoomStep(e.modifierFlags.contains(.option) ? -1 : 1, anchor: v)
            drag = .none
        default:
            m.strokeBegan(at: p, alt: e.modifierFlags.contains(.option))
            drag = .brush
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let m = model else { return }
        let v = point(e), p = m.toCanvas(v)
        m.hover = p
        switch drag {
        case .none: break
        case .pan(let start, let pan): m.pan = CGSize(width: pan.width + v.x - start.x, height: pan.height + v.y - start.y)
        case .brush: m.strokeDragged(to: p, alt: e.modifierFlags.contains(.option))
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard let m = model else { return }
        switch drag {
        case .none: break
        case .pan: NSCursor.openHand.set()
        case .brush: m.strokeEnded()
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
