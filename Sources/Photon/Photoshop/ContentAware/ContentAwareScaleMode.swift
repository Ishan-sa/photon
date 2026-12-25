import AppKit
import PhotonCore
import SwiftUI

// Owner: content-aware agent. Edit ▸ Content-Aware Scale (⌥⇧⌘C): Free-Transform-like handles
// around the active layer's pixels set the new size; a seam-carved preview follows; Return
// commits a new pixel layer (the original is hidden, not changed), Esc cancels. Protect keeps a
// saved selection or skin tones whole.

@MainActor @Observable
final class ContentAwareScaleMode {
    static let shared = ContentAwareScaleMode()
    var session: CASSession?

    static func isActive(_ doc: DocumentModel) -> Bool { shared.session?.doc.id == doc.id }

    static func canBegin(_ doc: DocumentModel?) -> Bool {
        guard let doc, shared.session == nil, let l = doc.activeLayer, !l.isGroup else { return false }
        if case .adjustment = l.content { return false }
        return true
    }

    static func begin(_ doc: DocumentModel?) {
        guard let doc, canBegin(doc), let id = doc.activeLayerID else { NSSound.beep(); return }
        if doc.transformState.isActive { doc.commitTransform() }
        guard let (img, bounds) = ContentAwareDocument.layerPixels(id, in: doc.document, renderer: doc.renderer), bounds.width >= 2, bounds.height >= 2 else {
            DocumentSession.shared.alert = "“\(doc.activeLayer?.name ?? "")” has no pixels to scale."
            return
        }
        shared.session = CASSession(doc: doc, layerID: id, pixels: img, source: bounds)
    }

    static func cancel() { shared.session = nil }

    static func commit() {
        guard let s = shared.session, !s.committing else { return }
        s.commit()
    }
}

@MainActor @Observable
final class CASSession {
    enum Protect: Hashable {
        case none, skin, current
        case saved(UUID)
    }

    let doc: DocumentModel
    let layerID: UUID
    @ObservationIgnored let pixels: CIImage
    let source: CGRect
    var target: CGRect
    var protect: Protect = .none { didSet { if protect != oldValue { schedulePreview() } } }
    /// The selection when scaling started (Protect ▸ Selection).
    let selectionAtStart: Mask?
    private(set) var preview: CGImage?
    private(set) var previewRect: CGRect = .zero
    private(set) var previewing = false
    private(set) var committing = false
    @ObservationIgnored private var generation = 0

    init(doc: DocumentModel, layerID: UUID, pixels: CIImage, source: CGRect) {
        self.doc = doc; self.layerID = layerID; self.pixels = pixels; self.source = source
        target = source
        selectionAtStart = doc.selection
    }

    var widthPercent: Double {
        get { Double(target.width / source.width * 100) }
        set { let w = max(1, source.width * CGFloat(newValue) / 100); target = CGRect(x: target.minX, y: target.minY, width: w.rounded(), height: target.height); schedulePreview() }
    }
    var heightPercent: Double {
        get { Double(target.height / source.height * 100) }
        set { let h = max(1, source.height * CGFloat(newValue) / 100); target = CGRect(x: target.minX, y: target.minY, width: target.width, height: h.rounded()); schedulePreview() }
    }

    var protectMask: ContentAwareDocument.Protect {
        switch protect {
        case .none: .none
        case .skin: .skinTones
        case .current: selectionAtStart.map { .selection($0) } ?? .none
        case .saved(let id): doc.document.savedSelections.first { $0.id == id }.map { .selection($0.mask) } ?? .none
        }
    }

    /// A small carved preview for the current target.
    func schedulePreview() {
        generation += 1
        let gen = generation
        let t = target.standardized
        guard t.width >= 1, t.height >= 1 else { return }
        let d = doc.document, pkg = doc.renderer.package, img = pixels, src = source, prot = protectMask
        let cs = d.canvas.colorSpace.cgSpace, fmt = d.canvas.pixelFormat
        previewing = true
        Task {
            let cg: CGImage? = await Task.detached(priority: .userInitiated) {
                let frame = ContentAwareFrame(box: src, canvas: d.size, maxEdge: 360)
                let pic = frame.picture(img, format: fmt)
                var mask: [Float]? = nil
                switch prot {
                case .none: break
                case .skinTones: mask = ContentAwareScale.skinMask(pic)
                case .selection(let m): mask = frame.mask(ContentAwareDocument.selectionImage(m, doc: d, package: pkg))
                }
                let tw = max(1, Int((t.width * frame.k).rounded())), th = max(1, Int((t.height * frame.k).rounded()))
                return ContentAwareScale.scale(pic, width: tw, height: th, protect: mask, workEdge: 360).cgImage(colorSpace: cs)
            }.value
            guard gen == generation else { return }
            preview = cg
            previewRect = t
            previewing = false
        }
    }

    func commit() {
        let t = target.standardized.integral
        guard t.size != source.size || t.origin != source.origin else { ContentAwareScaleMode.cancel(); return }
        committing = true
        let d = doc.document, renderer = doc.renderer, id = layerID, prot = protectMask
        Task {
            let result: Result<(PhotonDocument, UUID), Error> = await Task.detached(priority: .userInitiated) {
                var x = d
                do {
                    let new = try ContentAwareDocument.scaleLayer(id, to: t, protect: prot, in: &x, renderer: renderer)
                    return .success((x, new))
                } catch { return .failure(error) }
            }.value
            ContentAwareScaleMode.cancel()
            switch result {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let (x, new)):
                doc.change(label: "Content-Aware Scale") { $0 = x }
                doc.activeLayerID = new
                doc.targetsMask = false
            }
        }
    }
}

