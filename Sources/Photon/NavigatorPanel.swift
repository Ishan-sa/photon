import AppKit
import CoreImage
import PhotonCore
import SwiftUI

/// Lightroom's Navigator zoom and pan, driven from the panel.
extension LibraryModel {
    /// The fourth Navigator button's ratio (picked from its menu; 3:1 until then).
    var navigatorCustom: NavigatorZoom {
        get { UserDefaults.standard.string(forKey: "navigator.custom").flatMap(NavigatorZoom.init) ?? NavigatorZoom.defaultCustom }
        set { UserDefaults.standard.set(newValue.description, forKey: "navigator.custom") }
    }

    /// A Navigator preset: FIT, FILL, 1:1 or a ratio, about the view's centre.
    func applyNavigatorZoom(_ z: NavigatorZoom) {
        if case .ratio = z, z != .ratio(1, 1) { navigatorCustom = z }
        if viewLayout == .grid { goToLoupe() }
        guard let v = z.zoom(image: canvas.full, view: canvas.view, backing: canvas.backing) else { fitOnScreen(); return }
        setZoom(v)
    }

    /// The preset the view is at, for the Navigator's highlight (nil between presets).
    var navigatorZoom: NavigatorZoom? {
        NavigatorZoom.matching(zoom, image: canvas.full, view: canvas.view, backing: canvas.backing, custom: navigatorCustom)
    }

    /// The part of the photo the view shows (0…1 of the image, top-left origin).
    var navigatorVisible: CGRect {
        guard canvas.full.width > 0, canvas.view.width > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let vt = currentViewTransform, w = canvas.view.width, h = canvas.view.height
        return NavigatorFrame.visible(corners: [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)].map(vt.toImage),
                                      image: canvas.full)
    }

    /// A click or drag in the Navigator: that point of the photo goes to the view's centre. At Fit,
    /// it first zooms to the Navigator's last zoom (Lightroom).
    func navigatorCenter(on p: CGPoint) {
        guard canvas.full.width > 0 else { return }
        if viewLayout == .grid { goToLoupe() }
        if zoom == nil, let z = navigatorCustom.zoom(image: canvas.full, view: canvas.view, backing: canvas.backing) { zoom = z }
        let s = (zoom ?? 1) / canvas.backing
        let q = ViewTransform.rotate(CGPoint(x: (min(max(p.x, 0), 1) - 0.5) * canvas.full.width * s,
                                             y: (min(max(p.y, 0), 1) - 0.5) * canvas.full.height * s), viewRotation)
        setPan(CGSize(width: -q.x, height: -q.y))
    }
}

/// Lightroom's Navigator (top of the left panel in Library and Develop): the photo as edited
/// (a hovered preset's look too), the frame of what the view shows, and the zoom presets.
struct NavigatorPanel: View {
    @Bindable var model: LibraryModel
    /// The long edge its picture is rendered at.
    nonisolated static let renderEdge: CGFloat = 360

    /// Reads nothing about the photo itself: the picture and the zoom presets do, so switching
    /// photos updates those and not the panel round them.
    var body: some View {
        PanelSection(title: "Navigator", accessory: AnyView(NavigatorPresets(model: model))) {
            NavigatorPicture(model: model)
        }
    }
}

/// The Navigator's picture: the photo as shown and the frame of what the view shows.
private struct NavigatorPicture: View {
    @Bindable var model: LibraryModel
    @State private var image: CGImage?
    @Environment(\.panelWidth) private var panelWidth

    private struct Key: Equatable { var id: URL?; var settings: EditSettings; var ready: Bool; var depth: Int }

