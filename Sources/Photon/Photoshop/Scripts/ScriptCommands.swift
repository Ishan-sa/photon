import PhotonCore

// File ▸ Scripts' commands for the document in front. The work is in PhotonCore/Scripts.

extension DocumentModel {
    /// Whether File ▸ Scripts can run it here: a script that has nothing to do is dimmed.
    func canRun(_ s: LayerScript) -> Bool { !document.canvas.isFlat && s.applies(to: document) }

    /// Delete All Empty Layers, Flatten All Layer Effects or Flatten All Masks as one History step.
    func run(_ s: LayerScript) {
        guard canRun(s) else { return }
        if transformState.isActive { commitTransform() }
        var d = document
        let r: LayerScript.Result
        do { r = try s.run(on: &d, renderer: renderer) } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        guard !r.layers.isEmpty else { return }
        let made = d
        change(label: s.label) { $0 = made }
        let kept = selectedLayerIDs.filter { made.layer($0) != nil }
        if kept.count != selectedLayerIDs.count { selectedLayerIDs = kept.isEmpty ? made.layers.last.map { [$0.id] } ?? [] : kept }
        targetsMask = false
    }
}
