import AppKit
import PhotonCore
import SwiftUI

/// How a pane shows its photo.
enum PaneLook: Equatable {
    case edited
    /// Lightroom's "before": the photo with default settings.
    case before
    /// One photo, before on the leading side of a divider and after on the other.
    case split(fraction: CGFloat, leftRight: Bool)
}

/// Lightroom's Before state for a photo: default settings, but keeping the photo's turns,
/// Transform and crop so Before and After line up pixel for pixel under one view transform.
func beforeSettings(_ e: EditSettings, custom: EditSettings? = nil) -> EditSettings {
    var b = custom ?? EditSettings()
    b.quarterTurns = e.quarterTurns
    b.transform = e.transform
    b.crop = e.crop
    return b
}

/// What a pane has to draw right now.
struct PaneRender {
    enum State { case ready, loading, failed, empty }
    var frame = PaneFrame()
    var geometry = CanvasGeometry()
    var state: State = .empty
}

/// One photo in a comparison layout, drawn with Metal and rendered with that photo's own settings.
struct PhotoPane: View {
    @Bindable var model: LibraryModel
    var cache: PaneSourceCache
    let id: URL?
    var look: PaneLook = .edited
    /// Follows (and drives) the shared zoom and pan; off = always fit, no view gestures.
    var syncsView = true
    /// This pane's geometry is what keyboard zooms (F, ⌘+) work against.
    var drivesCanvas = false
    var fitPadding: CGFloat = ViewTransform.padding
    var onClick: (() -> Void)?

    @State private var panStart: CGSize?

    static var backing: CGFloat {
        NSApp.keyWindow?.backingScaleFactor ?? NSApp.mainWindow?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    var body: some View {
        GeometryReader { geo in
            let r = render(size: geo.size)
            let content = ZStack {
                PaneMetalView(frame: r.frame,
                              onScroll: syncsView ? { e, p in scroll(e, at: p, r.geometry) } : nil,
                              onMagnify: syncsView ? { e, p in withCanvas(r.geometry) { model.zoom(by: 1 + e.magnification, anchor: p) } } : nil)
                placeholder(r.state, size: geo.size)
            }
            .contentShape(Rectangle())
            .onChange(of: r.geometry, initial: true) { _, g in if drivesCanvas, g.full.width > 0 { model.canvas = g } }
            if syncsView {
                content
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { v in pan(v.translation, r.geometry) }
                        .onEnded { _ in panStart = nil })
                    .simultaneousGesture(TapGesture(count: 2).onEnded { withCanvas(r.geometry) { model.toggleFit() } })
            } else {
                content.onTapGesture { onClick?() }
            }
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.1))
    }

    // MARK: Rendering

    private func render(size: CGSize) -> PaneRender {
        guard let id, let item = model.items.first(where: { $0.id == id }) else { return PaneRender() }
        let isCurrent = id == model.currentID
        let src: SourceImage?
        if isCurrent, let s = model.source, s.url == item.master {
            src = s
        } else if isCurrent {
            src = cache.sources[item.master]          // while the model loads its own copy
        } else {
            src = cache.source(for: item)
        }
        guard let src else { return PaneRender(state: cache.isFailed(item) ? .failed : .loading) }

        let e = model.settings(for: id)
        let shown = isCurrent && model.showOriginal ? beforeSettings(e, custom: model.customBefore(id)) : e
        let backing = Self.backing
        let edge: CGFloat? = syncsView && (model.zoom ?? 0) * max(src.size.width, src.size.height) > LibraryModel.proxyEdge
            ? nil : LibraryModel.proxyEdge
        func draw(_ s: EditSettings) -> CIImage {
            var img = Pipeline.render(src, s, maxDimension: edge, crop: true)
            if let proof = model.softProof { img = SoftProof.apply(img, proof) }
            if model.showClipping { img = ClippingOverlay.apply(img) }
            return img
        }
        let full = e.crop.isFull ? e.workingSize(src.size) : Pipeline.outputSize(src, e)
        let vt: ViewTransform
        if syncsView {
            vt = model.viewTransform(full: full, view: size, backing: backing)
        } else {
            let s = max(0.0001, min((size.width - 2 * fitPadding) / max(1, full.width), (size.height - 2 * fitPadding) / max(1, full.height)))
            vt = ViewTransform(center: CGPoint(x: size.width / 2, y: size.height / 2), scale: s, rotation: 0, size: full)
        }
        var frame = PaneFrame(fullSize: full, transform: vt)
        switch look {
        case .edited:
            frame.image = draw(shown)
        case .before:
            frame.image = draw(beforeSettings(e, custom: model.customBefore(id)))
        case .split(let fraction, let leftRight):
            frame.image = draw(shown)
            frame.split = PaneSplit(before: draw(beforeSettings(e, custom: model.customBefore(id))), fraction: fraction, leftRight: leftRight)
        }
        return PaneRender(frame: frame, geometry: CanvasGeometry(full: full, view: size, backing: backing), state: .ready)
    }

    @ViewBuilder private func placeholder(_ state: PaneRender.State, size: CGSize) -> some View {
        switch state {
        case .ready, .empty:
            EmptyView()
        case .loading:
            ZStack {
                if let id, let thumb = model.thumbnails[id] {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                        .padding(fitPadding).opacity(0.55)
                }
                ProgressView().controlSize(size.width < 260 ? .small : .regular)
            }
            .allowsHitTesting(false)
        case .failed:
            VStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.title2)
                Text("Can't read this photo").font(.callout)
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: View gestures (shared zoom and pan)

    /// Runs a view change against this pane's geometry, then hands the canvas back to the pane
    /// that keyboard zooms follow.
    private func withCanvas(_ g: CanvasGeometry, _ body: () -> Void) {
        guard g.full.width > 0 else { return }
        let keep = model.canvas
        model.canvas = g
        body()
        if !drivesCanvas, keep.full.width > 0 { model.canvas = keep }
    }

    private func pan(_ translation: CGSize, _ g: CanvasGeometry) {
        withCanvas(g) {
            if panStart == nil {
                let vt = model.viewTransform(full: g.full, view: g.view, backing: g.backing)
                panStart = CGSize(width: vt.center.x - g.view.width / 2, height: vt.center.y - g.view.height / 2)
            }
            guard let s = panStart else { return }
            model.setPan(CGSize(width: s.width + translation.width, height: s.height + translation.height))
        }
    }

    /// Scroll pans; ⌥/⌘-scroll zooms (like the Loupe).
    private func scroll(_ e: NSEvent, at p: CGPoint, _ g: CanvasGeometry) {
        withCanvas(g) {
            let precise = e.hasPreciseScrollingDeltas
            if !e.modifierFlags.intersection([.option, .command]).isEmpty {
                let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
                model.zoom(by: exp(d * (precise ? 0.01 : 0.1)), anchor: p)
            } else {
                let k: CGFloat = precise ? 1 : 12
                model.panBy(e.scrollingDeltaX * k, e.scrollingDeltaY * k)
            }
        }
    }
}
