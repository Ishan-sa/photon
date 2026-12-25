import AppKit
import PhotonCore
import SwiftUI

// Owner: smart filters agent. A filter's dialog, as in Photoshop: a zoomable preview square of the
// layer with the filter, the settings, OK / Cancel and a Preview switch for the live preview on
// the canvas. Also the per-filter Blending Options dialog (Mode + Opacity).
//
// The dialog edits the document live inside one gesture: OK records it as one History step
// (named after the filter), Cancel puts the layer back as it was (no step).

/// The panel: a window of its own (the canvas stays visible beside it) that takes key focus.
final class SmartFilterPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor @Observable final class SmartFilterDialogState {
    enum Kind { case settings, blending }
    let kind: Kind
    var filter: SmartFilter
    /// The values the dialog opened with (⌥ Reset puts them back).
    var opening: SmartFilter
    /// The canvas shows the filter while this is on.
    var preview = true
    /// Lens Correction's grid over the preview square (on by default, as in Photoshop).
    var showGrid = true
    /// Preview square: zoom (1 = 100%) and centre (canvas px).
    var zoom: CGFloat = 1
    var center: CGPoint
    var image: CGImage?
    var busy = false
    /// Lens Correction's tabs, tools, grid and lens profiles (LensCorrectionDialog.swift).
    var lens: LensCorrectionUIState?
    /// Lens Flare: the layer on the canvas, which its Flare Center is a place in.
    var flareBox: CGRect?
    /// Displace: why a map couldn't be used.
    var mapMessage: String?

    init(kind: Kind, filter: SmartFilter, center: CGPoint) {
        self.kind = kind; self.filter = filter; self.opening = filter; self.center = center
    }
}

extension SmartFilterDialogState {
    /// Lens Flare's preview: the flare goes where it's clicked, `p` in a square `side` points wide.
    func placeFlare(_ p: CGPoint, side: CGFloat) {
        guard let b = flareBox, b.width > 0, b.height > 0 else { return }
        let k = 2 / zoom
        filter["centerx"] = ((center.x + (p.x - side / 2) * k - b.minX) / b.width * 1000).rounded() / 10
        filter["centery"] = ((center.y + (p.y - side / 2) * k - b.minY) / b.height * 1000).rounded() / 10
    }
}

extension SmartFilter {
    /// Clouds, Fibers, Pointillize and Tiles paint with the toolbox's colours, and each time
    /// another way (the filter's own id is its seed).
    @MainActor mutating func paintsWithToolColors() {
        values["seed"] = nil; values["stark"] = nil
        guard kind.usesColors else { return }
        foreground = DocumentSession.shared.foreground
        background = DocumentSession.shared.background
    }
}

@MainActor final class SmartFilterDialog: NSObject, NSWindowDelegate {
    /// The open dialog (one at a time, like Photoshop's modal filter dialogs).
    private static var open: SmartFilterDialog?
    static var current: SmartFilterDialog? {
        get { MenuConditions.read(); return open }
        set { open = newValue; MenuConditions.changed() }
    }
    static func owns(_ w: NSWindow?) -> Bool { w != nil && w === current?.panel }

    let doc: DocumentModel
    let layerID: UUID
    let index: Int
    let isNew: Bool
    let state: SmartFilterDialogState
    /// The filter goes to the alpha channels: `doc` is only this dialog's.
    private let channel: ChannelFilter?
    private let before: DocLayer
    private let label: String
    private(set) var panel: SmartFilterPanel!
    private var closing = false

    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    // MARK: Opening

