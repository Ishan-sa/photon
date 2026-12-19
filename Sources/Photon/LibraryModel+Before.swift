import Foundation
import PhotonCore

/// Lightroom's Before state: the unedited photo until it's set from the After (⌥⇧⌘←), from a
/// History step (right-click ▸ Copy History Step Settings to Before), or swapped (⌥⇧⌘↑).
/// Saved in the photo's sidecar so it lasts like Lightroom's (which keeps it in the catalog).
extension LibraryModel {
    /// The photo's set Before state (nil: the default, unedited photo).
    func customBefore(_ id: URL?) -> EditSettings? {
        guard let id else { return nil }
        _ = beforeVersion
        if let cached = beforeByID[id] { return cached }
        let b = isolatedPhoto != nil ? nil : Sidecar.before(for: id)
        beforeByID[id] = .some(b)
        return b
    }

    /// The Before settings as they'd be applied (the default when none has been set).
    func beforeState(_ id: URL) -> EditSettings { customBefore(id) ?? EditSettings() }

    private func setBefore(_ b: EditSettings?, for id: URL) {
        beforeByID[id] = .some(b)
        beforeVersion += 1
        guard isolatedPhoto == nil else { return }          // a single-photo session keeps it in memory
        flushSaves()
        do { try Sidecar.saveBefore(b, for: id) } catch { alert = error.localizedDescription }
    }

    /// Settings ▸ Copy After's Settings to Before.
    func copyAfterToBefore() {
        guard let id = currentID else { return }
        setBefore(edit, for: id)
        catalog.showToast("Copy After's Settings to Before")
    }

    /// Settings ▸ Copy Before's Settings to After (a History step, undoable).
    func copyBeforeToAfter() {
        guard let id = currentID else { return }
        let b = beforeState(id)
        change(label: "Copy Before's Settings to After") { $0 = b }
        catalog.showToast("Copy Before's Settings to After")
    }

    /// Settings ▸ Swap Before and After Settings.
    func swapBeforeAndAfter() {
        guard let id = currentID else { return }
        let after = edit, b = beforeState(id)
        setBefore(after, for: id)
        change(label: "Swap Before and After Settings") { $0 = b }
        catalog.showToast("Swap Before and After Settings")
    }

    /// History ▸ right-click a step ▸ Copy History Step Settings to Before.
    func copyHistoryStepToBefore(_ index: Int) {
        guard let id = currentID, let h = history[id] else { return }
        let steps = h.steps(current: edit)
        guard let step = steps.first(where: { $0.index == index }) else { return }
        setBefore(step.settings, for: id)
        catalog.showToast("Copy History Step Settings to Before")
    }
}
