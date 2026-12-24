import PhotonCore

extension FillMode {
    /// The blend mode (Normal for Behind and Clear).
    var blend: PhotonCore.BlendMode { if case .blend(let m) = self { m } else { .normal } }
}

extension DocumentModel {
    /// Fill and Stroke can use Behind and Clear: the active layer is a pixel layer whose transparent
    /// pixels aren't locked, and it is the target (not its mask, not a channel).
    var fillsTransparency: Bool {
        guard !targetsAlpha, let l = activeLayer, case .paint = l.content, !paintsMask(l) else { return false }
        return !l.locks.transparency
    }
}