    /// Filter ▸ <kind>…: a new filter on the active layer, with its dialog (Find Edges, which has
    /// no settings, applies at once).
    static func open(_ kind: SmartFilterKind, in doc: DocumentModel?, values: [String: Double]? = nil, plugIn: PlugInManifest? = nil) {
        if kind == .liquify { LiquifyWorkspace.open(in: doc); return }
        if kind == .adaptiveWideAngle { WideAngleWorkspace.open(in: doc); return }
        if kind == .neural { NeuralWorkspace.open(in: doc); return }
        if kind == .blurGallery { BlurGalleryWorkspace.begin(.field, doc); return }
        if kind == .perspectiveWarp { PerspectiveWarpWorkspace.begin(doc); return }
        guard let asked = doc, asked.canRunFilter(kind) else { NSSound.beep(); return }
        if kind == .plugIn, let why = PlugInLibrary.refusal(for: asked.document.canvas.colorSpace) { DocumentSession.shared.alert = why; return }
        guard current == nil else { current?.bringForward(); return }
        // an alpha channel: the same dialog on the channel as a picture of its own (Channels/)
        let greys = asked.filtersGreys(kind), channel = greys ? ChannelFilter(asked) : nil
        let doc = channel?.work ?? asked
        guard channel != nil || !greys, let id = doc.activeLayerID else { NSSound.beep(); return }
        // the values used last time for this kind, as Photoshop remembers them
        let last = SmartFilterUI.shared.last.flatMap { $0.plugIn?.identifier == plugIn?.identifier ? $0 : nil }
        var f = plugIn.map { SmartFilter(plugIn: $0, values ?? last?.values ?? [:]) } ?? SmartFilter(kind, values ?? (last?.kind == kind ? last!.values : [:]))
        if values == nil, last?.kind == kind { f.shear = last!.shear }          // Displace asks for its map each time, as in Photoshop
        f.id = UUID()
        f.paintsWithToolColors()
        if kind == .clouds, NSEvent.modifierFlags.contains(.option) { f.values["stark"] = 1 }      // ⌥: starker, as in Photoshop
        guard f.hasDialog else {
            if channel != nil { asked.filterAlphas(f) } else { doc.addSmartFilter(f, to: id) }
            return
        }
        f.channels = doc.partialColors
        if channel != nil { f = DocumentChannels.greyed(f) }
        let i = doc.document.layer(id)?.filters.count ?? 0
        let d = SmartFilterDialog(doc: doc, layer: id, index: i, filter: f, isNew: true, kind: .settings, channel: channel)
        current = d
        d.show()
        channel?.show()
    }

