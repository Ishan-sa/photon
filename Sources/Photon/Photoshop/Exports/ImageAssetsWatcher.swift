import AppKit
import PhotonCore

/// File ▸ Generate ▸ Image Assets: while it is on in a document, the files its layers' names ask for are
/// made again after a change. A change waits a second for the next one, and for the end of a drag or
/// stroke; then only the layers that changed are drawn, off the main thread and behind everything else.
@MainActor final class ImageAssetsWatcher {
    static let shared = ImageAssetsWatcher()

    private final class Work {
        /// The revision the files are of; -1 = not made yet.
        var done: Int
        /// The document's place then: Save As makes the files again beside the new one.
        var file: URL?
        var state = ImageAssets.State()
        var wait: Task<Void, Never>?
        var make: Task<Void, Never>?
        var said = false
        init(done: Int, file: URL?) { self.done = done; self.file = file }
    }
    private var works: [UUID: Work] = [:]
    /// On or off, as last chosen: Undo goes back to a document from before the choice, which stays.
    private var chosen: [UUID: Bool] = [:]
    private var watching = false

    /// How many times files were looked at, and the last result (the harness).
    private(set) var runs = 0
    private(set) var last: ImageAssets.Change?
    func isBusy(_ doc: DocumentModel) -> Bool { works[doc.id].map { $0.wait != nil || $0.make != nil } ?? false }

    static func isOn(_ doc: DocumentModel?) -> Bool { doc?.document.imageAssets == true }

    /// The menu command. It is kept in the document; not a History step.
    func toggle(_ doc: DocumentModel) {
        let on = !Self.isOn(doc)
        chosen[doc.id] = on
        doc.refresh { $0.imageAssets = on ? true : nil }
        works[doc.id]?.wait?.cancel(); works[doc.id]?.make?.cancel()
        works[doc.id] = on ? Work(done: -1, file: doc.fileURL) : nil
        guard on else { return }
        if doc.fileURL == nil { DocumentSession.shared.showNotice("Image assets go beside the document: they are made once it is saved.") }
        else if !ImageAssets.hasNames(doc.document) { DocumentSession.shared.showNotice("Name a layer like a file, such as “logo.png” or “50% hero.jpg8”, and it becomes one.") }
        start()
        look()
    }

    /// A document came in with it on.
    func opened(_ doc: DocumentModel) { if Self.isOn(doc) { start(); look() } }

    /// Follows every open document from now on.
    private func start() {
        guard !watching else { return }
        watching = true
        follow()
    }

    private func follow() {
        withObservationTracking {
            for d in DocumentSession.shared.documents { _ = d.revision; _ = d.fileURL }
        } onChange: {
            Task { @MainActor in self.follow(); self.look() }
        }
    }

    private func look() {
        let docs = DocumentSession.shared.documents
        for id in works.keys where !docs.contains(where: { $0.id == id }) { works[id]?.wait?.cancel(); works[id]?.make?.cancel(); works[id] = nil }
        for id in chosen.keys where !docs.contains(where: { $0.id == id }) { chosen[id] = nil }
        for d in docs {
            if let c = chosen[d.id], c != Self.isOn(d), !d.isInGesture { d.refresh { $0.imageAssets = c ? true : nil } }
            guard Self.isOn(d) else { if let w = works.removeValue(forKey: d.id) { w.wait?.cancel(); w.make?.cancel() }; continue }
            // a document opened with it on: its files are there, until it changes
            guard let w = works[d.id] else { works[d.id] = Work(done: d.revision, file: d.fileURL); chosen[d.id] = true; continue }
            if w.file != d.fileURL { w.file = d.fileURL; w.done = -1 }
            if d.fileURL != nil, w.done != d.revision, w.wait == nil { wait(d, w) }
        }
    }

    private func wait(_ d: DocumentModel, _ w: Work) {
        w.wait = Task { [weak d] in
            var seen = -2
            // quiet for a second, and nothing being dragged or painted
            while let now = d?.revision, now != seen || d?.isInGesture == true {
                seen = now
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            await w.make?.value
            w.wait = nil
            if let d, !Task.isCancelled { make(d, w) }
        }
    }

    private func make(_ d: DocumentModel, _ w: Work) {
        guard let file = d.fileURL, w.make == nil else { return }
        let revision = d.revision, document = d.document, renderer = d.renderer, state = w.state, folder = ImageAssets.folder(for: file)
        w.make = Task {
            let work = Task.detached(priority: .utility) { Result { try ImageAssets.update(document, renderer: renderer, folder: folder, state: state) { !Task.isCancelled } } }
            let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            w.make = nil; runs += 1
            switch r {
            case .success(let c):
                last = c; w.state = c.state
                guard !Task.isCancelled else { return }
                w.done = revision
                if !c.wrong.isEmpty, !w.said { DocumentSession.shared.showNotice("Image Assets: \(c.wrong[0].text) (errors.txt has all of them)") }
                w.said = !c.wrong.isEmpty
            case .failure(let e):
                w.done = revision
                DocumentSession.shared.showNotice("Image Assets: \(e.localizedDescription)")
            }
            look()                                                               // changed meanwhile
        }
    }
}
