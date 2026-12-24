import AppKit
import PhotonCore
import SwiftUI

/// The big photo view: Metal preview plus grid / guides / crop overlays and their gestures.
struct PreviewArea: View {
    @Bindable var model: LibraryModel
    @State private var liveGuide: Guide?              // guide being drawn (source px)
    @State private var endpointDrag: (index: Int, end: Int)?
    @State private var cropDrag: (handle: CropHandle, start: CropRect)?
    @State private var panStart: CGSize?
    @State private var zoomStart: CGFloat?
    /// The box being dragged for a pending rect pick (view points).
    @State private var pickBox: (start: CGPoint, end: CGPoint)?
    @State private var rotateStart: (view: CGFloat, pointer: CGFloat)?
    @State private var hover: CGPoint?
    @State private var toggling: LibraryModel.CleanupHit?
    @State private var painting = false
    @State private var pickingSource = false
    /// ⌘-drag in the crop overlay: the line being drawn to straighten along (view points).
    @State private var straightenLine: (start: CGPoint, end: CGPoint)?
    /// The hand pressed on the photo at Fit: Lightroom zooms in at once; a drag pans and lets go
    /// back to Fit, a click keeps the zoom.
    @State private var heldZoom = false
    /// The press is a right-click (or ⌃-click): the context menu's, not the tool's.
    @State private var rightClick = false
    /// Dragging a mask pin: the mask and where the drag started (normalised).
    @State private var pinDrag: (id: UUID, mask: Mask, start: CGPoint)?
    /// A Targeted Adjustment drag: what it moves (picked where it started) and the settings then.
    @State private var tatDrag: (target: TargetedAdjustment.Target, start: EditSettings)?
    /// Right-click outside the photo: Lightroom's Background Options.
    @AppStorage(LoupeBackground.key) private var loupeBackground = LoupeBackground.darkGray.rawValue

