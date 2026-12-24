import AppKit
import Observation
import PhotonCore
import SwiftUI

// Alpha channels on the canvas: one alone in grey, or in their Channel Options colours over the
// picture (whose own channels DocCanvasNSView draws). An edit that's under way (a stroke, an open
// filter dialog) shows here first.

/// The edit under way on alpha channels.
@MainActor @Observable final class ChannelPreview {
    static let shared = ChannelPreview()
    private(set) var docID: UUID?
    @ObservationIgnored private(set) var ids: Set<UUID> = []
    @ObservationIgnored private(set) var live: ChannelLive?
    private(set) var tick = 0
    /// The last filter or adjustment being worked out (the harness waits for it).
    @ObservationIgnored var lastTask: Task<Void, Never>?

    func show(_ l: ChannelLive, on ids: [UUID], in doc: DocumentModel) {
        if let id = ids.first, doc.document.layer(id) != nil { MaskPreview.shared.show(l, on: id, in: doc); return }     // a layer mask
        docID = doc.id; self.ids = Set(ids); live = l
        tick &+= 1
    }

    func clear() {
        MaskPreview.shared.clear()
        guard live != nil else { return }
        live = nil; ids = []; docID = nil
        tick &+= 1
    }
}

/// Draws the channels one picture at a time, always the newest asked for next.
@MainActor @Observable final class ChannelsPicture {
    struct Key: Equatable { var doc: UUID; var view: ChannelsView; var width: Int; var height: Int; var tick: Int }
    private(set) var image: CGImage?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var pending: (() -> Void)?
    @ObservationIgnored private var wanted: Key?
    /// What the canvas last showed (the harness reads it).
    @ObservationIgnored static var shown: (key: Key, image: CGImage)?
    @ObservationIgnored private(set) static var isDrawing = false
    /// Pictures drawn (PerfBrush counts them).
    @ObservationIgnored static var draws = 0

    func want(_ key: Key, _ doc: DocumentModel) {
        var v = key.view
        v.colors = .all; v.spots = []                                          // the canvas draws those
        guard !v.isPlain else { pending = nil; image = nil; wanted = nil; Self.shown = nil; return }
        if let w = wanted, w.doc != key.doc { image = nil }
        let p = ChannelPreview.shared, live = p.docID == key.doc ? p.live : nil, ids = p.ids, pkg = doc.package
        wanted = key
        let job: () -> Void = { [weak self] in
            self?.busy = true
            Self.isDrawing = true
            Task {
                let i = await Task.detached(priority: .userInitiated) {
                    DocumentChannels.canvasPicture(key.view, width: key.width, height: key.height, package: pkg, live: live, on: ids)
                }.value
                self?.finished(key, i)
            }
        }
        if busy { pending = job } else { job() }
    }

    private func finished(_ key: Key, _ i: CGImage?) {
        busy = false
        Self.isDrawing = pending != nil
        if let w = wanted, w.doc == key.doc {
            image = i
            Self.shown = i.map { (key, $0) }
            Self.draws += 1
        }
        if let p = pending { pending = nil; p() }
    }
}

struct ChannelsOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    @State private var picture = ChannelsPicture()

    var body: some View {
        let c = doc.document.canvas, p = ChannelPreview.shared
        let live = p.docID == doc.id
        let _ = p.tick
        let edge = min(SelectionOutlines.edge(for: doc, scale: mapping.scale), live ? 2048 : 4096)
        let r = DocumentSelection.rasterSize(canvas: doc.document.size, maxEdge: CGFloat(edge))
        let view = doc.maskToolState.viewMaskOnly || doc.quickMask ? ChannelsView() : doc.channels.view(in: doc.document)
        ZStack {
            if let image = picture.image {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                    .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                    .rotationEffect(.radians(mapping.rotation))
                    .position(mapping.center)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: ChannelsPicture.Key(doc: doc.id, view: view, width: r.width, height: r.height, tick: p.tick), initial: true) { _, k in picture.want(k, doc) }
    }
}
