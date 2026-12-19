import PhotonCore
import SwiftUI

// Options bars for the tools the leftovers added: Single Row / Column Marquee, Magnetic Lasso,
// Blur / Sharpen / Smudge and the Mixer Brush (each lives with its tool).

@MainActor enum NewToolOptions {
    private static var done = false

    static func install() {
        guard !done else { return }
        done = true
        for t in [PSTool.singleRowMarquee, .singleColumnMarquee] {
            PSOptionsBar.register(t) { _, _ in AnyView(SingleLineMarqueeOptionsBar()) }
        }
        PSOptionsBar.register(.magneticLasso) { _, _ in AnyView(MagneticLassoOptionsBar()) }
        for t in [PSTool.blur, .sharpen, .smudge] {
            PSOptionsBar.register(t) { s, d in AnyView(FocusToolOptionsBar(session: s, doc: d)) }
        }
        PSOptionsBar.register(.mixerBrush) { s, d in AnyView(MixerBrushOptionsBar(session: s, doc: d)) }
    }
}

/// Single Row / Column Marquee: the selection mode; Feather is greyed out at 0, as in Photoshop.
struct SingleLineMarqueeOptionsBar: View {
    @Bindable private var ui = SelectionUI.shared
    @State private var zero = 0.0

    var body: some View {
        HStack(spacing: 10) {
            SelectionModeButtons(mode: $ui.options.mode)
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
            PSValueField(title: "Feather", value: $zero, range: 0...0, unit: "px", help: "Single-pixel selections aren't feathered")
                .disabled(true)
            Text("Click to select a 1-pixel line across the image. ⇧ adds, ⌥ subtracts, ⇧⌥ intersects.")
                .foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
