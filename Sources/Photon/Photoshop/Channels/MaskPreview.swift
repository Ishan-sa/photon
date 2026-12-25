import AppKit
import CoreImage
import PhotonCore

// The tools that change a channel's greys on the active layer's mask, when that is what's targeted
// (as in Photoshop: click the mask's thumbnail, then dodge, blur, clone or filter it).

extension DocumentModel {
    /// The layer whose mask these tools change: the active one with its mask targeted. A Retouch or
    /// Sponge layer isn't one: the tools that made it paint it their own way.
    var greyMask: UUID? {
        guard maskIsTarget, !quickMask, !targetsAlpha, let l = activeLayer, !DodgeBurn.isOwnLayer(l, sponge: true) else { return nil }
        if case .adjustment(.retouch) = l.content { return nil }
        return l.id
    }

    /// What they work on: the selected alpha channels, or the targeted layer mask (as its layer).
    var greyTargets: [UUID] { targetsAlpha ? channels.alphas : greyMask.map { [$0] } ?? [] }

    /// The layer whose mask Move and Free Transform act on by itself: its mask is targeted and
    /// unlinked, or it has nothing but a mask to move (adjustment and fill layers).
    var movingMask: UUID? {
        guard let id = greyMask, let l = document.layer(id), let m = l.mask else { return nil }
        switch l.content {
        case .adjustment, .fill: return id
        default: return m.linked ? nil : id
        }
    }

    /// Move and Free Transform act on greys (alpha channels, a mask by itself), not on layers.
    var movesGreys: Bool { targetsAlpha || movingMask != nil }

    /// Shows why the targeted mask can't be changed, if it can't. True = stop.
    func maskIsLocked(for tool: PSTool) -> Bool {
        guard let id = greyMask, let l = document.layer(id), l.locks.all else { return false }
        DocumentSession.shared.alert = "Could not use the \(tool.shortName) because the layer “\(l.name)” is locked."
        return true
    }

    /// Whether this filter changes the selected channels or mask, not the layer.
    func filtersGreys(_ k: SmartFilterKind) -> Bool { targetsAlpha || (greyMask != nil && DocumentChannels.canFilter(k)) }

    /// Whether Image ▸ Adjustments ▸ `k` changes the targeted mask. On an adjustment or fill layer it
    /// doesn't: those start with the mask targeted, and the next adjustment goes on top of them.
    func adjustsMask(_ k: Adjustment.Kind) -> Bool {
        guard let id = greyMask, let l = document.layer(id), DocumentChannels.adjustments.contains(k) else { return false }
        switch l.content {
        case .adjustment, .fill: return false
        default: return true
        }
    }

    /// What the tools work on, by name.
    var greyTargetName: String {
        greyMask.map { channelName(.layerMask($0)) } ?? channels.alphas.map { channelName(.alpha($0)) }.joined(separator: ", ")
    }

    /// The channel or mask as a picture of its own, for a filter's or an adjustment's dialog.
    func greyDocument() throws -> PhotonDocument? {
        guard let id = greyTargets.first else { return nil }
        let from = greyMask == nil ? document : try DocumentChannels.withMask(of: id, in: document, renderer: renderer)
        return try DocumentChannels.document(of: id, in: from, package: package)
    }

    /// The document for the canvas: with the mask as the stroke under way leaves it.
    /// Or, while the Timeline plays, the frame it's on.
    var shownDocument: PhotonDocument {
        if let f = FramePlayer.shared.shown(self) { return document.showing(frame: f) }
        if let t = TimelinePlayer.shared.shown(self) { return document.showing(time: t) }
        if let d = DataSetPreview.shared.shown(self) { return d }                      // Image ▸ Variables, Apply Data Set
        return MaskPreview.shared.applied(to: self)
    }
}

/// A layer mask while an edit of it is under way. The canvas draws the document with this mask; the
/// document itself changes when the edit is done.
@MainActor final class MaskPreview {
    static let shared = MaskPreview()

    private struct Base { let doc: UUID, layer: UUID, mask: LayerMask?, content: LayerContent, width: Int, image: CIImage }
    private weak var doc: DocumentModel?
    private var layer: UUID?
    private var raster: String?
    private var base: Base?
    private var busy = false
    private var pending: (() -> Void)?
    /// Goes up when an edit ends: what is still being drawn for it isn't shown.
    private var turn = 0
    private(set) var draws = 0
    private static let edge = 1600

    var isDrawing: Bool { busy }

    func show(_ live: ChannelLive, on id: UUID, in doc: DocumentModel) {
        self.doc = doc
        let size = DocumentSelection.rasterSize(canvas: doc.document.size, maxEdge: CGFloat(min(Self.edge, max(doc.document.canvas.width, doc.document.canvas.height))))
        let now = turn, w = size.width, h = size.height, d = doc.document, r = doc.renderer
        guard let l = d.layer(id) else { return }
        let kept = base.flatMap { $0.doc == doc.id && $0.layer == id && $0.mask == l.mask && $0.content == l.content && $0.width == w ? $0.image : nil }
        let job: () -> Void = { [weak self] in
            self?.busy = true
            Task {
                let (from, grey) = await Task.detached(priority: .userInitiated) { () -> (CIImage?, CIImage?) in
                    guard let from = kept ?? DocumentChannels.maskPicture(of: id, in: d, width: w, height: h, renderer: r)?.ciImage else { return (nil, nil) }
                    return (from, DocumentChannels.livePicture(from, live, of: id, width: w, height: h, package: r.package)?.ciImage)
                }.value
                if let from { self?.base = Base(doc: doc.id, layer: id, mask: l.mask, content: l.content, width: w, image: from) }
                self?.finished(grey, id, now)
            }
        }
        if busy { pending = job } else { job() }
    }

    private func finished(_ grey: CIImage?, _ id: UUID, _ from: Int) {
        busy = false
        if from == turn, let grey, let doc {
            raster = MaskRaster.hold(grey, in: doc.package)
            layer = id
            draws += 1
            doc.redraw()
        }
        if let p = pending { pending = nil; p() }
    }

    func clear() {
        turn &+= 1
        pending = nil
        guard layer != nil else { return }
        layer = nil; raster = nil
        doc?.redraw()
    }

    func applied(to doc: DocumentModel) -> PhotonDocument {
        guard let layer, let raster, doc === self.doc else { return doc.document }
        var d = doc.document
        d.update(layer) { l in
            guard let was = l.mask else { return }
            var m = Mask(base: 0, items: [MaskItem(.add, .raster(id: raster))])
            m.density = was.mask.density
            l.mask?.mask = m
            l.mask?.linked = false                 // the greys are the canvas's
            l.mask?.recipes = [:]
        }
        return d
    }
}