    private var backing: CGFloat { NSApp.keyWindow?.backingScaleFactor ?? NSApp.mainWindow?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    var body: some View {
        GeometryReader { geo in
            let _ = model.followLive()
            let preview = model.previewImage()
            let full = preview?.fullSize ?? .zero
            let vt = model.viewTransform(full: full, view: geo.size, backing: backing)
            ZStack {
                MetalPreview(image: preview?.image, fullSize: full, transform: vt, owner: model, context: model.previewContext,
                             background: (LoupeBackground(rawValue: loupeBackground) ?? .darkGray).rgb,
                             checkerboard: model.isolatedPhoto != nil && model.source?.properties[kCGImagePropertyHasAlpha] as? Bool == true,
                             hdr: model.previewsHDR)
                overlay(vt: vt, full: full, resizeAnchor: model.brushResize?.anchor, size: model.brushSize, hardness: model.brushHardness)
                if model.lightsOut != .on || model.fullPreview {
                    // L (and F): the window round the photo goes dark, then black
                    Canvas { ctx, size in
                        ctx.concatenate(vt.canvasRotation)
                        var p = Path(CGRect(x: -size.width * 2, y: -size.height * 2, width: size.width * 5, height: size.height * 5))
                        p.addRect(vt.unrotated.rect)
                        ctx.fill(p, with: .color(.black.opacity(model.fullPreview ? 1 : model.lightsOut.coverOpacity)), style: FillStyle(eoFill: true))
                    }
                    .allowsHitTesting(false)
                }
                if let l = straightenLine {
                    Path { p in p.move(to: l.start); p.addLine(to: l.end) }
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .shadow(color: .black, radius: 1)
                        .allowsHitTesting(false)
                }
                if model.source == nil, model.current != nil {
                    if model.loadingPreview != nil {
                        // Lightroom: the embedded preview, with "Loading…" until the photo is decoded
                        VStack {
                            Spacer()
                            Text("Loading…").font(.callout).foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(.black.opacity(0.6), in: Capsule())
                                .padding(.bottom, 18)
                        }
                        .allowsHitTesting(false)
                    } else {
                        ProgressView().controlSize(.large)
                    }
                }
                if let busy = model.subjectBusy {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.large)
                        Text(busy + "…").font(.callout)
                    }
                    .padding(18).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
                }
                if model.removing {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.large)
                        Text("Removing with \(model.currentEngine?.name ?? "")…").font(.callout)
                    }
                    .padding(18).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                }
                if let r = model.brushResize {
                    Text(model.toolHasHardness
                         ? String(format: "Size %.0f px   Hardness %.0f%%", model.brushSize, model.brushHardness)
                         : String(format: "Size %.0f px", model.brushSize))
                        .font(.caption.monospacedDigit()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.7), in: Capsule())
                        .position(x: r.anchor.x, y: max(14, r.anchor.y - model.brushSize / 2 * vt.scale - 18))
                }
                if let pick = model.pendingPick {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: "scope")
                            Text(pick.prompt + "   ·   Esc cancels").font(.callout)
                        }
                        .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.9), in: Capsule())
                        Spacer()
                    }
                    .padding(.top, 12).allowsHitTesting(false)
                }
                if let t = model.targeted {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: "scope")
                            Text("Targeted Adjustment: \(t.label). Drag up or down on the photo").font(.callout)
                            Button("Done") { model.targeted = nil }.controlSize(.small)
                        }
                        .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.7), in: Capsule())
                        Spacer()
                    }
                    .padding(.top, 12)
                }
                if let b = pickBox {
                    Path(CGRect(x: min(b.start.x, b.end.x), y: min(b.start.y, b.end.y),
                                width: abs(b.end.x - b.start.x), height: abs(b.end.y - b.start.y)))
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .allowsHitTesting(false)
                }
                if model.zoom != nil || model.viewRotation != 0 {
                    VStack { Spacer(); HStack {
                        Text(viewStatus).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.55), in: Capsule())
                        Spacer() } }
                        .padding(10).allowsHitTesting(false)
                }
                if model.showOriginal {
                    VStack { HStack { Text("Before").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white); Spacer() }; Spacer() }
                        .padding(12)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p } else { hover = nil }
                let over = hover.map { vt.unrotated.rect.contains(vt.unrotate($0)) } ?? false
                if model.pointerOverPhoto != over { model.pointerOverPhoto = over }
            }
            .gesture(dragGesture(vt: vt, full: full, view: geo.size))
            .onChange(of: CanvasGeometry(full: full, view: geo.size, backing: backing), initial: true) { _, g in model.canvas = g }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                switch model.tool {
                case .rotateView: model.resetViewRotation()
                case .crop: model.mode = .normal          // Lightroom: a double-click in the crop commits it
                default: break                            // the hand zooms on a single click (Lightroom)
                }
            })
        }
        .background((LoupeBackground(rawValue: loupeBackground) ?? .darkGray).color)
    }

    private var viewStatus: String {
        var parts = [String(format: model.effectiveZoom >= 1 ? "%.0f%%" : "%.1f%%", model.effectiveZoom * 100)]
        if model.viewRotationDegrees != 0 { parts.append("Rotated \(model.viewRotationDegrees)°") }
        return parts.joined(separator: "   ")
    }

    // MARK: Overlay

    /// `resizeAnchor`, `size` and `hardness` are passed in so the canvas redraws when they change.
    private func overlay(vt rotated: ViewTransform, full: CGSize, resizeAnchor: CGPoint?, size: Double, hardness: Double) -> some View {
        Canvas { ctx, _ in
            // everything is drawn unrotated, then turned with the view
            ctx.concatenate(rotated.canvasRotation)
            let vt = rotated.unrotated
            let hover = (resizeAnchor ?? self.hover).map { rotated.unrotate($0) }
            let r = vt.rect
            guard r.width > 0 else { return }
            if model.showGrid && !model.showOriginal {
                var p = Path()
                let step = max(r.width, r.height) / CGFloat(model.gridLines)
                var x = r.minX + step
                while x < r.maxX - 0.5 { p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY)); x += step }
                var y = r.minY + step
                while y < r.maxY - 0.5 { p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y)); y += step }
                ctx.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 0.5)
            }
            if model.mode == .guides, let src = model.source {
                let M = Geometry.outputMatrix(model.edit.transform, width: model.edit.workingSize(src.size).width, height: model.edit.workingSize(src.size).height)
                var all = model.edit.guides
                if let g = liveGuide { all.append(g) }
                for (i, g) in all.enumerated() {
                    let a = M.apply(g.x1, g.y1), b = M.apply(g.x2, g.y2)
                    let pa = vt.toView(CGPoint(x: a.x, y: a.y)), pb = vt.toView(CGPoint(x: b.x, y: b.y))
                    var line = Path(); line.move(to: pa); line.addLine(to: pb)
                    let selected = i == model.selectedGuide
                    ctx.stroke(line, with: .color(.black.opacity(0.6)), lineWidth: selected ? 4 : 3)
                    ctx.stroke(line, with: .color(selected ? .orange : .yellow), lineWidth: selected ? 2 : 1.5)
                    for p in [pa, pb] {
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(selected ? .orange : .yellow))
                    }
                }
            }
            if model.mode == .crop {
                let c = model.edit.crop
                let cr = CGRect(x: r.minX + c.x * r.width, y: r.minY + c.y * r.height, width: c.w * r.width, height: c.h * r.height)
                var shade = Path(r); shade.addRect(cr)
                ctx.fill(shade, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                ctx.stroke(Path(cr), with: .color(.white), lineWidth: 1)
                // O cycles the guide overlay, ⇧O turns it (Lightroom's crop overlays)
                var guides = Path()
                func inBox(_ p: CGPoint) -> CGPoint { CGPoint(x: cr.minX + p.x * cr.width, y: cr.minY + p.y * cr.height) }
                for (a, b) in model.cropGuide.lines(orientation: model.cropGuideOrientation, aspect: Double(cr.width / max(cr.height, 1))) {
                    guides.move(to: inBox(a))
                    guides.addLine(to: inBox(b))
                }
                if let s = model.cropGuide.spiral(orientation: model.cropGuideOrientation) { guides.addLines(s.map(inBox)) }
                ctx.stroke(guides, with: .color(.white.opacity(0.45)), lineWidth: 0.6)
                for p in [CGPoint(x: cr.minX, y: cr.minY), CGPoint(x: cr.maxX, y: cr.minY), CGPoint(x: cr.minX, y: cr.maxY), CGPoint(x: cr.maxX, y: cr.maxY)] {
                    ctx.fill(Path(CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.white))
                }
            }
            if model.tool == .remove, !model.showOriginal, let src = model.source {
                let ws = model.edit.workingSize(src.size)
                drawFound(&ctx, vt: vt, width: ws.width)
                for s in model.removeStrokes where model.showPins {
                    var path = Path()
                    for (i, p) in s.points.enumerated() {
                        let v = maskToView(CGPoint(x: p.x, y: p.y), vt: vt)
                        i == 0 ? path.move(to: v) : path.addLine(to: v)
                    }
                    if s.points.count == 1, let p = s.points.first {
                        let v = maskToView(CGPoint(x: p.x, y: p.y), vt: vt); path.addLine(to: CGPoint(x: v.x + 0.1, y: v.y))
                    }
                    ctx.stroke(path, with: .color(Color(red: 1, green: 0.15, blue: 0.2).opacity(0.5)),
                               style: StrokeStyle(lineWidth: s.size * ws.width * vt.scale, lineCap: .round, lineJoin: .round))
                }
                if let h = hover {
                    let rad = size / 2 * vt.scale
                    let ring = Path(ellipseIn: CGRect(x: h.x - rad, y: h.y - rad, width: 2 * rad, height: 2 * rad))
                    ctx.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 2.5)
                    ctx.stroke(ring, with: .color(.white), lineWidth: 1)
                }
            }
            if model.tool.retouches, !model.showOriginal {
                if let h = hover {
                    let rad = size / 2 * vt.scale
                    let ring = Path(ellipseIn: CGRect(x: h.x - rad, y: h.y - rad, width: 2 * rad, height: 2 * rad))
                    ctx.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 2.5)
                    ctx.stroke(ring, with: .color(.white), lineWidth: 1)
                    // where this stroke would copy from
                    let off = model.cloneOffset ?? model.cloneSource.map { s in let m = maskPoint(h, vt: vt); return CGPoint(x: s.x - m.x, y: s.y - m.y) }
                    if let off {
                        let m = maskPoint(h, vt: vt)
                        let sp = maskToView(CGPoint(x: m.x + off.x, y: m.y + off.y), vt: vt)
                        let src = Path(ellipseIn: CGRect(x: sp.x - rad, y: sp.y - rad, width: 2 * rad, height: 2 * rad))
                        ctx.stroke(src, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        var plus = Path()
                        plus.move(to: CGPoint(x: sp.x - 6, y: sp.y)); plus.addLine(to: CGPoint(x: sp.x + 6, y: sp.y))
                        plus.move(to: CGPoint(x: sp.x, y: sp.y - 6)); plus.addLine(to: CGPoint(x: sp.x, y: sp.y + 6))
                        ctx.stroke(plus, with: .color(.white), lineWidth: 1)
                    }
                }
            }
            if (model.tool == .brush || model.tool == .eraser || model.refining != nil), let h = hover, !model.showOriginal {
                let rad = size / 2 * vt.scale
                let ring = Path(ellipseIn: CGRect(x: h.x - rad, y: h.y - rad, width: 2 * rad, height: 2 * rad))
                ctx.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 2.5)
                ctx.stroke(ring, with: .color(.white), lineWidth: 1)
                let inner = rad * max(0.05, hardness / 100)
                if hardness < 95 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: h.x - inner, y: h.y - inner, width: 2 * inner, height: 2 * inner)),
                               with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            if (model.tool == .gradient || model.tool == .radial), model.showPins, let shape = model.lastMaskShape {
                switch shape {
                case .linear(let x1, let y1, let x2, let y2):
                    let a = maskToView(CGPoint(x: x1, y: y1), vt: vt), b = maskToView(CGPoint(x: x2, y: y2), vt: vt)
                    var l = Path(); l.move(to: a); l.addLine(to: b)
                    ctx.stroke(l, with: .color(.black.opacity(0.6)), lineWidth: 3)
                    ctx.stroke(l, with: .color(.white), lineWidth: 1)
                    for (p, fill) in [(a, Color.white), (b, Color.black)] {
                        let c = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                        ctx.fill(c, with: .color(fill)); ctx.stroke(c, with: .color(.gray), lineWidth: 1)
                    }
                case .radial(let cx, let cy, let rx, let ry, let f):
                    let c = maskToView(CGPoint(x: cx, y: cy), vt: vt)
                    let e = maskToView(CGPoint(x: cx + rx, y: cy + ry), vt: vt)
                    let w = abs(e.x - c.x), h = abs(e.y - c.y)
                    let outer = Path(ellipseIn: CGRect(x: c.x - w, y: c.y - h, width: 2 * w, height: 2 * h))
                    ctx.stroke(outer, with: .color(.black.opacity(0.6)), lineWidth: 3)
                    ctx.stroke(outer, with: .color(.white), lineWidth: 1)
                    let k = 1 - f
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - w * k, y: c.y - h * k, width: 2 * w * k, height: 2 * h * k)),
                               with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
                default: break
                }
            }
            // mask pins (Show Pins), the selected mask's filled
            for pin in model.visiblePins() {
                let c = maskToView(pin.at, vt: vt)
                let ring = Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
                ctx.fill(ring, with: .color(pin.selected ? .black : .white))
                ctx.stroke(ring, with: .color(pin.selected ? .white : .black.opacity(0.7)), lineWidth: 1.5)
                if pin.selected {
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(.white))
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Gestures

    private func dragGesture(vt: ViewTransform, full: CGSize, view: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard model.source != nil else { return }
                // a right-click or ⌃-click opens the context menu: it never zooms, pans or paints
                if rightClick || (panStart == nil && zoomStart == nil && !painting && LRMouse.isContextClick(NSApp.currentEvent)) {
                    rightClick = true
                    return
                }
                PanelsWait.isOn = true          // the photo keeps up with the pointer; the panels wait
                switch model.pendingPick {
                case .rect?, .area?: pickBox = (v.startLocation, v.location); return
                default: break
                }
                if case .paint(_, let point)? = model.pendingPick, !model.spaceHand || painting {
                    if !painting { painting = true; point(maskPoint(v.startLocation, vt: vt), true) }
                    point(maskPoint(v.location, vt: vt), false)
                    return
                }
                if model.pendingPick != nil, !model.spaceHand { return }
                // a mask pin: click selects its mask, drag moves the mask (Lightroom)
                if pinDrag == nil, panStart == nil, !painting, !model.spaceHand, let id = model.pin(at: v.startLocation, vt: vt),
                   let mask = model.edit.layers.first(where: { $0.id == id })?.mask {
                    model.selectedLayerID = id
                    model.beginChange()
                    pinDrag = (id, mask, maskPoint(v.startLocation, vt: vt))
                }
                if let d = pinDrag {
                    let now = maskPoint(v.location, vt: vt)
                    if hypot(v.translation.width, v.translation.height) >= 2 {
                        model.moveMaskLive(d.id, from: d.mask, dx: now.x - d.start.x, dy: now.y - d.start.y)
                    }
                    return
                }
                // the Targeted Adjustment Tool: up or down moves the sliders for what's under the pointer
                if let t = model.targeted, model.tool == .hand, !model.spaceHand, panStart == nil, !model.showOriginal {
                    if tatDrag == nil, let src = model.source {
                        let start = model.edit
                        let color = AutoWhiteBalance.sampleColor(src, start, at: maskPoint(v.startLocation, vt: vt))
                        tatDrag = (t.target(for: color, in: start), start)
                        model.beginChange()
                    }
                    if let d = tatDrag { model.edit = t.apply(d.target, to: d.start, dy: v.translation.height) }
                    return
                }
                if panStart != nil || model.tool == .hand || (model.spaceHand && !painting) {
                    if model.spaceHand { model.spaceDragged = true }
                    if panStart == nil, model.tool == .hand, !model.spaceHand, model.zoom == nil {
                        // Lightroom: pressing on the photo at Fit zooms to 1:1 there at once
                        model.setZoom(1, anchor: v.startLocation)
                        heldZoom = true
                        panStart = model.pan
                    }
                    if panStart == nil { panStart = CGSize(width: vt.center.x - view.width / 2, height: vt.center.y - view.height / 2) }
                    model.setPan(CGSize(width: panStart!.width + v.translation.width, height: panStart!.height + v.translation.height))
                    return
                }
                guard !model.showOriginal else { return }
                switch model.tool {
                case .hand: break
                case .zoom:
                    // scrubby zoom: drag right to zoom in, left to zoom out
                    guard abs(v.translation.width) > 3 || zoomStart != nil else { return }
                    if zoomStart == nil { zoomStart = model.effectiveZoom }
                    model.setZoom(zoomStart! * exp(v.translation.width / 150), anchor: v.startLocation)
                case .rotateView:
                    let c = CGPoint(x: view.width / 2, y: view.height / 2)
                    let a = atan2(v.location.y - c.y, v.location.x - c.x)
                    if rotateStart == nil { rotateStart = (model.viewRotation, atan2(v.startLocation.y - c.y, v.startLocation.x - c.x)) }
                    var angle = rotateStart!.view + a - rotateStart!.pointer
                    if NSEvent.modifierFlags.contains(.shift) { angle = (angle / (.pi / 12)).rounded() * (.pi / 12) }   // 15° steps
                    model.setViewRotation(angle)
                case .guides: guideChanged(v, vt: vt)
                case .crop:
                    // ⌘-drag: Lightroom's straighten tool, a line along something that should be level
                    if straightenLine != nil || (cropDrag == nil && NSEvent.modifierFlags.contains(.command)) {
                        straightenLine = (v.startLocation, v.location)
                    } else {
                        cropChanged(v, vt: vt, full: full)
                    }
                case .brush, .eraser: brushChanged(v, vt: vt)
                case .heal, .clone: retouchChanged(v, vt: vt)
                case .remove: removeChanged(v, vt: vt)
                case .gradient, .radial: gradientChanged(v, vt: vt)
                case .eyedropper: break
                }
            }
            .onEnded { v in
                if ProcessInfo.processInfo.environment["PHOTON_TRACE_MOUSE"] != nil { print("loupe gesture end", v.translation, "right", rightClick, "panStart", panStart as Any, "held", heldZoom) }
                PanelsWait.isOn = false
                if rightClick { rightClick = false; return }
                if pinDrag != nil { pinDrag = nil; model.endChange(); return }
                if tatDrag != nil { tatDrag = nil; model.endChange(); return }
                if case .paint? = model.pendingPick, painting { painting = false; model.endChange(); return }
                if let pick = model.pendingPick, panStart == nil {
                    // a panel asked for a click or a box: answer it and do nothing else
                    pickBox = nil
                    model.pendingPick = nil
                    switch pick {
                    case .point(_, let done):
                        done(maskPoint(v.location, vt: vt))
                    case .rect(_, let done), .area(_, let done):
                        let a = maskPoint(v.startLocation, vt: vt), b = maskPoint(v.location, vt: vt)
                        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                        if case .area = pick { done(r) } else if r.width > 0.005, r.height > 0.005 { done(r) }
                    case .paint: break
                    }
                    model.endChange()
                    return
                }
                let panned = panStart != nil
                let scrubbed = zoomStart != nil
                let held = heldZoom
                panStart = nil; zoomStart = nil; rotateStart = nil; heldZoom = false
                painting = false
                let click = hypot(v.translation.width, v.translation.height) < 3
                if panned {
                    // the hand: a click at Fit stays zoomed in, a click when zoomed goes back to Fit;
                    // a press-and-drag from Fit was a look round, so it lets go back to Fit
                    if model.tool == .hand, !model.spaceHand {
                        if held ? !click : click { model.fitOnScreen() }
                    }
                    model.endChange()
                    return
                }
                if let l = straightenLine {
                    straightenLine = nil
                    model.straighten(alongViewLine: l.start, l.end)
                }
                switch model.tool {
                case .guides: guideEnded(v, vt: vt)
                case .zoom where click && !scrubbed:
                    model.zoomStep(NSEvent.modifierFlags.contains(.option) ? -1 : 1, anchor: v.location)
                case .eyedropper where click:
                    model.eyedropper(at: maskPoint(v.location, vt: vt))
                    // the white balance selector puts itself away after a click (Lightroom's Auto Dismiss)
                    if model.selectedLayer == nil { model.tool = .hand }
                case .remove:
                    if let h = toggling { toggling = nil; if click { model.toggle(h) } }
                    else if model.removeOnRelease && !model.removeStrokes.isEmpty { model.applyRemove() }
                case .heal, .clone:
                    if pickingSource { model.setCloneSource(maskPoint(v.location, vt: vt)) }
                    else if model.tool == .heal, model.cloneSource == nil { model.autoHealLastStroke() }
                    pickingSource = false
                default: break
                }
                // always close the gesture, even if the mode changed mid-drag
                cropDrag = nil
                liveGuide = nil
                endpointDrag = nil
                model.endChange()
            }
    }

    private func matrices() -> (M: Matrix3, Mi: Matrix3)? {
        guard let src = model.source else { return nil }
        let M = Geometry.outputMatrix(model.edit.transform, width: model.edit.workingSize(src.size).width, height: model.edit.workingSize(src.size).height)
        return (M, M.inverse())
    }

    /// View point → source pixel (through the inverse transform).
    private func sourcePoint(_ p: CGPoint, vt: ViewTransform, Mi: Matrix3) -> CGPoint {
        let o = vt.toImage(p)
        let s = Mi.apply(o.x, o.y)
        return CGPoint(x: s.x, y: s.y)
    }

    private func viewPoint(_ x: Double, _ y: Double, vt: ViewTransform, M: Matrix3) -> CGPoint {
        let o = M.apply(x, y)
        return vt.toView(CGPoint(x: o.x, y: o.y))
    }

    private func guideChanged(_ v: DragGesture.Value, vt: ViewTransform) {
        guard let (M, Mi) = matrices() else { return }
        if endpointDrag == nil && liveGuide == nil {
            // grab an endpoint of an existing guide?
            for (i, g) in model.edit.guides.enumerated() {
                for (end, pt) in [(0, viewPoint(g.x1, g.y1, vt: vt, M: M)), (1, viewPoint(g.x2, g.y2, vt: vt, M: M))]
                where hypot(pt.x - v.startLocation.x, pt.y - v.startLocation.y) < 10 {
                    endpointDrag = (i, end)
                    model.selectedGuide = i
                    model.beginChange()
                    break
                }
                if endpointDrag != nil { break }
            }
            if endpointDrag == nil {
                let s = sourcePoint(v.startLocation, vt: vt, Mi: Mi)
                liveGuide = Guide(x1: s.x, y1: s.y, x2: s.x, y2: s.y)
            }
        }
        let p = sourcePoint(v.location, vt: vt, Mi: Mi)
        if let (i, end) = endpointDrag, i < model.edit.guides.count {
            var e = model.edit
            if end == 0 { e.guides[i].x1 = p.x; e.guides[i].y1 = p.y } else { e.guides[i].x2 = p.x; e.guides[i].y2 = p.y }
            model.edit = e
        } else if liveGuide != nil {
            liveGuide!.x2 = p.x; liveGuide!.y2 = p.y
        }
    }

    private func guideEnded(_ v: DragGesture.Value, vt: ViewTransform) {
        defer { liveGuide = nil; endpointDrag = nil }
        if endpointDrag != nil {
            // the correction follows once the end is let go
            var e = model.edit
            model.straightenWithGuides(&e)
            model.edit = e
            model.endChange()
            return
        }
        let moved = hypot(v.translation.width, v.translation.height)
        if moved < 6 {
            // a click: select the nearest guide, if any
            guard let (M, _) = matrices() else { return }
            model.selectedGuide = nil
            for (i, g) in model.edit.guides.enumerated() {
                let a = viewPoint(g.x1, g.y1, vt: vt, M: M), b = viewPoint(g.x2, g.y2, vt: vt, M: M)
                if distance(v.location, a, b) < 6 { model.selectedGuide = i }
            }
            return
        }
        if let g = liveGuide {
            guard model.edit.guides.count < Upright.maxGuides else {
                model.catalog.showToast("Upright takes up to four guides: click one and press ⌫ to remove it", seconds: 3)
                return
            }
            model.change { $0.guides.append(g); model.straightenWithGuides(&$0) }
            model.selectedGuide = model.edit.guides.count - 1
        }
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func cropChanged(_ v: DragGesture.Value, vt: ViewTransform, full: CGSize) {
        let r = vt.rect
        guard r.width > 0 else { return }
        func norm(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height) }
        let start = vt.unrotate(v.startLocation), loc = vt.unrotate(v.location)
        if cropDrag == nil {
            let c = model.edit.crop
            let cr = CGRect(x: r.minX + c.x * r.width, y: r.minY + c.y * r.height, width: c.w * r.width, height: c.h * r.height)
            let handle = CropHandle.hit(start, in: cr)
            guard let handle else { return }
            cropDrag = (handle, c)
            model.beginChange()
        }
        guard let (handle, startRect) = cropDrag else { return }
        let ratio = startRect.ratio.value(imageAspect: full.width / full.height)
        let next = CropGeometry.drag(startRect, handle: handle, to: norm(loc),
                                     delta: CGSize(width: (loc.x - start.x) / r.width, height: (loc.y - start.y) / r.height),
                                     ratio: ratio, imageSize: full)
        var e = model.edit
        e.crop = next
        model.edit = e
    }

    // MARK: Masks

    /// Whether the preview currently shows the cropped photo.
    private var showsCrop: Bool { (model.mode == .normal || model.showOriginal) && !model.edit.crop.isFull }

    /// View point → normalised mask coordinates (the warped photo before crop, top-left origin).
    private func maskPoint(_ p: CGPoint, vt: ViewTransform) -> CGPoint {
        guard let src = model.source else { return .zero }
        let ws = model.edit.workingSize(src.size)
        let o = vt.toImage(p)
        let c = model.edit.crop
        return showsCrop
            ? CGPoint(x: c.x + o.x / ws.width, y: c.y + o.y / ws.height)
            : CGPoint(x: o.x / ws.width, y: o.y / ws.height)
    }

    private func maskToView(_ m: CGPoint, vt: ViewTransform) -> CGPoint {
        guard let src = model.source else { return .zero }
        let ws = model.edit.workingSize(src.size)
        let c = model.edit.crop
        let o = showsCrop
            ? CGPoint(x: (m.x - c.x) * ws.width, y: (m.y - c.y) * ws.height)
            : CGPoint(x: m.x * ws.width, y: m.y * ws.height)
        return vt.toView(o)
    }

    private func brushChanged(_ v: DragGesture.Value, vt: ViewTransform) {
        guard let src = model.source else { return }
        let ws = model.edit.workingSize(src.size)
        let p = maskPoint(v.location, vt: vt)
        if !painting {
            painting = true
            let s0 = maskPoint(v.startLocation, vt: vt)
            model.beginMaskItem(.stroke(BrushStroke(points: [CurvePoint(s0.x, s0.y)], size: model.brushSize / ws.width,
                                                    hardness: model.brushHardness / 100, flow: model.brushFlow / 100,
                                                    opacity: model.brushOpacity / 100)),
                                erase: NSEvent.modifierFlags.contains(.option))          // ⌥: Lightroom's erase
        }
        guard case .stroke(var stroke) = model.lastMaskShape, let last = stroke.points.last else { return }
        // add a point once the pointer has moved a few photo pixels
        let dx = (p.x - last.x) * ws.width, dy = (p.y - last.y) * ws.height
        guard hypot(dx, dy) >= max(1.5, model.brushSize * 0.04) else { return }
        stroke.points.append(CurvePoint(p.x, p.y))
        model.updateLastMaskItem(.stroke(stroke))
    }

    private func gradientChanged(_ v: DragGesture.Value, vt: ViewTransform) {
        guard let src = model.source else { return }
        let a = maskPoint(v.startLocation, vt: vt), b = maskPoint(v.location, vt: vt)
        if !painting {
            guard hypot(v.translation.width, v.translation.height) > 3 else { return }
            painting = true
            model.beginMaskItem(model.tool == .gradient
                ? .linear(x1: a.x, y1: a.y, x2: b.x, y2: b.y)
                : .radial(cx: a.x, cy: a.y, rx: 0, ry: 0, feather: model.radialFeather / 100))
        }
        if model.tool == .gradient {
            model.updateLastMaskItem(.linear(x1: a.x, y1: a.y, x2: b.x, y2: b.y))
        } else {
            let ws = model.edit.workingSize(src.size)
            var rx = abs(b.x - a.x), ry = abs(b.y - a.y)
            if !NSEvent.modifierFlags.contains(.option) {      // a circle unless ⌥ is held
                let r = max(rx * ws.width, ry * ws.height)
                rx = r / ws.width; ry = r / ws.height
            }
            model.updateLastMaskItem(.radial(cx: a.x, cy: a.y, rx: rx, ry: ry, feather: model.radialFeather / 100))
        }
    }

    private func retouchChanged(_ v: DragGesture.Value, vt: ViewTransform) {
        guard let src = model.source else { return }
        if !painting && !pickingSource {
            if NSEvent.modifierFlags.contains(.option) { pickingSource = true; return }
            let ws = model.edit.workingSize(src.size)
            guard model.beginRetouch(at: maskPoint(v.startLocation, vt: vt), imageWidth: ws.width) else { return }
            painting = true
        }
        guard painting, let last = model.lastRetouchStroke?.stroke.points.last else { return }
        let ws = model.edit.workingSize(src.size)
        let p = maskPoint(v.location, vt: vt)
        guard hypot((p.x - last.x) * ws.width, (p.y - last.y) * ws.height) >= max(1.5, model.brushSize * 0.05) else { return }
        model.updateLastRetouch { $0.stroke.points.append(CurvePoint(p.x, p.y)) }
    }

    /// Distraction Removal's findings: a ring round each dust spot, an outline round each person. What's off is dimmed.
    private func drawFound(_ ctx: inout GraphicsContext, vt: ViewTransform, width: CGFloat) {
        guard model.showPins else { return }
        if let f = model.foundPeople {
            let a = maskToView(.zero, vt: vt), b = maskToView(CGPoint(x: 1, y: 1), vt: vt)
            let t = CGAffineTransform(a: b.x - a.x, b: 0, c: 0, d: b.y - a.y, tx: a.x, ty: a.y)
            for p in f.all {
                guard let line = f.outlines[p.id]?.applying(t) else { continue }
                let on = f.chosen.contains(p.id)
                ctx.stroke(line, with: .color(.black.opacity(0.5)), lineWidth: 3)
                ctx.stroke(line, with: .color(on ? Color(red: 1, green: 0.25, blue: 0.3) : .white.opacity(0.7)), style: StrokeStyle(lineWidth: on ? 2 : 1))
            }
        }
        if let d = model.foundDust {
            for (i, s) in d.spots.enumerated() {
                let c = maskToView(CGPoint(x: s.x, y: s.y), vt: vt), r = max(7, s.radius * 1.35 * width * vt.scale), on = !d.off.contains(i)
                let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                ctx.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3)
                ctx.stroke(ring, with: .color(on ? .white : .gray), style: StrokeStyle(lineWidth: 1.5, dash: on ? [] : [3, 3]))
            }
        }
    }

    private func removeChanged(_ v: DragGesture.Value, vt: ViewTransform) {
        guard let src = model.source, !model.removing else { return }
        let ws = model.edit.workingSize(src.size)
        let p = maskPoint(v.location, vt: vt)
        if toggling != nil { return }
        if !painting {
            let s0 = maskPoint(v.startLocation, vt: vt)
            // a click on something found switches it on or off; anywhere else paints
            if let h = model.cleanupHit(s0, slack: 9 / (vt.scale * ws.width)) { toggling = h; return }
            painting = true
            model.removeStrokes.append(BrushStroke(points: [CurvePoint(s0.x, s0.y)], size: model.brushSize / ws.width, hardness: 0.85))
        }
        guard let last = model.removeStrokes.last?.points.last else { return }
        guard hypot((p.x - last.x) * ws.width, (p.y - last.y) * ws.height) >= max(1.5, model.brushSize * 0.05) else { return }
        model.removeStrokes[model.removeStrokes.count - 1].points.append(CurvePoint(p.x, p.y))
    }
}
