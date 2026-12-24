import AppKit
import PhotonCore

/// A stroke on alpha channels or a layer mask going in at full size after the button is up. On a
/// big document that takes a few tenths of a second, so it is worked out off the main thread while
/// the canvas keeps showing the stroke as it was drawn. Whatever comes next (a click, a key, another
/// change, Undo) waits for it, so everything still happens in order.
@MainActor final class GreysWork {
    static let shared = GreysWork()

    private final class Job: @unchecked Sendable {
        let done = DispatchGroup()
        var out: Result<PhotonDocument, Error>?
    }
    private struct Pending { let job: Job, finish: @MainActor (Result<PhotonDocument, Error>?) -> Void }
    private var pending: Pending?
    private var monitor: Any?

    var isPending: Bool { pending != nil }

    func start(_ label: String, _ doc: DocumentModel, _ body: @escaping @Sendable (UUID, inout PhotonDocument) throws -> Void) {
        land()
        let mask = doc.greyMask, ids = doc.greyTargets, r = doc.renderer
        guard !ids.isEmpty else { return }
        start(doc) { d in
            if let mask { try DocumentChannels.onMask(of: mask, in: &d, renderer: r, body) } else { for id in ids { try body(id, &d) } }
        } finish: { made in
            switch made {
            case .success(let made): doc.take(made, mask: mask, ids: ids, label: label)
            case .failure(let e): doc.channelFailed(e)
            case nil: break
            }
            ChannelPreview.shared.clear()
        }
    }

    /// Any other work on a copy of the document, in the same order of things (the Background Eraser):
    /// `finish` gets the copy, on the main thread.
    func start(_ doc: DocumentModel, work: @escaping @Sendable (inout PhotonDocument) throws -> Void,
               finish: @escaping @MainActor (Result<PhotonDocument, Error>?) -> Void) {
        land()
        let start = doc.document, job = Job()
        pending = Pending(job: job, finish: finish)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] e in
            self?.land()
            return e
        }
        job.done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            job.out = Result {
                var d = start
                try work(&d)
                return d
            }
            job.done.leave()
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.pending?.job === job { self.land() } } }
        }
    }

    /// The stroke becomes its History step now (it waits for it if it has to).
    func land() {
        guard let p = pending else { return }
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        p.job.done.wait()
        p.finish(p.job.out)
    }
}

extension DocumentModel {
    /// What an edit made of the channels `ids`, or of the layer mask `mask`, as one History step.
    func take(_ made: PhotonDocument, mask: UUID?, ids: [UUID], label: String) {
        change(label: label) { d in
            if let mask { d.update(mask) { $0.mask = made.layer(mask)?.mask }; return }
            for s in made.savedSelections where ids.contains(s.id) { if let i = d.savedSelections.firstIndex(where: { $0.id == s.id }) { d.savedSelections[i].mask = s.mask } }
        }
    }
}
