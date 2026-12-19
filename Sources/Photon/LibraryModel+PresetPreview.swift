import Foundation
import PhotonCore

/// Lightroom Classic's preset hover preview: with the pointer over a preset in the Presets panel,
/// the photo (and the Navigator) show its look; moving off puts the photo's own settings back.
/// Nothing is applied or recorded until the preset is clicked.
extension LibraryModel {
    func hoverPreset(_ p: Preset?) {
        guard let p, current != nil else {
            if hoverPreview != nil { hoverPreview = nil }
            return
        }
        if hoverPreview?.preset == p.id { return }
        hoverPreview = (p.id, p.apply(to: edit))
    }

    /// The settings the photo is shown with right now: a hovered preset's, else its own.
    var shownSettings: EditSettings { hoverPreview?.settings ?? edit }
}
