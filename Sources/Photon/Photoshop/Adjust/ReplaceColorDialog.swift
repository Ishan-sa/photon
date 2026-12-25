import AppKit
import PhotonCore
import SwiftUI

/// Image ▸ Adjustments ▸ Replace Color…, laid out as Photoshop's: the eyedroppers, Localized Color
/// Clusters, the sampled Color, Fuzziness, the Selection / Image view (click it to sample), and
/// Replacement's Hue, Saturation and Lightness with the Result colour. Preview shows it on the
/// canvas; OK works on the full-size pixels as one History step.
@MainActor @Observable final class ReplaceColorModel {
    enum Dropper: String { case pick, add, subtract }

    let doc: DocumentModel
    let layerID: UUID
    let rasterize: Bool
    var settings: ReplaceColor { didSet { if settings != oldValue { refresh() } } }
    var dropper: Dropper = .pick
    var showImage = false
    var preview = true { didSet { refresh() } }
    private(set) var picture: CGImage?
    private(set) var mask: CGImage?
    private(set) var size = CGSize(width: 320, height: 214)

    @ObservationIgnored private var small: PixelAdjust.Pixels?
    @ObservationIgnored private var view: PixelAdjust.Pixels?
    @ObservationIgnored private var selection: [Float]?
    @ObservationIgnored private var start: PhotonDocument
    @ObservationIgnored private var generation = 0
    @ObservationIgnored let opening: ReplaceColor

    /// Kept between uses, as Photoshop keeps the dialog's.
    static var last = ReplaceColor()

    init(doc: DocumentModel, layer: UUID, rasterize: Bool) {
        self.doc = doc; layerID = layer; self.rasterize = rasterize
        start = doc.document
        var s = ReplaceColor(); s.fuzziness = Self.last.fuzziness; s.localized = Self.last.localized; s.range = Self.last.range
        s.samples = [DocumentSession.shared.foreground]
        settings = s; opening = s
    }

    var canvasPixels: PixelAdjust.Pixels? { small }
    var space: DocColorSpace { start.canvas.colorSpace }
    var color: RGB { settings.samples.last ?? .black }
    var result: RGB { settings.replaced(color, space: space) }

    func load() async {
        let d = start, r = doc.renderer, id = layerID, sel = doc.selection
        guard let l = d.layer(id) else { return }
        let (a, b, s) = await Task.detached(priority: .userInitiated) {
            let canvas = PixelAdjust.read(l, in: d, renderer: r, maxEdge: 1600)
            let v = PixelAdjust.read(l, in: d, renderer: r, maxEdge: 320)
            return (canvas, v, PixelAdjust.selection(sel, over: canvas, in: d, package: r.package))
        }.value
        small = a; view = b; selection = s
        size = CGSize(width: b.width, height: b.height)
        picture = PixelAdjustPreview.cgImage(b, canvas: d.canvas)
        refresh()
    }

    /// Eyedropper on the dialog's picture (`p` in its pixels). ⇧ adds, ⌥ subtracts.
    func sample(at p: CGPoint) {
        guard let v = view else { return }
        let x = min(max(Int(p.x), 0), v.width - 1), y = min(max(Int(p.y), 0), v.height - 1)
        let mods = NSEvent.modifierFlags
        take(v.sample(x, y), at: CurvePoint((Double(x) + 0.5) / Double(v.width), (Double(y) + 0.5) / Double(v.height)),
             mods.contains(.option) ? .subtract : mods.contains(.shift) ? .add : dropper)
    }

    func take(_ c: RGB, at p: CurvePoint, _ how: Dropper) {
        var s = settings
        switch how {
        case .pick: s.samples = [c]; s.points = [p]; s.subtract = []
        case .add: s.samples.append(c); s.points.append(p); s.subtract.removeAll { $0 == c }
        case .subtract: s.subtract.append(c)
        }
        settings = s
    }

    /// The mask view now, and the canvas a moment later.
    func refresh() {
        guard let v = view, let a = small else { return }
        mask = PixelAdjustPreview.grey(settings.selection(v), v.width, v.height)
        generation += 1
        let gen = generation, s = settings, sel = selection, d = start, r = doc.renderer, id = layerID, on = preview
        Task {
            try? await Task.sleep(for: .milliseconds(25))
            guard gen == generation else { return }
            guard on, s.hue != 0 || s.saturation != 0 || s.lightness != 0 else { show(nil); return }
            let layer = await Task.detached(priority: .userInitiated) { PixelAdjustPreview.layer(.replaceColor(s), a, selection: sel, layer: id, in: d, renderer: r) }.value
            guard gen == generation else { return }
            show(layer)
        }
    }

