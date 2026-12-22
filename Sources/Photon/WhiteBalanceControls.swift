import PhotonCore
import SwiftUI

/// The top of Lightroom's Basic panel for white balance: the eyedropper, the White Balance menu,
/// and Temp / Tint. A RAW shows absolute Kelvin and tint (as shot = the camera's values);
/// JPEG/PNG/HEIC show relative −100…100 sliders, since their white balance is baked in.
struct WhiteBalanceControls: View {
    @Bindable var model: LibraryModel

    private var isRAW: Bool { model.current?.isRAW ?? false }
    /// The camera's values, once this photo's source is loaded.
    private var asShot: (kelvin: Double, tint: Double)? {
        guard let s = model.source, s.url == model.current?.master else { return nil }
        return s.asShotWhiteBalance
    }

    var body: some View {
        let light = model.edit.light
        HStack(spacing: 6) {
            Button { model.pickWhiteBalance() } label: { Image(systemName: "eyedropper") }
                .buttonStyle(.borderless).controlSize(.small)
                .help("White Balance Selector: click something that should be neutral grey")
                .disabled(model.estimatingWB)
            GroupLabel(model: model, group: .whiteBalance, title: "WB", font: .callout, primary: true)
            Spacer()
            if model.estimatingWB { ProgressView().controlSize(.mini) }
            Picker("", selection: Binding(get: { light.whiteBalanceMode(isRAW: isRAW) }, set: { model.setWhiteBalance($0) })) {
                ForEach(WhiteBalanceMode.menu(isRAW: isRAW)) { m in
                    Text(m.label).tag(m)
                }
            }
            .labelsHidden().controlSize(.small).frame(maxWidth: 128)
        }
        if isRAW, let shot = asShot {
            let eff = light.effectiveWhiteBalance(asShotKelvin: shot.kelvin, asShotTint: shot.tint)
            WBSliderRow(model: model, title: "Temp", value: eff.kelvin, range: WhiteBalance.kelvinRange,
                        position: KelvinScale.position, value: KelvinScale.kelvin, step: 50,
                        format: .number.precision(.fractionLength(0)), colors: Self.tempColors,
                        help: "Colour temperature in Kelvin. As shot: \(Int(shot.kelvin.rounded())) K. Double-click to go back.") { l, k in
                let t = l.effectiveWhiteBalance(asShotKelvin: shot.kelvin, asShotTint: shot.tint).tint
                l.setRAWWhiteBalance(kelvin: k, tint: t)
            } reset: { l in
                let t = l.effectiveWhiteBalance(asShotKelvin: shot.kelvin, asShotTint: shot.tint).tint
                l.setRAWWhiteBalance(kelvin: shot.kelvin, tint: t)
            }
            WBSliderRow(model: model, title: "Tint", value: eff.tint, range: WhiteBalance.tintRange,
                        position: { ($0 + 150) / 300 }, value: { $0 * 300 - 150 }, step: 1,
                        format: .number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)),
                        colors: Self.tintColors,
                        help: "− green, + magenta. As shot: \(Int(shot.tint.rounded())). Double-click to go back.") { l, t in
                let k = l.effectiveWhiteBalance(asShotKelvin: shot.kelvin, asShotTint: shot.tint).kelvin
                l.setRAWWhiteBalance(kelvin: k, tint: t)
            } reset: { l in
                let k = l.effectiveWhiteBalance(asShotKelvin: shot.kelvin, asShotTint: shot.tint).kelvin
                l.setRAWWhiteBalance(kelvin: k, tint: shot.tint)
            }
        } else {
            WBSliderRow(model: model, title: "Temperature", value: light.temperature, range: -100...100,
                        position: { ($0 + 100) / 200 }, value: { $0 * 200 - 100 }, step: 1,
                        format: .number.precision(.fractionLength(0)), colors: Self.tempColors,
                        help: "Warmer or cooler than the photo as it is. Double-click to reset.") { l, v in
                l.temperature = v; l.whiteBalance.mode = nil
            } reset: { l in l.temperature = 0; l.whiteBalance.mode = nil }
            WBSliderRow(model: model, title: "Tint", value: light.tint, range: -100...100,
                        position: { ($0 + 100) / 200 }, value: { $0 * 200 - 100 }, step: 1,
                        format: .number.precision(.fractionLength(0)), colors: Self.tintColors,
                        help: "− green, + magenta. Double-click to reset.") { l, v in
                l.tint = v; l.whiteBalance.mode = nil
            } reset: { l in l.tint = 0; l.whiteBalance.mode = nil }
        }
    }

    static let tempColors = [Color(red: 0.25, green: 0.45, blue: 0.95), Color(white: 0.85), Color(red: 0.98, green: 0.8, blue: 0.2)]
    static let tintColors = [Color(red: 0.3, green: 0.8, blue: 0.3), Color(white: 0.85), Color(red: 0.88, green: 0.3, blue: 0.85)]
}

/// A Basic-panel slider whose track may be non-linear (Kelvin) and whose value lives in
/// LightParams through `set`, so moving it can also clear the White Balance menu's choice.
private struct WBSliderRow: View {
    @Bindable var model: LibraryModel
    let title: String
    let value: Double
    /// The value while it's dragged: the section that made the row waits (`PanelsWait`).
    @State private var dragged: Double?
    /// The value shown.
    private var current: Double { dragged ?? value }
    let range: ClosedRange<Double>
    /// Value → slider position 0…1, and back.
    let position: (Double) -> Double
    let valueAt: (Double) -> Double
    let step: Double
    let format: FloatingPointFormatStyle<Double>
    let colors: [Color]
    let help: String
    let set: (inout LightParams, Double) -> Void
    let reset: (inout LightParams) -> Void

    init(model: LibraryModel, title: String, value: Double, range: ClosedRange<Double>,
         position: @escaping (Double) -> Double, value valueAt: @escaping (Double) -> Double, step: Double,
         format: FloatingPointFormatStyle<Double>, colors: [Color], help: String,
         set: @escaping (inout LightParams, Double) -> Void, reset: @escaping (inout LightParams) -> Void) {
        self.model = model; self.title = title; self.value = value; self.range = range
        self.position = position; self.valueAt = valueAt; self.step = step; self.format = format
        self.colors = colors; self.help = help; self.set = set; self.reset = reset
    }

    private func clamp(_ v: Double) -> Double { min(max(v, range.lowerBound), range.upperBound) }

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { model.change { reset(&$0.light) } }
                    .help(help)
                Spacer()
                TextField("", value: Binding(get: { current.rounded() + 0 }, set: { v in
                    guard v != current.rounded() + 0 else { return }       // committing the shown value changes nothing
                    model.change { set(&$0.light, clamp(v)) }
                }), format: format)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.plain)
                .font(.callout.monospacedDigit())
                .frame(width: 60)
            }
            // the track is the colour the slider moves the photo towards, like Lightroom's
            GradientSlider(value: Binding(get: { position(clamp(current)) }, set: { p in
                // the slider echoes its own position on layout; only a real move may write (and round)
                guard abs(p - position(clamp(current))) > 1e-6 else { return }
                var e = model.edit
                let v = clamp((valueAt(p) / step).rounded() * step)
                if PanelsWait.isOn { dragged = v }
                set(&e.light, v)
                model.edit = e
            }), range: 0...1, colors: colors) { editing in
                PanelsWait.isOn = editing
                if editing { model.beginChange() } else { model.endChange(); dragged = nil }
            }
            .resetsOnDoubleClick { model.change { reset(&$0.light) } }
        }
    }
}
