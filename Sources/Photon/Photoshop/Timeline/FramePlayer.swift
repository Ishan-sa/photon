import AppKit
import PhotonCore
import SwiftUI

/// Plays a document's frames on the canvas. The document isn't touched while it runs: the canvas is
/// given the frame to draw (`DocumentModel.shownDocument`), and the frame it stops on becomes the
/// selected one. An edit to the document stops it.
@MainActor @Observable final class FramePlayer {
    static let shared = FramePlayer()

    /// The frame on screen while it plays.
    private(set) var frame: UUID?
    private(set) var playing = false
    @ObservationIgnored private weak var doc: DocumentModel?
    @ObservationIgnored private var expected = -1
    /// Times still to go after this one; nil = Forever.
    @ObservationIgnored private var left: Int?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// What the canvas shows of `doc` while it plays, or nil for the document itself.
    func shown(_ d: DocumentModel) -> UUID? { playing && doc === d && d.revision == expected ? frame : nil }
    func isPlaying(_ d: DocumentModel) -> Bool { playing && doc === d }

    func toggle(_ d: DocumentModel) { if isPlaying(d) { stop() } else { play(d) } }

    /// Plays from the selected frame, or from the first when that's the last. `timed`: false in checks,
    /// which call `advance` themselves.
    func play(_ d: DocumentModel, timed: Bool = true) {
        stop()
        guard let a = d.document.animation, a.frames.count > 1 else { return }
        doc = d
        left = a.loops == 0 ? nil : a.loops - 1
        playing = true
        show(a.current == a.frames.last?.id ? a.frames[0].id : a.current)
        guard timed else { return }
        task = Task { [weak self] in
            var due = ContinuousClock.now
            while !Task.isCancelled, let self, self.playing {
                let s = self.doc?.document.animation.flatMap { a in self.frame.flatMap { a.frame($0) } }?.delay ?? 0
                // No delay: as fast as the screen takes them
                due += .seconds(max(s, 1.0 / 60))
                let now = ContinuousClock.now
                if due < now { due = now }                                       // behind: go on from here, don't catch up
                try? await Task.sleep(until: due, clock: .continuous)
                guard !Task.isCancelled, self.advance() else { return }
            }
        }
    }

    /// The next frame; false when it has played as often as Looping says, or the document changed.
    @discardableResult func advance() -> Bool {
        guard playing, let d = doc, let a = d.document.animation, d.revision == expected, let f = frame, let i = a.frames.firstIndex(where: { $0.id == f }) else { stop(); return false }
        if i + 1 < a.frames.count { show(a.frames[i + 1].id); return true }
        if let l = left { guard l > 0 else { stop(); return false }; left = l - 1 }
        show(a.frames[0].id)
        return true
    }

    func stop() {
        task?.cancel(); task = nil
        guard playing else { return }
        let d = doc, f = frame, same = d?.revision == expected
        playing = false; frame = nil; doc = nil
        guard let d else { return }
        if same, let f, d.document.animation?.current != f { d.refresh { try? $0.selectFrame(f) } } else { d.redraw() }
    }

    private func show(_ id: UUID) {
        guard let d = doc else { return }
        frame = id
        expected = d.revision + 1
        d.redraw()
    }
}

/// The small pictures in the strip: drawn away from the main thread once the document has been still
/// for a moment, and only the frames that look different from last time.
@MainActor @Observable final class FrameThumbs {
    private(set) var images: [UUID: CGImage] = [:]
    @ObservationIgnored private var drawn: [UUID: PhotonDocument] = [:]
    static let size = 76.0

    func update(_ doc: DocumentModel, wait: Bool = true) async {
        if wait { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, !doc.isInGesture, let a = doc.document.animation else { return }
        let ids = Set(a.frames.map(\.id))
        for k in Array(images.keys) where !ids.contains(k) { images[k] = nil; drawn[k] = nil }
        let renderer = doc.renderer, c = doc.document.canvas
        let scale = min(1, Self.size * 2 / Double(max(c.width, c.height)))
        for f in a.frames {
            guard !Task.isCancelled else { return }
            var d = doc.document.showing(frame: f.id)
            d.comps = []; d.lastState = nil
            if drawn[f.id] == d, images[f.id] != nil { continue }
            let img = await Task.detached(priority: .utility) { renderer.cgImage(renderer.render(d, scale: scale), colorSpace: d.canvas.colorSpace) }.value
            guard !Task.isCancelled else { return }
            images[f.id] = img; drawn[f.id] = d
        }
    }
}
