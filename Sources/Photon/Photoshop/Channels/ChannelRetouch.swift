import AppKit
import PhotonCore

/// A Clone Stamp, Healing Brush or Spot Healing Brush stroke on the selected alpha channels. The
/// channel is worked on as a document of its own (`DocumentChannels.document`), so it is the same
/// cloning and healing as on a layer; while the button is down the first channel shows it.
@MainActor final class ChannelRetouch {
    private let doc: DocumentModel
    private let label: String
    private let spot: Bool
    private var stroke: RetouchStroke
    private var base: PhotonDocument?

    init(_ s: RetouchStroke, spot: Bool, label: String, doc: DocumentModel) {
        self.doc = doc; self.label = label; self.spot = spot; stroke = s
        GreysWork.shared.land()
        guard let id = doc.greyTargets.first else { return }
        let mask = doc.greyMask != nil
        // a big channel takes a moment to read, and the last stroke may still be going in: this one
        // shows as soon as it can
        let last = ChannelPreview.shared.lastTask
        Task {
            await last?.value
            let d = doc.document, pkg = doc.package, r = doc.renderer
            base = await Task.detached(priority: .userInitiated) {
                try? DocumentChannels.document(of: id, in: mask ? DocumentChannels.withMask(of: id, in: d, renderer: r) : d, package: pkg)
            }.value
            if !ended { show() }
        }
    }

    private var ended = false

    func move(_ points: [CurvePoint], pen: PenTrack? = nil) {
        stroke.stroke.points = points
        stroke.stroke.pen = pen
        show()
    }

    private func show() {
        guard let base, let id = doc.greyTargets.first else { return }
        // where a spot heal copies from is chosen when the stroke ends
        guard !spot else { return }
        ChannelPreview.shared.show(.document(DocumentChannels.retouched(base, [stroke]), doc.renderer, selection: doc.selection), on: [id], in: doc)
    }

    func end() {
        ended = true
        let s = stroke, spot = spot, sel = doc.selection
        doc.runOnAlphas(label, quiet: true) { try DocumentChannels.retouch([s], spot: spot, on: $0, selection: sel, in: &$1, renderer: $2) }
    }
}
