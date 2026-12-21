import PhotonCore
import SwiftUI

/// Lens Corrections panel: the RAW decoder's lens profile, fringe removal, then manual
/// distortion and vignetting.
struct LensSection: View {
    @Bindable var model: LibraryModel

    private var lens: LensParams { model.edit.lens }

    var body: some View {
        PanelSection(title: "Lens Corrections", reset: { model.change { $0.lens = LensParams() } }) {
            LensProfileToggle(model: model)
            Toggle("Remove Chromatic Aberration", isOn: Binding(get: { lens.removeChromaticAberration },
                                                                set: { v in model.change { $0.lens.removeChromaticAberration = v } }))
                .controlSize(.small)
                .help("Remove purple and green fringes along high-contrast edges")
            Divider()
            Text("Manual").font(.caption).foregroundStyle(.secondary)
            SliderRow(model: model, title: "Distortion", key: \.lens.distortion, range: -100...100)
                .help("Right fixes barrel (lines bowing out), left fixes pincushion; the photo is zoomed to fill the frame")
            SliderRow(model: model, title: "Vignetting", key: \.lens.vignetting, range: -100...100)
                .help("Right brightens the corners, left darkens them")
            SliderRow(model: model, title: "Midpoint", key: \.lens.vignettingMidpoint, range: 0...100, defaultValue: 50)
                .disabled(lens.vignetting == 0)
                .help("How far the vignetting correction reaches in from the corners")
        }
    }
}

/// Enable Profile Corrections, and why it can't be used for this photo: its own view, as it
/// depends on the photo's file (it updates when one loads, not the whole panel).
private struct LensProfileToggle: View {
    @Bindable var model: LibraryModel

    /// Why the profile checkbox is off-limits for this photo, or nil when it can be used.
    private var profileUnavailable: String? {
        guard let s = model.source else { return nil }
        if !s.isRAW { return "RAW files only" }
        if !s.lensCorrectionSupported { return "No lens profile for this camera" }
        return nil
    }

    var body: some View {
        let unavailable = profileUnavailable
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Enable Profile Corrections", isOn: Binding(get: { model.edit.lens.profile && unavailable == nil },
                                                               set: { v in model.change { $0.lens.profile = v } }))
                .controlSize(.small)
                .disabled(unavailable != nil)
                .help("Use the camera's own lens correction data for distortion and vignetting")
            if let why = unavailable {
                Text(why).font(.caption2).foregroundStyle(.secondary).padding(.leading, 20)
            }
        }
    }
}
