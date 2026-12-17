import AppKit
import PhotonCore
import SwiftUI

// Owner: selections agent. Marching ants (the selection's 50% outline, animated) and the Quick
// Mask red overlay, drawn by the canvas whatever the tool. The outline is cached per selection
// revision and resolution: exact from the paths for marquee/lasso selections, traced from a
// raster (marching squares, off the main thread) for anything else.

/// Marching ants for `doc.selection`, and the Quick Mask overlay. Drawn by the canvas for any tool.
struct SelectionOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping

    var body: some View {
        let _ = SelectionOptionsBar.registerOnce
        ZStack {
            if doc.quickMask {
                QuickMaskOverlay(doc: doc, mapping: mapping)
            } else if doc.selection != nil {
                MarchingAnts(doc: doc, mapping: mapping)
            }
        }
        .allowsHitTesting(false)
        .background { SelectionSheetHost(doc: doc) }
    }
}

/// The animated outline.
struct MarchingAnts: View {
    let doc: DocumentModel
    let mapping: CanvasMapping

    var body: some View {
        let outline = SelectionOutlines.shared.outline(doc: doc, scale: mapping.scale)
        let offset = doc.selectionTool.moveOffset ?? .zero
        TimelineView(.periodic(from: .now, by: 0.1)) { tl in
            Canvas { ctx, _ in
                guard let outline else { return }
                let t = SelectionOutlines.viewTransform(mapping, offset: offset)
                let p = Path(outline).applying(t)
                let phase = CGFloat((tl.date.timeIntervalSinceReferenceDate * 10).truncatingRemainder(dividingBy: 8))
                ctx.stroke(p, with: .color(.white), lineWidth: 1)
                ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 1, dash: [4, 4], dashPhase: phase))
            }
        }
    }
}

/// Selection outlines in canvas px, cached per document, selection revision and resolution.
@MainActor @Observable final class SelectionOutlines {
    static let shared = SelectionOutlines()

    private struct Key: Hashable { var doc: UUID; var revision: Int; var edge: Int }
    @ObservationIgnored private var cache: [UUID: (key: Key, path: CGPath)] = [:]
    @ObservationIgnored private var pending: Set<Key> = []
    /// Bumped when a traced outline arrives, so the ants redraw.
    private var tick = 0

    func touch() { tick &+= 1 }

    /// Raster resolution for tracing: about the screen's, in powers of two (512…4096).
    static func edge(for doc: DocumentModel, scale: CGFloat) -> Int {
        let c = doc.document.canvas
        let want = CGFloat(max(c.width, c.height)) * max(scale, 1e-3) * PSView.backing
        let e = pow(2, ceil(log2(max(want, 1))))
        return Int(min(max(e, 512), min(4096, pow(2, ceil(log2(CGFloat(max(c.width, c.height))))))))
    }

    /// The outline, or the last one while a new one is traced (nil if there is none yet).
    /// `wait`: trace now on this thread when it isn't cached (hit tests).
    func outline(doc: DocumentModel, scale: CGFloat, wait: Bool = false) -> CGPath? {
        _ = tick
        guard let sel = doc.selection else { return nil }
        let size = doc.document.size
        let pathOnly = DocumentSelection.isPathOnly(sel)
        let key = Key(doc: doc.id, revision: doc.selectionRevision, edge: pathOnly ? 0 : Self.edge(for: doc, scale: scale))
        if let hit = cache[doc.id], hit.key == key { return hit.path }
        // close enough: same selection, other resolution (zooming) — keep it while the new one traces
        let stale = cache[doc.id].flatMap { $0.key.revision == key.revision ? $0.path : nil }
        if pathOnly || wait {
            let p = DocumentSelection.contourPath(sel, canvas: size, maxEdge: CGFloat(max(key.edge, 1024)), rasters: doc.selectionRasters)
            cache[doc.id] = (key, p)
            return p
        }
        if !pending.contains(key) {
            pending.insert(key)
            let rasters = doc.selectionRasters
            Task.detached(priority: .userInitiated) {
                let p = DocumentSelection.contourPath(sel, canvas: size, maxEdge: CGFloat(key.edge), rasters: rasters)
                await MainActor.run {
                    let `self` = SelectionOutlines.shared
                    self.pending.remove(key)
                    // only if it's still the selection being shown
                    if let cur = self.cache[key.doc]?.key, cur.revision > key.revision { return }
                    self.cache[key.doc] = (key, p)
                    self.tick &+= 1
                }
            }
        }
        return stale
    }

    /// The outline traced for the current selection, if there is one yet.
    func cached(doc: DocumentModel) -> CGPath? {
        guard let hit = cache[doc.id], hit.key.revision == doc.selectionRevision, hit.key.doc == doc.id else { return nil }
        return hit.path
    }

    /// Canvas px → canvas view points (the mapping's scale, rotation and centre), plus an offset in canvas px.
    static func viewTransform(_ m: CanvasMapping, offset: CGSize = .zero) -> CGAffineTransform {
        CGAffineTransform(translationX: -m.canvasSize.width / 2 + offset.width, y: -m.canvasSize.height / 2 + offset.height)
            .concatenating(CGAffineTransform(scaleX: m.scale, y: m.scale))
            .concatenating(CGAffineTransform(rotationAngle: m.rotation))
            .concatenating(CGAffineTransform(translationX: m.center.x, y: m.center.y))
    }
}

/// Quick Mask: translucent red over everything that isn't selected.
struct QuickMaskOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    @State private var image: CGImage?

    private struct Key: Equatable { var revision: Int; var edge: Int }

    var body: some View {
        let c = doc.document.canvas
        let edge = min(SelectionOutlines.edge(for: doc, scale: mapping.scale), 2048)
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                    .rotationEffect(.radians(mapping.rotation))
                    .position(mapping.center)
            }
        }
        .task(id: Key(revision: doc.selectionRevision, edge: edge)) {
            let sel = doc.selection, size = doc.document.size, rasters = doc.selectionRasters
            let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                let r = DocumentSelection.rasterSize(canvas: size, maxEdge: CGFloat(edge))
                let m = DocumentSelection.image(sel, width: r.width, height: r.height, rasters: rasters)
                return Self.red(m)
            }.value
            if !Task.isCancelled { image = img }
        }
    }

    /// Red at 50% where the grey mask is black, clear where it's white.
    nonisolated static func red(_ m: CIImage) -> CGImage? {
        let red = m.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: -0.5, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 0, z: 0, w: 0.5),
        ]).cropped(to: m.extent)
        return DocumentRenderer.context.createCGImage(red, from: m.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
