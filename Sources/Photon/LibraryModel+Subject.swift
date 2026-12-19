import Foundation
import PhotonCore

/// Select Subject's engine in Photos mode. The masks keep `.subject` / `.background` items that
/// render synchronously; when Settings pick a cloud service or the downloaded model, the subject
/// is worked out here first (once per photo and geometry), kept on disk under the photo's key and
/// used by every render from then on: slider drags never call the network.
extension LibraryModel {
    /// Makes sure the current photo's subject comes from the chosen engine, then runs `apply`.
    /// Apple Vision needs no work up front (the renderer runs it, as before).
    func withSubject(_ label: String, choice: SubjectEngineChoice = .auto, _ apply: @escaping @MainActor () -> Void) {
        guard subjectBusy == nil else { return }
        guard let item = current else { apply(); return }
        let e = edit
        let key = Pipeline.subjectKey(item.master, e)
        let plan = SubjectEngines.plan(choice)
        if plan.isVisionOnly {
            // Vision's subject from now on, also where another engine's was kept
            SubjectMaskStore.remove(key)
            SubjectMasker.forget(key)
            if let note = plan.note { catalog.showToast(note, seconds: 6) }
            apply()
            return
        }
        // this engine already worked on this photo as it's framed now: reuse it
        if SubjectMaskStore.engine(for: key) == plan.primary.id, let stored = SubjectMaskStore.load(key) {
            SubjectMasker.prime(key, stored.mask)
            apply()
            return
        }
        let id = item.id
        subjectBusy = SubjectEngineUI.busyLabel(label, choice: choice)
        Task.detached(priority: .userInitiated) {
            let notice: String?
            if let src = try? SourceImage(url: item.master, isRAW: item.isRAW) {
                let base = Pipeline.develop(src, e, maxDimension: 2048)
                notice = await SubjectMasker.prepare(base: base, key: key, choice: choice, persist: true).notice
            } else {
                notice = "\(label): couldn't read the photo, so Apple Vision will pick the subject."
            }
            await MainActor.run { [notice] in
                self.subjectBusy = nil
                if let notice { self.catalog.showToast(notice, seconds: 8) }
                guard self.currentID == id else { return }
                apply()
            }
        }
    }

    /// Object Selection's box on the current photo with Select Subject's engine where one fits
    /// (BiRefNet: the downloaded model or fal.ai, run on the box), then `apply`. Otherwise Apple
    /// Vision selects it when the mask renders, as before. The result is kept per photo and box,
    /// so slider drags and re-renders never run the engine again.
    func withObject(_ box: CGRect, label: String, choice: SubjectEngineChoice = .auto, _ apply: @escaping @MainActor () -> Void) {
        guard subjectBusy == nil else { return }
        guard let item = current else { apply(); return }
        let e = edit
        let key = Pipeline.subjectKey(item.master, e)
        let plan = ObjectSelection.plan(choice)
        guard let first = plan.engines.first else {
            ObjectSelection.useVision(key: key, box: box)
            if let note = plan.note { catalog.showToast(note, seconds: 6) }
            apply()
            return
        }
        if ObjectSelection.reuse(key: key, box: box, engine: first.id) { apply(); return }
        let id = item.id
        subjectBusy = first.processing == .cloud ? "\(label) (Cloud: \(first.name))" : "\(label) (\(first.name))"
        Task.detached(priority: .userInitiated) {
            let notice: String?
            if let src = try? SourceImage(url: item.master, isRAW: item.isRAW) {
                let base = Pipeline.develop(src, e, maxDimension: 2048)
                notice = await ObjectSelection.prepare(base: base, box: box, key: key, choice: choice).notice
            } else {
                ObjectSelection.useVision(key: key, box: box)
                notice = "\(label): couldn't read the photo, so Apple Vision will select the object."
            }
            await MainActor.run { [notice] in
                self.subjectBusy = nil
                if let notice { self.catalog.showToast(notice, seconds: 8) }
                guard self.currentID == id else { return }
                apply()
            }
        }
    }
}
