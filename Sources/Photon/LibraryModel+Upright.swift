import AppKit
import PhotonCore

/// The Transform panel's Upright, as Lightroom's: Off, Auto, Guided, Level, Vertical, Full, Update.
extension LibraryModel {
    /// A mode's button. The crop and the Transform sliders start over (⌥ keeps them). The photo's lines
    /// are found off the main thread; the correction arrives as one undo step.
    func setUpright(_ mode: UprightMode, keepingCrop: Bool = false) {
        guard let item = current else { return }
        if isChanging { endChange() }
        if mode == .guided {
            // the tool to draw them with; the guides there are already count
            tool = .guides
            guard edit.transform.upright.mode != .guided else { return }
        } else if tool == .guides { tool = .hand }
        uprightWork(item, label: "Upright: \(mode.label)") { Upright.choose(mode, $0, $1, keepingCrop: keepingCrop) }
    }

    /// Update: finds the lines again, after the lens corrections changed; the crop stays.
    func updateUpright() {
        guard let item = current, Upright.needsUpdate(edit) else { return }
        uprightWork(item, label: "Update Upright") { Upright.choose($0.transform.upright.mode, $0, $1, keepingCrop: true) }
    }

    private func uprightWork(_ item: PhotoItem, label: String, _ body: @escaping @Sendable (EditSettings, SourceImage) -> EditSettings) {
        let id = item.id, e = edit
        uprightBusy.insert(id)
        UprightQueue.shared.addOperation {
            let new = (try? SourceImage(url: item.master, isRAW: item.isRAW)).map { body(e, $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.uprightBusy.remove(id)
                    guard let new, self.items.contains(where: { $0.id == id }) else { return }
                    // edits made meanwhile stay
                    let mode = new.transform.upright.mode
                    let put: (inout EditSettings) -> Void = { $0.transform = new.transform; $0.crop = new.crop }
                    if id == self.currentID { self.change(label: label, put) } else { self.change(on: id, put) }
                    if new.transform.upright.noLines, id == self.currentID {
                        self.catalog.showToast("Upright: no strong lines found", seconds: 3)
                    } else if mode == .guided, new.guides.count < 2, id == self.currentID {
                        self.catalog.showToast("Draw at least two guides", seconds: 2.5)
                    }
                }
            }
        }
    }

    /// The mode came from another photo (paste, sync, Auto Sync) or the photo was turned: its correction
    /// is worked out from its own lines, in the background, as part of the step that brought it. So are the
    /// sources of Remove spots that came from another photo.
    func workOutUpright(_ id: URL) {
        guard !uprightBusy.contains(id), let item = items.first(where: { $0.id == id }) else { return }
        let e = settings(for: id)
        uprightBusy.insert(id)
        let op = BlockOperation {
            let u = (try? SourceImage(url: item.master, isRAW: item.isRAW)).map { e.resolved($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.uprightBusy.remove(id)
                    guard let now = self.settingsIfRead(id), now.isPending else { return }
                    guard let u, !u.isPending else { return }           // (couldn't be read: stays as it is)
                    if now.transform.upright.mode == u.transform.upright.mode, now.lens == e.lens, now.quarterTurns == e.quarterTurns, now.layers == e.layers {
                        var t = now
                        t.transform.upright = u.transform.upright
                        t.layers = u.layers
                        self.settle(t, on: id)
                    } else {
                        self.workOutUpright(id)                         // changed meanwhile
                    }
                }
            }
        }
        op.queuePriority = id == currentID ? .high : .normal
        UprightQueue.shared.addOperation(op)
    }

    /// Guided: the guides changed, so the correction does. Nothing with fewer than two.
    func straightenWithGuides(_ e: inout EditSettings) {
        guard let src = source, src.url == current?.master else { return }
        if e.transform.upright.mode != .guided {
            // from another mode, or guides solved into the sliders by an older Photon: starts over
            e = Upright.choose(.guided, e, src)
        } else {
            e.transform.upright = Upright.solved(.guided, e, src)
        }
    }
}

/// Where lines are looked for: a few photos at a time (a RAW decodes for it), off the workers the app runs on.
enum UprightQueue {
    static let shared: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
}