/// Dragging the box's handles (corners and edges; ⇧ keeps the proportions) or moving it.
final class ContentAwareScaleHandler: CanvasToolHandler {
    static let shared = ContentAwareScaleHandler()
    private var grabbed: Int?           // 0…7 handles (clockwise from top-left), 8 = move
    private var startRect: CGRect = .zero
    private var startPoint: CGPoint = .zero

    static func handles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = ContentAwareScaleMode.shared.session, !s.committing else { return }
        let tol = 8 / max(doc.viewScale, 0.001)
        grabbed = Self.handles(s.target).firstIndex { hypot($0.x - e.point.x, $0.y - e.point.y) <= tol }
        if grabbed == nil, s.target.contains(e.point) { grabbed = 8 }
        startRect = s.target
        startPoint = e.point
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = ContentAwareScaleMode.shared.session, let g = grabbed else { return }
        let dx = e.point.x - startPoint.x, dy = e.point.y - startPoint.y
        var r = startRect
        if g == 8 { s.target = r.offsetBy(dx: dx, dy: dy); return }
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        if [0, 6, 7].contains(g) { minX += dx }
        if [2, 3, 4].contains(g) { maxX += dx }
        if [0, 1, 2].contains(g) { minY += dy }
        if [4, 5, 6].contains(g) { maxY += dy }
        r = CGRect(x: min(minX, maxX - 1), y: min(minY, maxY - 1), width: max(1, maxX - minX), height: max(1, maxY - minY))
        if e.modifiers.contains(.shift), [0, 2, 4, 6].contains(g) {
            // keep the start's proportions, anchored at the opposite corner
            let k = max(r.width / startRect.width, r.height / startRect.height)
            let w = startRect.width * k, h = startRect.height * k
            r = CGRect(x: g == 0 || g == 6 ? startRect.maxX - w : startRect.minX, y: g == 0 || g == 2 ? startRect.maxY - h : startRect.minY, width: w, height: h)
        }
        s.target = CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard grabbed != nil else { return }
        grabbed = nil
        ContentAwareScaleMode.shared.session?.schedulePreview()
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        switch event.keyCode {
        case 36, 76: ContentAwareScaleMode.commit(); return true
        case 53: ContentAwareScaleMode.cancel(); return true
        default: return false
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let s = ContentAwareScaleMode.shared.session else { return nil }
        return AnyView(ContentAwareScaleOverlay(session: s, mapping: mapping))
    }

    var cursor: NSCursor { .arrow }
}

struct ContentAwareScaleOverlay: View {
    let session: CASSession
    let mapping: CanvasMapping

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                func quad(_ r: CGRect) -> Path {
                    var p = Path()
                    p.addLines([mapping.toView(CGPoint(x: r.minX, y: r.minY)), mapping.toView(CGPoint(x: r.maxX, y: r.minY)),
                                mapping.toView(CGPoint(x: r.maxX, y: r.maxY)), mapping.toView(CGPoint(x: r.minX, y: r.maxY))])
                    p.closeSubpath()
                    return p
                }
                // the layer as it was is hidden while scaling (the preview stands in)
                ctx.fill(quad(session.source), with: .color(Color(white: 0.5).opacity(0.85)))
                if let img = session.preview {
                    let r = session.previewRect
                    let a = mapping.toView(CGPoint(x: r.minX, y: r.minY))
                    var c = ctx
                    c.translateBy(x: a.x, y: a.y)
                    if mapping.flipped { c.scaleBy(x: -1, y: 1) }
                    c.rotate(by: .radians(mapping.rotation))
                    c.draw(Image(decorative: img, scale: 1), in: CGRect(x: 0, y: 0, width: r.width * mapping.scale, height: r.height * mapping.scale))
                }
                let box = quad(session.target)
                ctx.stroke(box, with: .color(.black), lineWidth: 1)
                ctx.stroke(box, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                for h in ContentAwareScaleHandler.handles(session.target) {
                    let v = mapping.toView(h)
                    let r = CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)
                    ctx.fill(Path(r), with: .color(.white))
                    ctx.stroke(Path(r), with: .color(.black), lineWidth: 1)
                }
            }
            if session.previewing || session.committing {
                BusyBadge(text: session.committing ? "Content-Aware Scale…" : "Previewing…")
            }
        }
        .allowsHitTesting(false)
    }
}

/// The bar shown while scaling: size, Protect, cancel and commit.
struct ContentAwareScaleBar: View {
    @Bindable var session: CASSession

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.compress.vertical").font(.system(size: 12))
            Text("Content-Aware Scale").font(.system(size: 11, weight: .semibold))
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 16)
            PSValueField(title: "W", value: $session.widthPercent, range: 10...300, unit: "%")
            PSValueField(title: "H", value: $session.heightPercent, range: 10...300, unit: "%")
            Text("\(Int(session.target.width)) × \(Int(session.target.height)) px").monospacedDigit().foregroundStyle(.secondary)
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 16)
            Text("Protect:").foregroundStyle(.secondary)
            Picker("", selection: $session.protect) {
                Text("None").tag(CASSession.Protect.none)
                Text("Skin Tones").tag(CASSession.Protect.skin)
                if session.selectionAtStart != nil { Text("Selection").tag(CASSession.Protect.current) }
                ForEach(session.doc.document.savedSelections) { s in Text(s.name).tag(CASSession.Protect.saved(s.id)) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 16)
            Button { ContentAwareScaleMode.cancel() } label: { Image(systemName: "nosign") }.help("Cancel (Esc)")
            Button { ContentAwareScaleMode.commit() } label: { Image(systemName: "checkmark") }.help("Commit (Return)")
                .disabled(session.committing)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(PSLook.bar.opacity(0.96), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(radius: 6)
    }
}
