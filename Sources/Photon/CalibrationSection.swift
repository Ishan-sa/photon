import PhotonCore
import SwiftUI

/// Lightroom's Calibration panel: Shadows Tint, then the Red / Green / Blue primaries with
/// Hue and Saturation. A thin strip under each slider shows which way it pushes.
struct CalibrationSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Calibration", reset: { model.change { $0.calibration = CalibrationParams() } }) {
            group("Shadows")
            SliderRow(model: model, title: "Tint", key: \.calibration.shadowsTint, range: -100...100)
            strip([Color(red: 0.25, green: 0.7, blue: 0.3), Color(white: 0.45), Color(red: 0.8, green: 0.3, blue: 0.75)])

            primary("Red Primary", hue: \.calibration.redHue, saturation: \.calibration.redSaturation,
                    chip: ColorBand.red.swatch,
                    hueStops: [Color(red: 0.88, green: 0.25, blue: 0.6), ColorBand.red.swatch, ColorBand.orange.swatch])
            primary("Green Primary", hue: \.calibration.greenHue, saturation: \.calibration.greenSaturation,
                    chip: ColorBand.green.swatch,
                    hueStops: [Color(red: 0.75, green: 0.8, blue: 0.25), ColorBand.green.swatch, ColorBand.aqua.swatch])
            primary("Blue Primary", hue: \.calibration.blueHue, saturation: \.calibration.blueSaturation,
                    chip: ColorBand.blue.swatch,
                    hueStops: [ColorBand.aqua.swatch, ColorBand.blue.swatch, ColorBand.purple.swatch])
        }
    }

    private func group(_ title: String, chip: Color? = nil) -> some View {
        HStack(spacing: 6) {
            if let chip { Circle().fill(chip).frame(width: 9, height: 9) }
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func primary(_ title: String, hue: WritableKeyPath<EditSettings, Double>, saturation: WritableKeyPath<EditSettings, Double>,
                         chip: Color, hueStops: [Color]) -> some View {
        Divider()
        group(title, chip: chip)
        SliderRow(model: model, title: "Hue", key: hue, range: -100...100)
        strip(hueStops)
        SliderRow(model: model, title: "Saturation", key: saturation, range: -100...100)
        strip([Color(white: 0.45), chip])
    }

    private func strip(_ colors: [Color]) -> some View {
        LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(height: 3)
            .clipShape(Capsule())
            .padding(.horizontal, 3)
            .padding(.top, -6)
            .opacity(0.8)
    }
}
