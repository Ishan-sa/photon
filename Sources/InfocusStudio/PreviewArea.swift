import AppKit
import StudioCore
import SwiftUI

/// The big photo view: Metal preview plus grid / guides / crop overlays and their gestures.
struct PreviewArea: View {
    @Bindable var model: LibraryModel
    @State private var liveGuide: Guide?              // guide being drawn (source px)
    @State private var endpointDrag: (index: Int, end: Int)?
    @State private var cropDrag: (handle: CropHandle, start: CropRect)?
    @State private var panStart: CGSize?

    private var backing: CGFloat { NSApp.keyWindow?.backingScaleFactor ?? NSApp.mainWindow?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    var body: some View {
        GeometryReader { geo in
            let preview = model.previewImage()
            let full = preview?.fullSize ?? .zero
            let vt = model.zoomed
                ? ViewTransform.actualPixels(full, in: geo.size, backing: backing, pan: model.pan)
                : ViewTransform.fit(full, in: geo.size)
            ZStack {
                MetalPreview(image: preview?.image, fullSize: full, transform: vt)
                overlay(vt: vt, full: full)
                if model.source == nil, model.current != nil {
                    ProgressView().controlSize(.large)
                }
                if model.showOriginal {
                    VStack { HStack { Text("Before").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white); Spacer() }; Spacer() }
                        .padding(12)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(vt: vt, full: full, view: geo.size))
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard model.mode == .normal else { return }
                model.zoomed.toggle(); model.pan = .zero
            })
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.1))
    }

    // MARK: Overlay

    private func overlay(vt: ViewTransform, full: CGSize) -> some View {
        Canvas { ctx, _ in
            let r = vt.rect(full)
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
                var thirds = Path()
                for i in 1...2 {
                    let fx = cr.minX + cr.width * CGFloat(i) / 3, fy = cr.minY + cr.height * CGFloat(i) / 3
                    thirds.move(to: CGPoint(x: fx, y: cr.minY)); thirds.addLine(to: CGPoint(x: fx, y: cr.maxY))
                    thirds.move(to: CGPoint(x: cr.minX, y: fy)); thirds.addLine(to: CGPoint(x: cr.maxX, y: fy))
                }
                ctx.stroke(thirds, with: .color(.white.opacity(0.4)), lineWidth: 0.5)
                for p in [CGPoint(x: cr.minX, y: cr.minY), CGPoint(x: cr.maxX, y: cr.minY), CGPoint(x: cr.minX, y: cr.maxY), CGPoint(x: cr.maxX, y: cr.maxY)] {
                    ctx.fill(Path(CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.white))
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Gestures

    private func dragGesture(vt: ViewTransform, full: CGSize, view: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                switch model.mode {
                case .normal:
                    guard model.zoomed else { return }
                    if panStart == nil { panStart = model.pan }
                    model.pan = CGSize(width: panStart!.width + v.translation.width, height: panStart!.height + v.translation.height)
                case .guides: guideChanged(v, vt: vt)
                case .crop: cropChanged(v, vt: vt, full: full)
                }
            }
            .onEnded { v in
                panStart = nil
                switch model.mode {
                case .normal: break
                case .guides: guideEnded(v, vt: vt)
                case .crop: break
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
        if endpointDrag != nil { model.endChange(); return }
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
            model.change { $0.guides.append(g) }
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
        let r = vt.rect(full)
        guard r.width > 0 else { return }
        func norm(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height) }
        if cropDrag == nil {
            let c = model.edit.crop
            let cr = CGRect(x: r.minX + c.x * r.width, y: r.minY + c.y * r.height, width: c.w * r.width, height: c.h * r.height)
            let handle = CropHandle.hit(v.startLocation, in: cr)
            guard let handle else { return }
            cropDrag = (handle, c)
            model.beginChange()
        }
        guard let (handle, start) = cropDrag else { return }
        let ratio = start.ratio.value(imageAspect: full.width / full.height)
        let next = CropGeometry.drag(start, handle: handle, to: norm(v.location),
                                     delta: CGSize(width: v.translation.width / r.width, height: v.translation.height / r.height),
                                     ratio: ratio, imageSize: full)
        var e = model.edit
        e.crop = next
        model.edit = e
    }
}