    private func show(_ l: DocLayer?) {
        let d = start, id = layerID
        doc.live { x in x = d; if let l { x.update(id) { $0 = l } } }
    }

    func finish(_ ok: Bool) {
        generation += 1
        show(nil)
        doc.endGesture()                                      // back as it was: no History step
        guard ok else { return }
        Self.last = settings
        PixelAdjustCommands.run(.replaceColor(settings), doc, rasterize: rasterize)
    }
}

extension ReplaceColorModel {
    /// Eyedropper on the canvas (canvas px).
    func sample(canvas p: CGPoint, _ mods: NSEvent.ModifierFlags) {
        guard let a = canvasPixels else { return }
        let x = Int((p.x - a.frame.minX) * a.scale), y = Int((p.y - a.frame.minY) * a.scale)
        guard x >= 0, y >= 0, x < a.width, y < a.height else { return }
        take(a.sample(x, y), at: CurvePoint((Double(x) + 0.5) / Double(a.width), (Double(y) + 0.5) / Double(a.height)),
             mods.contains(.option) ? .subtract : mods.contains(.shift) ? .add : dropper)
    }
}

/// While Replace Color is open its eyedroppers work on the canvas too.
final class ReplaceColorToolHandler: CanvasToolHandler {
    static let shared = ReplaceColorToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { ReplaceColorDialog.current?.sample(canvas: e.point, e.modifiers) }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor { c.standard(.eyedropper) }
}

/// Shared by the pixel dialogs: small previews of a command.
enum PixelAdjustPreview {
    static func cgImage(_ p: PixelAdjust.Pixels, canvas: DocCanvas) -> CGImage? { DocumentPixels.cgImage(PixelAdjust.image(p), DocPixelFormat(space: canvas.colorSpace, bits: 8)) }

    static func grey(_ v: [Float], _ w: Int, _ h: Int) -> CGImage? {
        SelectionBitmap(width: w, height: h, pixels: v.map { UInt8(min(max($0, 0), 1) * 255 + 0.5) }).cgImage
    }

    /// The layer showing `op` on its reduced pixels, scaled back up to the canvas.
    static func layer(_ op: PixelAdjust.Operation, _ p: PixelAdjust.Pixels, selection: [Float]?, layer id: UUID, in d: PhotonDocument, renderer: DocumentRenderer) -> DocLayer? {
        guard let l = d.layer(id) else { return nil }
        let out = PixelAdjust.preview(op, p, selection: selection, in: d)
        let f = d.canvas.pixelFormat
        guard let cg = DocumentPixels.cgImage(PixelAdjust.image(out), f), let asset = try? renderer.package.addAsset(image: cg, format: f) else { return nil }
        let k = 1 / Double(p.scale)
        var c = PaintContent(width: p.width, height: p.height, transform: LayerTransform(x: Double(p.frame.midX), y: Double(p.frame.midY), scaleX: k, scaleY: k), bitmapAssetID: asset)
        c.transform.scaleX = Double(p.frame.width) / Double(p.width); c.transform.scaleY = Double(p.frame.height) / Double(p.height)
        return try? DocumentPixelMove.replacingContent(l, with: .paint(c), in: d, package: renderer.package)
    }
}

@MainActor enum ReplaceColorDialog {
    private(set) static var current: ReplaceColorModel?

    static func present(_ doc: DocumentModel, rasterize: Bool) {
        guard let id = doc.activeLayerID else { return }
        let m = ReplaceColorModel(doc: doc, layer: id, rasterize: rasterize)
        doc.beginGesture(label: "Replace Color")
        let shown = AdjustPanel.present("Replace Color", cancel: { finish(false) }) { ReplaceColorView(model: m, finish: { finish($0) }) }
        guard shown else { doc.endGesture(); return }
        current = m
        Task { await m.load() }
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        m.finish(ok)
    }
}

