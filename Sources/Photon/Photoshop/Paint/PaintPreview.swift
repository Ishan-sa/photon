import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. The stroke being painted, drawn over the canvas while the pointer is down,
// so a drag never re-renders the document. Dabs are stamped incrementally into a canvas-sized
// bitmap at about screen resolution (clipped to the selection); the stroke's opacity cap is the
// overlay's opacity, as Photoshop builds a stroke up to its opacity. On release the stroke is
// committed as one item and the preview stays up until the canvas shows that revision.

extension Notification.Name {
    /// Posted by the canvas view when it shows a render: userInfo "doc" (UUID), "revision" (Int).
    static let psCanvasShowedRevision = Notification.Name("PSCanvasShowedRevision")
}

@MainActor @Observable final class PaintPreview {
    static let shared = PaintPreview()

    private(set) var docID: UUID?
    /// The stroke so far over the whole canvas (top-left at canvas 0,0), or nil.
    private(set) var image: CGImage?
    private(set) var opacity: Double = 1

    @ObservationIgnored private var ctx: CGContext?
    @ObservationIgnored private var k: CGFloat = 1
    @ObservationIgnored private var height: CGFloat = 0
    @ObservationIgnored private var dabber = PaintRaster.Dabber(spacing: 1)
    @ObservationIgnored private var radius: CGFloat = 1
    @ObservationIgnored private var aliased = false
    @ObservationIgnored private var flow: Double = 1
    @ObservationIgnored private var gradient: CGGradient?
    @ObservationIgnored private var waitRevision: Int?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var generation = 0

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
        clear()
        let c = doc.document.canvas
        let backing = NSScreen.main?.backingScaleFactor ?? 2
        var scale = min(1, max(doc.viewScale, 0.01) * backing)
        scale = min(scale, 4096 / CGFloat(max(c.width, c.height, 1)))
        let w = max(1, Int((CGFloat(c.width) * scale).rounded())), h = max(1, Int((CGFloat(c.height) * scale).rounded()))
        guard let cx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        if let sel = selection, !DocumentSelection.isAll(sel),
           let m = DocumentSelection.bitmap(sel, width: w, height: h, rasters: DocumentSelection.rasters(doc.package)).cgImage {
            cx.clip(to: CGRect(x: 0, y: 0, width: w, height: h), mask: m)
        }
        cx.setShouldAntialias(!aliased)
        ctx = cx
        k = CGFloat(w) / CGFloat(c.width)
        height = CGFloat(h)
        docID = doc.id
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
        cx.setFillColor(CGColor(colorSpace: cs, components: [CGFloat(color.r), CGFloat(color.g), CGFloat(color.b), f])!)
    }

    var isActive: Bool { ctx != nil }

    /// Stamps the dabs up to canvas px `p`.
    func add(_ p: CGPoint, pressure: Double = 1) {
        guard let ctx else { return }
        let q = CGPoint(x: p.x * k, y: height - p.y * k)
        let dabs = dabber.add(q, pressure: CGFloat(pressure))
        guard !dabs.isEmpty else { return }
        for (c, pr) in dabs {
            let r = max(radius * pr, 0.5)
            if aliased {
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            } else if let gradient {
                ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
            }
        }
        image = ctx.makeImage()
    }

    /// The stroke was committed as `revision`: keep showing it until the canvas has caught up.
    func finish(revision: Int) {
        ctx = nil
        guard image != nil else { clear(); return }
        waitRevision = revision
        generation += 1
        let g = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))      // never leave a stale stroke up
            if self.generation == g { self.clear() }
        }
    }

    func clear() {
        ctx = nil
        image = nil
        docID = nil
        waitRevision = nil
    }
}

/// The preview over the canvas, in view coordinates.
struct PaintPreviewOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    var preview = PaintPreview.shared

    var body: some View {
        if let img = preview.image, preview.docID == doc.id {
            let size = mapping.canvasSize
            Image(decorative: img, scale: 1)
                .resizable()
                .interpolation(.medium)
                .frame(width: size.width * mapping.scale, height: size.height * mapping.scale)
                .rotationEffect(.radians(mapping.rotation))
                .position(mapping.center)
                .opacity(preview.opacity)
                .allowsHitTesting(false)
        }
    }
}
