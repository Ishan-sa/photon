import AppKit
import PhotonCore
import SwiftUI

/// Select ▸ Color Range…: pick colours with the eyedroppers in the preview (⇧ or + adds,
/// ⌥ or − subtracts), or a preset (Highlights, Midtones, Shadows, Skin Tones); Fuzziness widens
/// the range. The preview shows the selection in grey, or the image.
struct ColorRangeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    @Bindable private var st = SmartSelectionState.shared

    private enum Sampler: String { case pick, add, subtract }
    @State private var sampler: Sampler = .pick
    @State private var showImage = false
    @State private var source: RGBABitmap?
    @State private var lab: LabImage?
    @State private var imageCG: CGImage?
    /// The settings as the dialog opened (⌥ Reset).
    @State private var opening: Opening?

    private struct Opening {
        var mode: ColorRangeSelect.Mode, fuzziness: Double, invert: Bool, samples: [RGB], subtract: [RGB]
    }

    private static let previewEdge: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Color Range").font(.headline)
            if doc.maskToolState.colorRangeForMask, let l = doc.activeLayer {
                Text("OK puts the range into “\(l.name)”'s mask.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Select:").frame(width: 70, alignment: .trailing)
                Picker("", selection: $st.colorRangeMode) {
                    ForEach(ColorRangeSelect.Mode.allCases, id: \.self) { m in
                        Label(m.label, systemImage: m == .sampled ? "eyedropper" : "circle.lefthalf.filled").tag(m)
                    }
                }
                .labelsHidden().frame(width: 200)
            }
            HStack {
                Text("Fuzziness:").frame(width: 70, alignment: .trailing)
                Slider(value: $st.fuzziness, in: 0...200).frame(width: 200)
                Text("\(Int(st.fuzziness.rounded()))").monospacedDigit().frame(width: 32, alignment: .trailing)
            }
            .disabled(st.colorRangeMode != .sampled && st.colorRangeMode != .skinTones)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 8) {
                    preview
                    Picker("", selection: $showImage) {
                        Text("Selection").tag(false)
                        Text("Image").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Button("OK") { apply() }.keyboardShortcut(.defaultAction).frame(width: 90)
                    PSCancelButton(cancel: { doc.maskToolState.colorRangeForMask = false; dismiss() }, reset: reset).frame(width: 90)
                    Divider().frame(width: 90)
                    HStack(spacing: 4) {
                        samplerButton(.pick, "eyedropper", "Pick a colour (replaces the samples)")
                        samplerButton(.add, "plus.circle", "Add to the samples (⇧-click)")
                        samplerButton(.subtract, "minus.circle", "Subtract from the samples (⌥-click)")
                    }
                    .disabled(st.colorRangeMode != .sampled)
                    Toggle("Invert", isOn: $st.colorRangeInvert).toggleStyle(.checkbox)
                    if st.colorRangeMode == .sampled {
                        swatches
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .task { await load() }
        .onDisappear { doc.maskToolState.colorRangeForMask = false }   // closed any other way
    }

    private var preview: some View {
        let w = CGFloat(source?.width ?? 300), h = CGFloat(source?.height ?? 200)
        let fit = min(Self.previewEdge / max(w, h), 1)
        return ZStack {
            Rectangle().fill(Color.black)
            if let img = showImage ? imageCG : selectionPreview() {
                Image(decorative: img, scale: 1).resizable().interpolation(.medium)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: w * fit, height: h * fit)
        .overlay(Rectangle().stroke(Color.white.opacity(0.15), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { p in sample(at: CGPoint(x: p.x / fit, y: p.y / fit)) }
        .help("Click to sample a colour")
    }

    private func samplerButton(_ s: Sampler, _ symbol: String, _ help: String) -> some View {
        Button { sampler = s } label: {
            Image(systemName: symbol).frame(width: 24, height: 20)
                .background(sampler == s ? Color.accentColor.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var swatches: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Samples").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                ForEach(Array(st.colorSamples.prefix(8).enumerated()), id: \.offset) { _, c in swatch(c, minus: false) }
                ForEach(Array(st.colorSubtract.prefix(4).enumerated()), id: \.offset) { _, c in swatch(c, minus: true) }
            }
            .frame(maxWidth: 110, alignment: .leading)
        }
    }

    private func swatch(_ c: RGB, minus: Bool) -> some View {
        Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
            .frame(width: 12, height: 12)
            .overlay(Rectangle().stroke(minus ? Color.red : Color.white.opacity(0.5), lineWidth: 1))
    }

    private func load() async {
        if st.colorSamples.isEmpty { st.colorSamples = [DocumentSession.shared.foreground] }
        if opening == nil {
            opening = Opening(mode: st.colorRangeMode, fuzziness: st.fuzziness, invert: st.colorRangeInvert,
                              samples: st.colorSamples, subtract: st.colorSubtract)
        }
        let src = await doc.selectionSource(sampleAll: true, maxEdge: Self.previewEdge)
        source = src
        lab = LabImage(src)
        imageCG = Self.image(src)
    }

    /// The selection the settings make, in grey (recomputed on every change: the preview is small).
    private func selectionPreview() -> CGImage? {
        guard let lab else { return nil }
        let s = ColorRangeSelect.select(lab, mode: st.colorRangeMode, add: st.colorSamples.map(LabImage.lab),
                                        subtract: st.colorSubtract.map(LabImage.lab), fuzziness: st.fuzziness, invert: st.colorRangeInvert)
        return s.cgImage()
    }

    private func reset() {
        guard let o = opening else { return }
        st.colorRangeMode = o.mode; st.fuzziness = o.fuzziness; st.colorRangeInvert = o.invert
        st.colorSamples = o.samples; st.colorSubtract = o.subtract
        sampler = .pick
    }

    private func sample(at p: CGPoint) {
        guard let source, st.colorRangeMode == .sampled else { return }
        let c = source.averageColor(x: Int(p.x), y: Int(p.y), radius: 1)
        let mods = NSEvent.modifierFlags
        let mode: Sampler = mods.contains(.option) ? .subtract : mods.contains(.shift) ? .add : sampler
        switch mode {
        case .pick: st.colorSamples = [c]; st.colorSubtract = []
        case .add: st.colorSamples.append(c); st.colorSubtract.removeAll { $0 == c }
        case .subtract: st.colorSubtract.append(c)
        }
    }

    private func apply() {
        let st = self.st, doc = self.doc
        // opened from the mask's Properties: OK writes the mask (the flag is spent either way)
        let intoMask = doc.maskToolState.colorRangeForMask
        doc.maskToolState.colorRangeForMask = false
        dismiss()
        Task {
            await doc.colorRangeSelect(mode: st.colorRangeMode, add: st.colorSamples, subtract: st.colorSubtract,
                                       fuzziness: st.fuzziness, invert: st.colorRangeInvert, intoMask: intoMask)
        }
    }

    nonisolated static func image(_ b: RGBABitmap) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(b.pixels) as CFData) else { return nil }
        return CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Select ▸ Modify ▸ Expand / Contract / Feather / Smooth / Border: one amount in pixels.
struct ModifySelectionSheet: View {
    @Bindable var doc: DocumentModel
    let kind: String
    @Environment(\.dismiss) private var dismiss
    @State private var amount: Double = 5
    @State private var opening: Double = 5

    private var title: String {
        switch kind {
        case "expand": "Expand Selection"
        case "contract": "Contract Selection"
        case "feather": "Feather Selection"
        case "smooth": "Smooth Selection"
        default: "Border Selection"
        }
    }

    private var field: String {
        switch kind {
        case "expand": "Expand By:"
        case "contract": "Contract By:"
        case "feather": "Feather Radius:"
        case "smooth": "Sample Radius:"
        default: "Width:"
        }
    }

    private var range: ClosedRange<Double> {
        switch kind {
        case "feather": 0.1...1000
        case "border": 1...200
        default: 1...500
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            HStack {
                Text(field).frame(width: 100, alignment: .trailing)
                TextField("", value: $amount, format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.roundedBorder).frame(width: 70)
                    .onSubmit { apply() }
                Text("pixels").foregroundStyle(.secondary)
            }
            if doc.selection == nil {
                Text("Make a selection first.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: { amount = opening })
                Button("OK") { apply() }.keyboardShortcut(.defaultAction).disabled(doc.selection == nil)
            }
        }
        .padding(18)
        .frame(width: 320)
        .onAppear { amount = SmartSelectionState.shared.modifyAmounts[kind] ?? 5; opening = amount }
    }

    private func apply() {
        let a = min(max(amount, range.lowerBound), range.upperBound)
        SmartSelectionState.shared.modifyAmounts[kind] = a
        dismiss()
        if let m = SelectionModify(kind: kind, amount: a) { doc.modifySelection(m) }
    }
}