struct ReplaceColorView: View {
    @Bindable var model: ReplaceColorModel
    let finish: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox("Selection") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            dropper(.pick, "eyedropper", "Eyedropper: pick the colour to replace")
                            dropper(.add, "plus.circle", "Add to Sample (⇧)")
                            dropper(.subtract, "minus.circle", "Subtract from Sample (⌥)")
                            Toggle("Localized Color Clusters", isOn: $model.settings.localized).toggleStyle(.checkbox).padding(.leading, 6)
                            Spacer()
                            Text("Color:"); swatch(model.color)
                        }
                        AdjustRow(title: "Fuzziness", value: $model.settings.fuzziness, range: 0...200, reset: 40)
                        AdjustRow(title: "Range", value: $model.settings.range, range: 1...100, unit: "%", reset: 100).disabled(!model.settings.localized)
                        picture
                        Picker("", selection: $model.showImage) { Text("Selection").tag(false); Text("Image").tag(true) }
                            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden().frame(maxWidth: .infinity)
                    }
                    .padding(6)
                }
                GroupBox("Replacement") {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(spacing: 6) {
                            AdjustRow(title: "Hue", value: $model.settings.hue, range: -180...180)
                            AdjustRow(title: "Saturation", value: $model.settings.saturation, range: -100...100)
                            AdjustRow(title: "Lightness", value: $model.settings.lightness, range: -100...100)
                        }
                        VStack(spacing: 4) { swatch(model.result, 44); Text("Result").font(.caption) }
                    }
                    .padding(6)
                }
            }
            .frame(width: 380)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false) }, reset: { model.settings = model.opening }).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
    }

    private var picture: some View {
        let fit = min(320 / max(model.size.width, 1), 220 / max(model.size.height, 1))
        return ZStack {
            Rectangle().fill(.black)
            if let img = model.showImage ? model.picture : model.mask { Image(decorative: img, scale: 1).resizable().interpolation(.medium) } else { ProgressView().controlSize(.small) }
        }
        .frame(width: model.size.width * fit, height: model.size.height * fit)
        .overlay(Rectangle().stroke(Color.white.opacity(0.15), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { p in model.sample(at: CGPoint(x: p.x / fit, y: p.y / fit)) }
        .frame(maxWidth: .infinity)
        .help("Click to sample a colour")
    }

    private func dropper(_ d: ReplaceColorModel.Dropper, _ symbol: String, _ help: String) -> some View {
        Button { model.dropper = d } label: {
            Image(systemName: symbol).frame(width: 24, height: 20)
                .background(model.dropper == d ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain).help(help)
    }

    private func swatch(_ c: RGB, _ side: CGFloat = 24) -> some View {
        Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b)).frame(width: side, height: side)
            .overlay(Rectangle().stroke(Color.white.opacity(0.4), lineWidth: 1))
    }
}

// MARK: - The panel

/// A dialog window of its own beside the document, so the canvas stays in view and shows the
/// preview (Photoshop's adjustment dialogs). One at a time.
@MainActor final class AdjustPanel: NSObject, NSWindowDelegate {
    private static var current: AdjustPanel? { didSet { MenuConditions.changed() } }
    static var isOpen: Bool { MenuConditions.read(); return current != nil }
    static func owns(_ w: NSWindow?) -> Bool { w != nil && w === current?.panel }

    private let panel: SmartFilterPanel
    private let cancel: () -> Void
    private var closing = false
    private static var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    private init(_ title: String, cancel: @escaping () -> Void, view: some View) {
        panel = SmartFilterPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.cancel = cancel
        super.init()
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        let host = NSHostingView(rootView: AnyView(view.padding(16).background(Color(white: 0.2))))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    @discardableResult
    static func present<V: View>(_ title: String, cancel: @escaping () -> Void, @ViewBuilder _ view: () -> V) -> Bool {
        guard current == nil, SmartFilterDialog.current == nil else { NSSound.beep(); return false }
        let p = AdjustPanel(title, cancel: cancel, view: view())
        current = p
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        let screen = AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main
        if let v = (docWindow?.frame).flatMap({ f in screen.map { $0.visibleFrame.intersection(f) } }) ?? screen?.visibleFrame {
            let s = p.panel.frame.size
            p.panel.setFrameOrigin(NSPoint(x: v.minX + 90, y: v.maxY - s.height - 110))
        }
        if quiet { p.panel.orderFrontRegardless() } else { p.panel.makeKeyAndOrderFront(nil) }
        return true
    }

    /// The window goes; the owner has already finished.
    static func close() {
        guard let p = current else { return }
        current = nil
        p.closing = true
        p.panel.close()
        p.panel.contentView = nil
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        cancel()                                              // the close button is Cancel
    }

    /// The window as it looks (the harness).
    static func snapshot(to url: URL) {
        guard let p = current, let v = p.panel.contentView?.superview ?? p.panel.contentView else { return }
        p.panel.setContentSize(p.panel.contentView?.fittingSize ?? p.panel.frame.size)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
