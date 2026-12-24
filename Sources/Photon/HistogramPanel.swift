import CoreImage
import ImageIO
import PhotonCore
import SwiftUI

/// Histogram at the top of the Develop panel, with clipping triangles that toggle the warning,
/// and the camera settings underneath (Lightroom's layout).
struct HistogramPanel: View {
    @Bindable var model: LibraryModel
    @State private var histogram: Histogram?
    @State private var hdrHistogram: HDRHistogram?
    @State private var shownFor: ObjectIdentifier?
    /// Under the pointer (Lightroom names the region and lights it up), and the drag in it.
    @State private var hoverRegion: HistogramRegion?
    @State private var drag: (region: HistogramRegion, start: Double)?
    @AppStorage(HistogramOptions.showInfoKey) private var showInfo = true

    /// Everything the histogram depends on; a change restarts the (debounced) refresh.
    private struct Key: Equatable {
        var source: ObjectIdentifier?
        var edit: EditSettings
        var original: Bool
        var cropping: Bool
        var depth: Int
    }

    private var key: Key {
        Key(source: model.source.map(ObjectIdentifier.init), edit: model.edit,
            original: model.showOriginal, cropping: model.mode == .normal || model.showOriginal, depth: model.edit.lensBlur.active ? model.depthRevision : 0)
    }

    var body: some View {
        let _ = model.followLive()
        let info = Self.cameraInfo(model.source?.properties)
        VStack(spacing: 5) {
            ZStack(alignment: .top) {
                Group {
                    if model.editsHDR {
                        HDRHistogramGraph(histogram: hdrHistogram, headroom: model.displayHeadroom, limit: model.edit.hdr.limit)
                    } else {
                        HistogramGraph(histogram: histogram)
                    }
                }
                .overlay { regionOverlay }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { regionWidth = $0 * (model.editsHDR ? HDRHistogramGraph.split : 1) }
                .overlay { regionTracker }
                HStack {
                    ClipButton(edge: .shadows, share: histogram?.crushedShadows ?? 0, model: model)
                    Spacer()
                    ClipButton(edge: .highlights, share: histogram?.highlightClipping ?? 0, model: model)
                }
                .padding(4)
            }
            .frame(height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.06)))

