import AppKit
import CoreImage
import PhotonCore
import SwiftUI

/// How much brighter than SDR white the screen the photo is on can go.
enum HDRScreen {
    /// `PHOTON_HDR_HEADROOM=4`: pretends, for automated runs on SDR screens (what's drawn is then checked
    /// in the frame's numbers, not on the screen).
    static let pretended = ProcessInfo.processInfo.environment["PHOTON_HDR_HEADROOM"].flatMap(Double.init).map { CGFloat($0) }

    /// 1 = an SDR screen. What the screen can do at most: macOS gives an app the headroom once it draws HDR.
    @MainActor static func headroom(_ screen: NSScreen?) -> CGFloat {
        pretended ?? max(1, screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
    }
}

extension LibraryModel {
    /// The photo is being edited in HDR.
    var editsHDR: Bool { edit.hdr.enabled && !showOriginal }
    /// The preview shows the HDR look (values above SDR white) rather than the SDR one.
    var previewsHDR: Bool { editsHDR && displayHeadroom > 1.01 && !previewSDR && !visualizeHDR && softProof == nil && !(showDepth && edit.lensBlur.active) }
}

/// Basic's HDR part, under the tone buttons: HDR Limit, Visualize HDR, Preview for SDR Display and its settings.
struct HDRControls: View {
    @Bindable var model: LibraryModel