    /// Double-click a filter's name: its dialog with its values.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard current == nil, let l = doc.document.layer(id), l.filters.indices.contains(i) else { NSSound.beep(); return }
        guard l.filters[i].hasDialog || l.filters[i].plugInNotice != nil else { return }
        if l.filters[i].kind == .liquify { LiquifyWorkspace.edit(layer: id, index: i, in: doc); return }   // its own workspace
        if l.filters[i].kind == .adaptiveWideAngle { WideAngleWorkspace.edit(layer: id, index: i, in: doc); return }
        if l.filters[i].kind == .neural { NeuralWorkspace.edit(layer: id, index: i, in: doc); return }
        if l.filters[i].kind == .puppetWarp { PuppetWarpWorkspace.edit(layer: id, index: i, in: doc); return }   // track 3: on the canvas
        if l.filters[i].kind == .perspectiveWarp { PerspectiveWarpWorkspace.edit(layer: id, index: i, in: doc); return }
        if l.filters[i].kind == .blurGallery { BlurGalleryWorkspace.edit(layer: id, index: i, in: doc); return }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        let d = SmartFilterDialog(doc: doc, layer: id, index: i, filter: l.filters[i], isNew: false, kind: .settings)
        current = d
        d.show()
    }

    /// Double-click a filter's blending icon: Blending Options (Mode, Opacity).
    static func blending(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard current == nil, let l = doc.document.layer(id), l.filters.indices.contains(i) else { NSSound.beep(); return }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        let d = SmartFilterDialog(doc: doc, layer: id, index: i, filter: l.filters[i], isNew: false, kind: .blending)
        current = d
        d.show()
    }

    private init(doc: DocumentModel, layer id: UUID, index: Int, filter: SmartFilter, isNew: Bool, kind: SmartFilterDialogState.Kind, channel: ChannelFilter? = nil) {
        self.doc = doc
        self.channel = channel
        self.layerID = id
        self.index = index
        self.isNew = isNew
        self.before = doc.document.layer(id)!
        let b = DocumentRenderer.bounds(of: before, in: doc.document)
            ?? CGRect(x: 0, y: 0, width: doc.document.canvas.width, height: doc.document.canvas.height)
        let canvas = CGRect(x: 0, y: 0, width: doc.document.canvas.width, height: doc.document.canvas.height)
        let vis = b.intersection(canvas).isNull ? canvas : b.intersection(canvas)
        self.state = SmartFilterDialogState(kind: kind, filter: filter, center: CGPoint(x: vis.midX, y: vis.midY))
        // Lens Correction opens on the whole layer (its square is 420 pt = 840 px), as Photoshop's does
        if kind == .settings && filter.kind == .lensCorrection {
            state.zoom = min(1, 840 / max(b.width, b.height, 1))
            state.center = CGPoint(x: b.midX, y: b.midY)
            state.lens = LensCorrectionUIState(context: LensProfileContext.layer(before, in: doc.document, package: doc.package), filter: filter, isNew: isNew)
        }
        // so does Lens Flare: the flare is placed by clicking in it
        if kind == .settings && filter.kind == .lensFlare {
            state.zoom = min(1, 440 / max(b.width, b.height, 1))
            state.center = CGPoint(x: b.midX, y: b.midY)
            state.flareBox = b
        }
        self.label = kind == .blending ? "Edit Filter Blending Options" : isNew ? filter.label : "Edit \(filter.label)"
        super.init()
        doc.beginGesture(label: label)
        let sel = doc.selection
        if isNew { doc.live { DocumentModel.append(filter, to: id, in: &$0, selection: sel) } }
        makePanel()
    }

    private func makePanel() {
        let title = state.kind == .blending ? "Blending Options (\(state.filter.label))" : state.filter.label
        let p = SmartFilterPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        p.title = title
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.level = .floating
        p.appearance = NSAppearance(named: .darkAqua)
        p.delegate = self
        let view = SmartFilterDialogView(state: state, doc: doc, layerID: layerID, index: index,
                                         update: { [weak self] in self?.apply() },
                                         ok: { [weak self] in self?.pressOK() },
                                         cancel: { [weak self] in self?.cancel() },
                                         reset: { [weak self] in self?.reset() })
        let host = NSHostingView(rootView: view)
        p.contentView = host
        p.setContentSize(host.fittingSize)
        panel = p
    }

    /// Lens Correction: the zoom and centre that show the whole layer (⌘0).
    var fittedZoom: CGFloat {
        let b = DocumentRenderer.bounds(of: before, in: doc.document) ?? .zero
        return min(1, 840 / max(b.width, b.height, 1))
    }
    var layerCentre: CGPoint {
        let b = DocumentRenderer.bounds(of: before, in: doc.document) ?? .zero
        return CGPoint(x: b.midX, y: b.midY)
    }

    func show() {
        state.lens?.start(self)
        // beside the document, on its screen (PHOTON_WINDOW_SCREEN: that screen)
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        let screen = AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main
        if let v = (docWindow?.frame).flatMap({ f in screen.map { $0.visibleFrame.intersection(f) } }) ?? screen?.visibleFrame {
            let s = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: v.minX + 90, y: v.maxY - s.height - 120))
        }
        if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        if state.lens != nil { panel.makeFirstResponder(nil) }     // the tool keys, not a field
    }

    func bringForward() { if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) } }

    // MARK: Live edit, OK, Cancel

    /// The dialog's values onto the canvas. Preview off shows the layer as it was before.
    func apply() {
        let id = layerID, i = index, f = state.filter, preview = state.preview, b = before
        let blending = state.kind == .blending
        doc.live { d in
            d.update(id) { l in
                guard l.filters.indices.contains(i) else { return }
                if blending {
                    let src = preview || !b.filters.indices.contains(i) ? f : b.filters[i]
                    l.filters[i].blend = src.blend
                    l.filters[i].opacity = src.opacity
                } else {
                    var g = f
                    g.enabled = preview
                    l.filters[i] = g
                }
            }
        }
        channel?.show()
    }

    /// OK: Displace first asks for its map while it has none, as Photoshop does.
    func pressOK() {
        if state.kind == .settings, state.filter.kind == .displace, state.filter.displaceMap == nil { chooseMap(thenOK: true) } else { commit() }
    }

    func commit() {
        var f = state.filter
        let id = layerID, i = index, b = before, blending = state.kind == .blending
        f.enabled = isNew || !b.filters.indices.contains(i) ? true : b.filters[i].enabled
        if let channel { close(); channel.asked.filterAlphas(f); return }
        doc.live { d in
            d.update(id) { l in
                guard l.filters.indices.contains(i) else { return }
                if blending { l.filters[i].blend = f.blend; l.filters[i].opacity = f.opacity; return }
                l.filters[i] = f
            }
        }
        doc.endGesture(label: label)
        if state.kind == .settings { SmartFilterUI.shared.remember(f, from: doc.package) }
        close()
    }

    /// ⌥ Reset: the settings as the dialog opened, on the canvas too; the dialog stays open.
    func reset() {
        state.filter = state.opening
        state.lens?.reset(to: state.opening)
        apply()
    }

    func cancel() {
        if channel != nil { ChannelPreview.shared.clear(); close(); return }
        let id = layerID, b = before
        doc.live { d in d.update(id) { $0 = b } }
        doc.endGesture(label: label)                 // nothing changed: no History step
        close()
    }

    private func close() {
        guard !closing else { return }
        closing = true
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !closing { closing = true; cancel() }      // the close button is Cancel
        state.lens?.stop()
        panel.contentView = nil
        if Self.current === self { Self.current = nil }
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    // MARK: Harness

    func snapshot(to url: URL) {
        guard let v = panel.contentView?.superview ?? panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

// MARK: - The view

struct SmartFilterDialogView: View {
    @Bindable var state: SmartFilterDialogState
    let doc: DocumentModel
    let layerID: UUID
    let index: Int
    let update: () -> Void
    let ok: () -> Void
    let cancel: () -> Void
    let reset: () -> Void

    static let square: CGFloat = 220

    /// Lens Correction's layout, as in Photoshop: a large preview on the left, the settings on
    /// the right in one-line rows.
    private var wide: Bool { state.filter.kind == .lensCorrection && state.kind == .settings }
    private var side: CGFloat { wide ? LensCorrectionDialogLayout.side : Self.square }

    var body: some View {
        Group {
            if wide, let lens = state.lens {
                LensCorrectionDialogLayout(state: state, ui: lens, update: update, ok: ok, cancel: cancel, reset: reset)
            } else if state.filter.kind == .shadowsHighlights && state.kind == .settings {
                HStack(alignment: .top, spacing: 16) {                                      // Adjust/AdjustMenu.swift
                    ShadowsHighlightsSettings(filter: $state.filter).frame(width: 340)
                    VStack(alignment: .leading, spacing: 8) {
                        Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 90)
                        PSCancelButton(cancel: cancel, reset: reset).frame(width: 90)
                        Toggle("Preview", isOn: $state.preview).toggleStyle(.checkbox).padding(.top, 4)
                            .onChange(of: state.preview) { _, _ in update() }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 16) {
                        previewSquare
                        VStack(spacing: 8) {
                            Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 90)
                            PSCancelButton(cancel: cancel, reset: reset).frame(width: 90)
                            Toggle("Preview", isOn: $state.preview).toggleStyle(.checkbox).padding(.top, 4)
                                .onChange(of: state.preview) { _, _ in update() }
                        }
                        .controlSize(.regular)
                    }
                    Divider()
                    if state.kind == .blending { blendingControls } else { settings }
                }
                .frame(width: 368)
            }
        }
        .padding(16)
        .background(Color(white: 0.2))
        .onChange(of: state.filter) { _, _ in update() }
        .task(id: PreviewKey(filter: state.filter, zoom: state.zoom, center: state.center, revision: doc.revision)) { await renderPreview() }
    }

    // MARK: Preview square

    private struct PreviewKey: Hashable {
        var filter: SmartFilter; var zoom: CGFloat; var center: CGPoint; var revision: Int
        func hash(into h: inout Hasher) { h.combine(filter); h.combine(zoom); h.combine(center.x); h.combine(center.y); h.combine(revision) }
        static func == (a: Self, b: Self) -> Bool { a.filter == b.filter && a.zoom == b.zoom && a.center == b.center && a.revision == b.revision }
    }

    @State private var dragStart: CGPoint?

    private var previewSquare: some View {
        VStack(spacing: 6) {
            ZStack {
                Checkerboard(cell: 6)
                if let img = state.image {
                    Image(decorative: img, scale: 2).resizable().interpolation(state.zoom > 1 ? .none : .medium)
                }
                if wide && state.showGrid { PreviewGrid(step: 24) }
                if let at = flarePoint {
                    Image(systemName: "plus").font(.system(size: 17, weight: .light)).foregroundStyle(.white).shadow(color: .black, radius: 1)
                        .position(at).allowsHitTesting(false)
                }
                if state.busy { ProgressView().controlSize(.small).opacity(0.6) }
            }
            .frame(width: side, height: side)
            .clipped()
            .overlay(Rectangle().stroke(Color(white: 0.1), lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: state.flareBox == nil ? 1 : 0)
                .onChanged { g in
                    if state.flareBox != nil { return state.placeFlare(g.location, side: side) }
                    if dragStart == nil { dragStart = state.center }
                    let k = 2 / state.zoom          // canvas px per point (2 device px per point)
                    state.center = CGPoint(x: dragStart!.x - g.translation.width * k, y: dragStart!.y - g.translation.height * k)
                }
                .onEnded { _ in dragStart = nil })
            .help(state.flareBox == nil ? "Drag to look at another part of the layer" : "Click or drag to place the flare")
            HStack(spacing: 10) {
                Button { zoom(-1) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.borderless)
                Text("\(Int((state.zoom * 100).rounded()))%").font(.caption).monospacedDigit().frame(width: 44)
                Button { zoom(1) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.borderless)
            }
            .foregroundStyle(Color(white: 0.85))
        }
    }

    /// Where the flare is, in the preview square.
    private var flarePoint: CGPoint? {
        guard let b = state.flareBox else { return nil }
        let k = state.zoom / 2
        return CGPoint(x: side / 2 + (b.minX + b.width * state.filter.value("centerx") / 100 - state.center.x) * k,
                       y: side / 2 + (b.minY + b.height * state.filter.value("centery") / 100 - state.center.y) * k)
    }

    static let zooms: [CGFloat] = [0.0625, 0.125, 0.25, 0.5, 1, 2, 4, 8]

    private func zoom(_ step: Int) {
        let i = Self.zooms.firstIndex { $0 >= state.zoom - 1e-6 } ?? 4
        state.zoom = Self.zooms[min(max(i + step, 0), Self.zooms.count - 1)]
    }

    private func renderPreview() async {
        try? await Task.sleep(for: .milliseconds(40))
        guard !Task.isCancelled, let l = doc.document.layer(layerID) else { return }
        var filters = Array(l.filters.prefix(index + 1))
        guard filters.indices.contains(index) else { return }
        var f = state.filter
        if state.kind == .blending { var g = filters[index]; g.blend = f.blend; g.opacity = f.opacity; f = g }
        f.enabled = true
        filters[index] = f
        let d = doc.document, renderer = doc.renderer, id = layerID
        let zoom = state.zoom
        let side = self.side * 2 / zoom                       // canvas px across the square
        let rect = CGRect(x: state.center.x - side / 2, y: state.center.y - side / 2, width: side, height: side)
        state.busy = true
        let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let ci = renderer.filterPreview(id, in: d, filters: filters, scale: zoom, rect: rect) else { return nil }
            let H = CGFloat(d.canvas.height)
            let full = CGRect(x: rect.minX * zoom, y: (H - rect.maxY) * zoom, width: rect.width * zoom, height: rect.height * zoom).integral
            let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: full)
            return renderer.cgImage(ci.composited(over: clear), colorSpace: d.canvas.colorSpace)
        }.value
        guard !Task.isCancelled else { return }
        state.image = img
        state.busy = false
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            let params = state.filter.params
            if state.filter.kind == .plugIn { PlugInFilterNotice(state: state) }                // PlugIns/PlugInUI.swift
            if state.filter.kind == .custom { CustomFilterTable(state: state) }                // ShapeFilterViews.swift
            if state.filter.kind == .shear { ShearBox(state: state) }
            if state.filter.kind == .displace { DisplaceMapRow(state: state) }
            ForEach(Array(params.enumerated()), id: \.element.key) { i, p in
                if !p.section.isEmpty && (i == 0 || params[i - 1].section != p.section) {
                    Text(p.section).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(white: 0.75))
                        .padding(.top, i == 0 ? 0 : 4)
                }
                SmartFilterParamRow(param: p, value: Binding(get: { state.filter.value(p.key) }, set: { state.filter[p.key] = $0 }), compact: wide)
                    .disabled(state.filter.plugInNotice != nil || state.filter.kind == .extrude && p.key == "solid" && state.filter.value("type") > 0.5)      // pyramids have no front
            }
            if state.filter.kind == .fibers {
                Button("Randomize") { state.filter.seed = Int.random(in: 0...65535) }.controlSize(.small)
            }
            if state.filter.hasOldLook {
                HStack(alignment: .firstTextBaseline) {
                    Text("Keeps the look it was saved with: earlier versions of Photon measured this filter wrongly.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Update") { state.filter.version = SmartFilter.currentVersion }.controlSize(.small)
                }
            }
        }
    }

    private var blendingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mode:").frame(width: 70, alignment: .leading)
                Picker("", selection: $state.filter.blend) {
                    BlendModePickerItems()
                }
                .labelsHidden()
                .frame(width: 160)
            }
            SmartFilterParamRow(param: SmartFilterParam("opacity", "Opacity", 0, 100, 100, unit: "%"),
                                value: Binding(get: { state.filter.opacity * 100 }, set: { state.filter.opacity = min(max($0 / 100, 0), 1) }))
        }
    }
}