            if showInfo, !info.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(info.enumerated()), id: \.offset) { i, s in
                        if i > 0 { Spacer(minLength: 8) }
                        Text(s)
                    }
                }
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
            } else if showInfo, infoShown, model.source == nil, model.loadingSource {
                // the line kept while the next photo loads, so the panels under it don't move up and back
                Text(" ").font(.system(size: 10.5)).lineLimit(1)
            }
        }
        .onChange(of: model.source.map { _ in !info.isEmpty }) { _, shown in if let shown { infoShown = shown } }
        .task(id: key) { await refresh() }
    }

    @State private var regionWidth: CGFloat = 0
    /// The last photo had camera settings to show (its line stays while the next one loads).
    @State private var infoShown = false

    /// The hovered (or dragged) region lit up, its name and value at the bottom, as in Lightroom.
    @ViewBuilder private var regionOverlay: some View {
        // in HDR the tone regions are the SDR half
        if let r = drag?.region ?? hoverRegion, regionWidth > 0 {
            let v = model.edit.light[keyPath: r.keyPath]
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.07))
                    .frame(width: regionWidth * (r.span.upperBound - r.span.lowerBound))
                    .position(x: regionWidth * (r.span.lowerBound + r.span.upperBound) / 2, y: 45)
                Text("\(r.label)  \(r == .exposure ? String(format: "%+.2f", v) : String(format: "%+.0f", v))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.bottom, 3)
            }
            .allowsHitTesting(false)
        }
    }

    /// Hover names a region, a drag left or right moves its Basic slider (one History step), and
    /// a right-click has Show Info and Show Clipping. AppKit, so it takes the first click.
    private var regionTracker: some View {
        MouseTracker(cursor: hoverRegion == nil ? nil : .resizeLeftRight, threshold: 2,
                     onDrag: { m in
                         guard let d = drag, regionWidth > 0 else { return }
                         var e = model.edit
                         e.light[keyPath: d.region.keyPath] = d.region.value(from: d.start, dragged: m.translation.width / regionWidth)
                         model.edit = e
                     },
                     onEnd: { _ in
                         if drag != nil { model.endChange() }
                         drag = nil
                     },
                     menu: { LRContextMenu.histogram(model) },
                     onPress: { p in
                         guard model.source != nil, model.selectedLayer == nil, regionWidth > 0, p.x < regionWidth else { return }
                         let r = HistogramRegion.at(p.x / regionWidth)
                         drag = (r, model.edit.light[keyPath: r.keyPath])
                         model.beginChange()
                     },
                     onMove: { p in
                         guard drag == nil else { return }
                         hoverRegion = p.flatMap { model.source != nil && model.selectedLayer == nil && regionWidth > 0 && $0.x < regionWidth
                             ? HistogramRegion.at($0.x / regionWidth) : nil }
                     })
    }

    /// Waits for edits to settle, builds the image on the main actor, then counts it off the main thread.
    private func refresh() async {
        guard let src = model.source else {
            histogram = nil; hdrHistogram = nil; shownFor = nil
            return
        }
        // a new photo shouldn't show the last one's histogram while it waits
        if shownFor != ObjectIdentifier(src) { histogram = nil; hdrHistogram = nil }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let img = histogramImage() else { return }
        let h = await HistogramWorker.compute(img)
        guard !Task.isCancelled else { return }
        if model.editsHDR {
            let wide = Pipeline.render(src, model.edit, maxDimension: LibraryModel.proxyEdge, crop: model.mode == .normal, hdr: .hdr), limit = model.edit.hdr.limit
            let hh = await HistogramWorker.compute(wide, limit: limit)
            guard !Task.isCancelled else { return }
            hdrHistogram = hh
        }
        histogram = h
        shownFor = ObjectIdentifier(src)
    }

    /// The preview as `LibraryModel.previewImage()` renders it, without the clipping and mask
    /// overlays (their red and blue would otherwise be counted as clipping).
    private func histogramImage() -> CIImage? {
        guard let src = model.source else { return nil }
        let e = model.showOriginal ? EditSettings() : model.edit
        let cropping = model.mode == .normal || model.showOriginal
        return Pipeline.render(src, e, maxDimension: LibraryModel.proxyEdge, crop: cropping)
    }

    /// "ISO 400", "35 mm", "ƒ/2.8", "1/125 s": whichever the file records.
    static func cameraInfo(_ props: [CFString: Any]?) -> [String] {
        guard let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return [] }
        func num(_ k: CFString) -> Double? {
            let v = (exif[k] as? NSNumber)?.doubleValue ?? (exif[k] as? [NSNumber])?.first?.doubleValue
            return v.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
        func short(_ v: Double) -> String {
            let r = (v * 10).rounded() / 10
            return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
        }
        var out: [String] = []
        if let iso = num(kCGImagePropertyExifISOSpeedRatings) { out.append("ISO \(Int(iso.rounded()))") }
        if let f = num(kCGImagePropertyExifFocalLength) { out.append("\(f >= 10 ? String(Int(f.rounded())) : short(f)) mm") }
        if let n = num(kCGImagePropertyExifFNumber) { out.append("ƒ/\(short(n))") }
        if let t = num(kCGImagePropertyExifExposureTime) {
            if t >= 1 {
                out.append("\(short(t)) s")
            } else {
                // like the camera shows it: 1/3 and faster as fractions, 0.4 … 0.8 s as decimals
                let d = 1 / t
                out.append(d >= 2.9 ? "1/\(Int(d.rounded())) s" : "\(short(t)) s")
            }
        }
        return out
    }
}

/// Counts histograms on a background thread with its own Core Image context.
enum HistogramWorker {
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false,
    ])

    @concurrent static func compute(_ img: CIImage) async -> Histogram {
        Histogram.compute(img, context: context)
    }
    @concurrent static func compute(_ img: CIImage, limit: Double) async -> HDRHistogram {
        HDRHistogram.compute(img, limit: limit, context: context)
    }
}