    var body: some View {
        if model.edit.hdr.enabled {
            VStack(alignment: .leading, spacing: 6) {
                if model.source?.hasHDR == false {
                    note("This photo has nothing brighter than SDR white. Exposure and Whites can take it there.")
                } else if model.displayHeadroom <= 1.01 {
                    note("This screen doesn't show HDR: the preview is the photo's look on SDR screens. Visualize HDR shows what's brighter.")
                }
                SliderRow(model: model, title: "HDR Limit", key: \.hdr.limit, range: 0...HDRParams.maxLimit, step: 0.05, decimals: 2, defaultValue: HDRParams.maxLimit)
                    .help("How many stops above SDR white the brightest parts may go")
                Toggle("Visualize HDR", isOn: $model.visualizeHDR).controlSize(.small)
                    .help("Show what's brighter than SDR white in colour: up to 1 stop cyan, 2 blue, 3 purple, 4 magenta")
                Toggle("Preview for SDR Display", isOn: $model.previewSDR).controlSize(.small)
                    .help("Show the photo as screens without HDR do, and set how it looks there")
                if model.previewSDR {
                    Text("SDR Rendition Settings").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .onTapGesture(count: 2) { model.change(label: "Reset SDR Rendition") { $0.hdr.sdr = SDRRendition() } }
                        .help("Double-click to reset")
                    SliderRow(model: model, title: "Brightness", key: \.hdr.sdr.brightness, range: -100...100)
                    SliderRow(model: model, title: "Contrast", key: \.hdr.sdr.contrast, range: -100...100)
                    SliderRow(model: model, title: "Clarity", key: \.hdr.sdr.clarity, range: -100...100)
                    SliderRow(model: model, title: "Highlights", key: \.hdr.sdr.highlights, range: -100...100)
                    SliderRow(model: model, title: "Shadows", key: \.hdr.sdr.shadows, range: -100...100)
                    SliderRow(model: model, title: "Midtones", key: \.hdr.sdr.midtones, range: -100...100)
                    SliderRow(model: model, title: "Whites", key: \.hdr.sdr.whites, range: -100...100)
                    SliderRow(model: model, title: "Color Saturation", key: \.hdr.sdr.saturation, range: -100...100)
                }
            }
            Divider()
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The HDR button beside Auto.
struct HDRButton: View {
    let model: LibraryModel
    var body: some View { Face(model: model, on: model.edit.hdr.enabled, ready: model.source != nil).equatable() }

    /// Drawn again only when it looks different, not at every step of a slider.
    private struct Face: View, @MainActor Equatable {
        let model: LibraryModel, on: Bool, ready: Bool
        static func == (a: Face, b: Face) -> Bool { a.model === b.model && a.on == b.on && a.ready == b.ready }

        var body: some View {
            Toggle("HDR", isOn: Binding(get: { on }, set: { v in
                model.change { $0.hdr.enabled = v }
                if !v { model.visualizeHDR = false; model.previewSDR = false }
            }))
            .toggleStyle(.button).controlSize(.small)
            .disabled(!ready)
            .help("Edit in HDR: highlights brighter than SDR white, on screens that show them and in HDR files")
        }
    }
}

/// The histogram of a photo edited in HDR: SDR on the left, a part for each stop above it on the right;
/// the stops this screen can't show are dimmed. The line under them is yellow where the photo goes and red
/// where the HDR Limit cuts it.
struct HDRHistogramGraph: View {
    let histogram: HDRHistogram?
    let headroom: CGFloat
    let limit: Double

    static let split = CGFloat(HDRHistogram.sdrBins) / CGFloat(HDRHistogram.bins)

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.085)))
            let mid = (size.width * Self.split).rounded(), stop = (size.width - mid) / CGFloat(HDRHistogram.stops)
            let shown = max(0, log2(headroom))
            for s in 0..<HDRHistogram.stops {
                let part = CGRect(x: mid + stop * CGFloat(s), y: 0, width: stop, height: size.height)
                ctx.fill(Path(part), with: .color(.white.opacity(CGFloat(s) < shown ? 0.07 : 0.02)))
                ctx.stroke(Path { $0.move(to: part.origin); $0.addLine(to: CGPoint(x: part.minX, y: size.height)) }, with: .color(.white.opacity(s == 0 ? 0.35 : 0.08)), lineWidth: 1)
            }
            ctx.draw(Text("SDR").font(.system(size: 8, weight: .medium)).foregroundStyle(.white.opacity(0.4)), at: CGPoint(x: mid / 2, y: 9))
            ctx.draw(Text("HDR").font(.system(size: 8, weight: .medium)).foregroundStyle(.white.opacity(0.4)), at: CGPoint(x: (mid + size.width) / 2, y: 9))
            guard let h = histogram else { return }
            let channels = [h.red, h.green, h.blue].map(HistogramGraph.smoothed)
            let inner = channels.flatMap { $0[2..<(HDRHistogram.bins - 2)] }.max() ?? 0
            let peak = inner > 0 ? inner : (channels.flatMap { $0 }.max() ?? 0)
            guard peak > 0 else { return }
            let colors: [Color] = [Color(red: 0.47, green: 0.07, blue: 0.07), Color(red: 0.07, green: 0.46, blue: 0.09), Color(red: 0.08, green: 0.14, blue: 0.46)]
            ctx.drawLayer { layer in
                layer.blendMode = .plusLighter
                for (bins, color) in zip(channels, colors) { layer.fill(HistogramGraph.curve(bins, peak: peak, in: size, top: 16), with: .color(color)) }
            }
            if shown < CGFloat(HDRHistogram.stops) {        // what this screen can't show
                let x = mid + stop * shown
                ctx.fill(Path(CGRect(x: x, y: 0, width: size.width - x, height: size.height)), with: .color(.black.opacity(0.35)))
            }
            if h.topStops > 0 {
                let to = mid + stop * CGFloat(min(Double(h.topStops), limit))
                ctx.fill(Path(CGRect(x: mid, y: size.height - 2, width: to - mid, height: 2)), with: .color(.yellow.opacity(0.8)))
                if h.clipped > 0.0001 { ctx.fill(Path(CGRect(x: to - 5, y: size.height - 2, width: 5, height: 2)), with: .color(.red)) }
            }
            let l = mid + stop * CGFloat(limit)
            if limit < HDRParams.maxLimit { ctx.stroke(Path { $0.move(to: CGPoint(x: l, y: 0)); $0.addLine(to: CGPoint(x: l, y: size.height)) }, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 2])) }
        }
        .help(help)
    }

    private var help: String {
        guard let h = histogram else { return "SDR on the left, HDR on the right, a part for each stop" }
        return h.aboveSDR > 0.0001 ? String(format: "%.1f%% of the photo is brighter than SDR white, by up to %.1f stops", h.aboveSDR * 100, h.topStops) : "Nothing in the photo is brighter than SDR white"
    }
}

/// The export dialog's HDR Output and Maximize Compatibility.
struct HDRExportRow: View {
    @Binding var options: ExportOptions
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("HDR Output", isOn: Binding(get: { options.hdr != nil }, set: { options.hdr = $0 ? HDRExport() : nil }))
                .help("Photos edited in HDR are exported in HDR. The others are exported as usual.")
            if options.hdr != nil {
                Toggle("Maximize Compatibility", isOn: Binding(get: { options.format == .jpeg || options.format.choosesGainMap && options.hdr?.maximizeCompatibility != false },
                                                               set: { options.hdr?.maximizeCompatibility = $0 }))
                    .disabled(!options.format.choosesGainMap)
                    .help(options.format.choosesGainMap ? "The file looks right everywhere: an SDR picture with a gain map that makes it HDR. Off: the HDR picture alone, for apps that show it."
                          : options.format == .jpeg ? "A JPEG is always an SDR picture with a gain map that makes it HDR" : "\(options.format.label) files hold the HDR picture alone")
                    .padding(.leading, 18)
            }
        }
    }
}