/// One setting: a number with its unit and a slider (wide pixel ranges use a curved slider so
/// small radii stay easy to set), a pop-up for choices, or a checkbox.
struct SmartFilterParamRow: View {
    let param: SmartFilterParam
    @Binding var value: Double
    /// One line: label, slider, number (Lens Correction's long list).
    var compact = false

    var body: some View {
        if compact && param.choices.isEmpty && !param.isToggle {
            HStack(spacing: 8) {
                Text(param.label + ":").frame(width: 168, alignment: .leading)
                Slider(value: Binding(get: { t(value) }, set: { value = param.clamp(v($0)) }), in: 0...1)
                    .controlSize(.small)
                    .resetsOnDoubleClick { value = param.defaultValue }
                TextField("", value: Binding(get: { value }, set: { value = param.clamp($0) }), format: .number.precision(.fractionLength(0...param.decimals)))
                    .textFieldStyle(.roundedBorder).frame(width: 62).multilineTextAlignment(.trailing)
                Text(param.unit).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
            }
        } else if param.isToggle {
            Toggle(param.label, isOn: Binding(get: { value >= 0.5 }, set: { value = $0 ? 1 : 0 })).toggleStyle(.checkbox)
        } else if !param.choices.isEmpty {
            HStack {
                Text(param.label + ":").frame(width: 120, alignment: .leading)
                Picker("", selection: Binding(get: { Int(value) }, set: { value = Double($0) })) {
                    ForEach(Array(param.choices.enumerated()), id: \.offset) { i, c in Text(c).tag(i) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(param.label + ":").frame(width: 120, alignment: .leading)
                    TextField("", value: Binding(get: { value }, set: { value = param.clamp($0) }), format: .number.precision(.fractionLength(0...param.decimals)))
                        .textFieldStyle(.roundedBorder).frame(width: 70).multilineTextAlignment(.trailing)
                    Text(param.unit).foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { t(value) }, set: { value = param.clamp(v($0)) }), in: 0...1)
                    .controlSize(.small)
                    .resetsOnDoubleClick { value = param.defaultValue }
            }
        }
    }