/// The red, green and blue curves, drawn as overlapping translucent fills that add up to grey
/// where they overlap.
struct HistogramGraph: View {
    let histogram: Histogram?

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            ctx.fill(Path(rect), with: .color(Color(white: 0.085)))
            // quarter lines, like Lightroom's tone regions
            for q in 1...3 {
                let x = (size.width * CGFloat(q) / 4).rounded() + 0.5
                ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                           with: .color(.white.opacity(0.05)), lineWidth: 1)
            }
            guard let h = histogram, h.red.count == Histogram.bins else { return }
            let channels = [h.red, h.green, h.blue].map(Self.smoothed)
            // scale to the tallest bin away from the ends, so a clipping spike doesn't flatten the rest
            let inner = channels.flatMap { $0[2..<(Histogram.bins - 2)] }.max() ?? 0
            let peak = inner > 0 ? inner : (channels.flatMap { $0 }.max() ?? 0)
            guard peak > 0 else { return }
            let top: CGFloat = 6
            // plusLighter adds in linear light: these three sum to the same amount per channel there,
            // so all three together read as a neutral grey; two give Lightroom's yellow, cyan, magenta
            let colors: [Color] = [Color(red: 0.47, green: 0.07, blue: 0.07),
                                   Color(red: 0.07, green: 0.46, blue: 0.09),
                                   Color(red: 0.08, green: 0.14, blue: 0.46)]
            ctx.drawLayer { layer in
                layer.blendMode = .plusLighter
                for (bins, color) in zip(channels, colors) {
                    layer.fill(Self.curve(bins, peak: peak, in: size, top: top), with: .color(color))
                }
            }
        }
    }

    /// A 1-2-1 blur: hides the comb gaps that stretched 8-bit tones leave in single bins.
    static func smoothed(_ a: [Float]) -> [Float] {
        let n = a.count
        return (0..<n).map { i in
            let l = a[max(0, i - 1)], r = a[min(n - 1, i + 1)]
            return i == 0 || i == n - 1 ? a[i] : (l + 2 * a[i] + r) / 4
        }
    }

    static func curve(_ bins: [Float], peak: Float, in size: CGSize, top: CGFloat) -> Path {
        let n = bins.count
        let usable = size.height - top
        func point(_ i: Int) -> CGPoint {
            let x = size.width * CGFloat(i) / CGFloat(n - 1)
            let v = min(1, CGFloat(bins[i] / peak))
            return CGPoint(x: x, y: size.height - v * usable)
        }
        var p = Path()
        p.move(to: CGPoint(x: 0, y: size.height))
        p.addLine(to: point(0))
        for i in 1..<n {
            // midpoint quadratics give a smooth curve through the bins without overshoot
            let a = point(i - 1), b = point(i)
            p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        p.addLine(to: point(n - 1))
        p.addLine(to: CGPoint(x: size.width, y: size.height))
        p.closeSubpath()
        return p
    }
}

/// One of the two clipping triangles: lights up when that end clips, toggles the warning.
private struct ClipButton: View {
    enum Edge { case shadows, highlights }
    let edge: Edge
    let share: Float
    @Bindable var model: LibraryModel

    private var clipping: Bool { share > 0.0001 }
    private var lit: Color { edge == .shadows ? Color(red: 0.25, green: 0.5, blue: 1) : Color(red: 1, green: 0.25, blue: 0.22) }

    var body: some View {
        // Lightroom: hovering a triangle shows that clipping until the pointer leaves
        Button {
            // a click while the hover shows it keeps it on; otherwise it toggles
            if hovered { hovered = false } else { model.showClipping.toggle() }
        } label: {
            Triangle()
                .fill(clipping ? lit : Color(white: 0.42))
                .frame(width: 9, height: 7)
                .frame(width: 17, height: 15)
                .background(RoundedRectangle(cornerRadius: 3).fill(model.showClipping ? Color.white.opacity(0.10) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(model.showClipping ? Color.white.opacity(0.75) : .clear, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { inside in
            if inside, !model.showClipping { hovered = true; model.showClipping = true }
            else if !inside, hovered { hovered = false; model.showClipping = false }
        }
    }

    @State private var hovered = false

    private var helpText: String {
        let what = edge == .shadows ? "Shadow" : "Highlight"
        let pct = share >= 0.001 ? String(format: " (%.1f%% clipped)", share * 100) : clipping ? " (under 0.1% clipped)" : ""
        return "\(what) clipping\(pct). Click to \(model.showClipping ? "hide" : "show") the clipping warning (J)."
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}