    var body: some View {
        GeometryReader { g in
            let size = fitted(in: g.size)
            let origin = CGPoint(x: (g.size.width - size.width) / 2, y: (g.size.height - size.height) / 2)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.25)
                if let image {
                    Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                        .offset(x: origin.x, y: origin.y)
                    if model.zoom != nil {
                        let r = model.navigatorVisible
                        Rectangle().stroke(Color.white, lineWidth: 1.5)
                            .shadow(color: .black.opacity(0.6), radius: 1)
                            .frame(width: max(4, r.width * size.width), height: max(4, r.height * size.height))
                            .offset(x: origin.x + r.minX * size.width, y: origin.y + r.minY * size.height)
                            .allowsHitTesting(false)
                    }
                } else {
                    Text(model.hasCurrent ? "" : "No photo").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard size.width > 0 else { return }
                model.navigatorCenter(on: CGPoint(x: (v.location.x - origin.x) / size.width, y: (v.location.y - origin.y) / size.height))
            })
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .help("Click or drag to move the view; the frame is what the photo area shows")
        .task(id: Key(id: model.currentID, settings: model.shownSettings, ready: model.source != nil, depth: model.shownSettings.lensBlur.active ? model.depthRevision : 0)) { await render() }
    }

    private var aspect: CGFloat {
        let f = model.canvas.full
        if f.width > 0, f.height > 0 { return f.height / f.width }
        if let image { return CGFloat(image.height) / CGFloat(max(1, image.width)) }
        return 2.0 / 3
    }
    private var height: CGFloat { min(220, max(90, (panelWidth.flatMap { $0 > 0 ? $0 : nil } ?? 240) * aspect)) }

    private func fitted(in box: CGSize) -> CGSize {
        guard box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width, box.height / aspect)
        return CGSize(width: s, height: s * aspect)
    }

    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A small render of the photo as shown (a hovered preset's look included), a moment after it settles.
    private func render() async {
        guard let src = model.source, src.url == model.current?.master else {
            // its thumbnail (as developed) until the photo has loaded
            image = model.currentID.flatMap(model.thumbnail)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            return
        }
        try? await Task.sleep(for: .milliseconds(40))
        if Task.isCancelled { return }
        // the image is described here (the source is the main thread's), drawn off it: a RAW
        // decodes again at this size
        let ci = ImageBox(Pipeline.render(src, model.shownSettings, maxDimension: NavigatorPanel.renderEdge, crop: true))
        let cg = await Task.detached(priority: .userInitiated) { CGImageBox(Self.context.createCGImage(ci.image, from: ci.image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))) }.value
        if Task.isCancelled { return }
        image = cg.image
    }

    private final class ImageBox: @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    private final class CGImageBox: @unchecked Sendable { let image: CGImage?; init(_ i: CGImage?) { image = i } }
}

/// The Navigator's zoom presets in its header.
private struct NavigatorPresets: View {
    @Bindable var model: LibraryModel

    /// FIT  FILL  1:1  3:1 ▾ in the header.
    var body: some View {
        let on = model.navigatorZoom
        let custom = model.navigatorCustom
        return HStack(spacing: 4) {
            ForEach([NavigatorZoom.fit, .fill, .ratio(1, 1)], id: \.description) { z in
                Button(z.description) { model.applyNavigatorZoom(z) }
                    .buttonStyle(.plain).font(.system(size: 9, weight: on == z ? .bold : .regular))
                    .foregroundStyle(on == z ? Color.primary : Color.secondary)
            }
            Menu {
                ForEach(NavigatorZoom.menu, id: \.description) { z in
                    Button((z == custom ? "✓ " : "") + z.description) { model.applyNavigatorZoom(z) }
                }
            } label: {
                Text(custom.description + " ▾").font(.system(size: 9, weight: on == custom ? .bold : .regular))
            } primaryAction: {
                model.applyNavigatorZoom(custom)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).controlSize(.mini).font(.system(size: 9)).fixedSize()
            .foregroundStyle(on == custom ? Color.primary : Color.secondary)
        }
        .fixedSize()
        .help("Zoom: fit, fill, 1:1, or the ratio picked from the menu")
    }
}
