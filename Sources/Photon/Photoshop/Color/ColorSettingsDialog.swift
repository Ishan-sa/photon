import AppKit
import PhotonCore
import SwiftUI

/// Edit ▸ Color Settings… (⇧⌘K): Photoshop's Advanced Controls for how colours mix. Every document is drawn with them;
/// none is changed, so there's no History step.
@MainActor enum ColorSettingsDialog {
    /// The open dialog's OK and Cancel, for the harness.
    static var finish: ((Bool, ColorBlending) -> Void)?

    static func present() {
        let shown = PSDialog.present { close in
            let done: (Bool, ColorBlending) -> Void = { ok, v in
                finish = nil
                ColorBlending.preview(nil)
                if ok { do { try v.save() } catch { DocumentSession.shared.alert = "Couldn't save the color settings: \(error.localizedDescription)" } }
                redraw()
                close()
            }
            finish = done
            return ColorSettingsView(values: ColorBlending.load(), preview: { ColorBlending.preview($0); redraw() }, finish: done)
        }
        if !shown { finish = nil }
    }

    static func redraw() { for d in DocumentSession.shared.documents { d.redraw() } }
}

struct ColorSettingsView: View {
    @State var values: ColorBlending
    let preview: (ColorBlending?) -> Void
    let finish: (Bool, ColorBlending) -> Void
    @State private var opening: ColorBlending?
    @State private var previews = true

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Color Settings").font(.headline)
                GroupBox("Advanced Controls") {
                    Grid(alignment: .leading, verticalSpacing: 8) {
                        row("Blend RGB Colors Using Gamma:", $values.blendsRGB, $values.rgbGamma)
                        row("Blend Text Colors Using Gamma:", $values.blendsText, $values.textGamma)
                    }
                    .padding(6)
                }
                Text(note).font(.caption).foregroundStyle(.secondary).frame(width: 330, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true, clamped) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false, values) }, reset: { if let o = opening { values = o } }).frame(width: 90)
                Toggle("Preview", isOn: $previews).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear { if opening == nil { opening = values } }
        .onChange(of: values) { _, _ in if previews { preview(clamped) } }
        .onChange(of: previews) { _, on in preview(on ? clamped : nil) }
    }

    private var clamped: ColorBlending { ColorBlending(blendsRGB: values.blendsRGB, rgbGamma: values.rgbGamma, blendsText: values.blendsText, textGamma: values.textGamma) }
    private var note: String {
        "These change how every open document is shown and exported, not the documents. Photoshop's defaults: RGB off, text on at 1.45."
    }

    private func row(_ title: String, _ on: Binding<Bool>, _ gamma: Binding<Double>) -> some View {
        GridRow {
            Toggle(title, isOn: on).toggleStyle(.checkbox)
            TextField("", value: gamma, format: .number.precision(.fractionLength(2))).frame(width: 60).multilineTextAlignment(.trailing).disabled(!on.wrappedValue)
                .accessibilityLabel(title)
        }
    }
}