    /// Curved for ranges that span three decades or more.
    private var curved: Bool { param.isPixels && param.min >= 0 && param.max >= 400 }
    private func t(_ v: Double) -> Double {
        let x = (v - param.min) / (param.max - param.min)
        return curved ? pow(max(x, 0), 1.0 / 3) : x
    }
    private func v(_ t: Double) -> Double {
        let x = curved ? t * t * t : t
        let raw = param.min + x * (param.max - param.min)
        let k = pow(10, Double(param.decimals))
        return (raw * k).rounded() / k
    }
}

/// Lens Correction's alignment grid: thin lines every `step` points, to line up verticals and the
/// horizon against.
struct PreviewGrid: View {
    let step: CGFloat
    /// Where the lines start (Lens Correction's Move Grid tool) and their colour.
    var offset: CGSize = .zero
    var color = Color(white: 0.5)

    private struct Lines: Shape {
        let step: CGFloat
        let offset: CGSize
        func path(in r: CGRect) -> Path {
            var p = Path()
            var x = offset.width.truncatingRemainder(dividingBy: step)
            if x <= 0 { x += step }
            while x < r.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: r.height)); x += step }
            var y = offset.height.truncatingRemainder(dividingBy: step)
            if y <= 0 { y += step }
            while y < r.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y)); y += step }
            return p
        }
    }

    var body: some View {
        Lines(step: max(step, 2), offset: offset).stroke(color.opacity(0.9), lineWidth: 0.75).allowsHitTesting(false)
    }
}
