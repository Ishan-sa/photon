import AppKit
import PhotonCore
import SwiftUI

// MARK: - Document tabs

/// Photoshop's document tabs: title @ zoom, a dot for unsaved changes, close ×. ⌃Tab cycles.
struct PSTabBar: View {
    @Bindable var session: DocumentSession
    let pane: DocPanes.Pane
    /// The floating window it's in; nil in the main one (Arrange/).
    let group: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                ForEach(pane.tabs.compactMap(session.view)) { v in
                    PSTab(view: v, doc: v.doc, front: v.id == pane.front, active: v === session.activeView, session: session)
                        .background { GeometryReader { g in Color.clear.preference(key: DocTabFrames.self, value: [v.id: g.frame(in: .named(DocPanesView.space))]) } }
                        .opacity(session.tabDrag?.view == v.id ? 0.5 : 1)
                        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .named(DocPanesView.space))
                            .onChanged { g in session.tabDrag = DocTabDrag(view: v.id, over: DocPaneAnchor.target(of: v.id, in: pane.id, g, group).pane) }
                            .onEnded { g in
                                session.tabDrag = nil
                                switch DocPaneAnchor.target(of: v.id, in: pane.id, g, group) {
                                case .bar:                                    // along its own: in front of the tab it's let go on the left half of
                                    session.windows.move(v.id, to: pane.id, before: pane.tabs.first { t in t != v.id && (tabs[t]?.midX ?? 0) > g.location.x })
                                    session.activate(v)
                                case .pane(let to): session.windows.move(v.id, to: to); session.activate(v)
                                case .out(let p): session.float(v, at: p)
                                case .none: break
                                }
                            })
                        .allowsWindowActivationEvents(SuiteSpot.on)
                }
            }
        }
        .frame(height: PSLook.tabHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PSLook.deep)
        .onPreferenceChange(DocTabFrames.self) { v in MainActor.assumeIsolated { tabs = v } }
    }
    @State private var tabs: [UUID: CGRect] = [:]
}

private struct DocTabFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

private struct PSTab: View {
    let view: DocView
    @Bindable var doc: DocumentModel
    /// The one its pane shows, and the one in hand.
    let front: Bool, active: Bool
    @Bindable var session: DocumentSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button { session.close(view) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(hovering ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .opacity(hovering || active ? 1 : 0.35)
            .help("Close" + psKeyHint("file.close"))
            Text(session.title(view)).font(.system(size: 11, weight: active ? .medium : .regular)).lineLimit(1)
            Text("@ \(view.zoomLabel)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            if let l = doc.activeLayer {
                Text("(\(l.name), \(doc.document.canvas.modeLabel))").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            if doc.isDirty {
                Circle().fill(Color.primary.opacity(0.75)).frame(width: 6, height: 6).help("Unsaved changes")
            }
        }
        .padding(.leading, 8).padding(.trailing, 12)
        .frame(height: PSLook.tabHeight)
        .frame(maxWidth: 380)
        .background(front ? PSLook.tabActive : hovering ? Color(white: 0.11) : Color(white: 0.09))
        .overlay(alignment: .top) { if active { Rectangle().fill(PSLook.accent).frame(height: 2) } }
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .contentShape(Rectangle())
        .suiteSpot("Tab \(session.title(view))")
        .onTapGesture { session.activate(view) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close") { session.close(view) }
            Button("Close Others") { session.closeOthers(view) }
            Button("Move to New Window") { session.float(view) }
            Divider()
            Button("Save") { session.save(doc) }
            Button("Save As…") { session.saveAs(doc) }
            if let url = doc.fileURL { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        }
        .help(doc.fileURL?.path ?? "Not saved yet")
    }
}

// MARK: - Options bar

/// The tool's options across the top, like Photoshop's options bar. A switch per tool; features
/// can also register their own options with `PSOptionsBar.register`.
struct PSOptionsBar: View {
    @Bindable var session: DocumentSession

    /// Options views registered by features (take precedence over the built-in switch).
    @MainActor static var registered: [PSTool: @MainActor (DocumentSession, DocumentModel?) -> AnyView] = [:]
    @MainActor static func register(_ tool: PSTool, _ view: @escaping @MainActor (DocumentSession, DocumentModel?) -> AnyView) {
        registered[tool] = view
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar
            bar.fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: PSLook.barHeight)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(PSLook.bar)
    }

    private var bar: some View {
        let t = session.tool
        let doc = session.active
        return HStack(spacing: 12) {
            ToolPresetButton(session: session)
            divider
            if let doc, doc.transformState.isActive {
                TransformOptionsView(doc: doc)
            } else if let doc, PuppetWarpWorkspace.isActive(doc) {                // track 3: Edit ▸ Puppet Warp
                PuppetWarpOptionsView(doc: doc)
            } else if let doc, PerspectiveWarpWorkspace.isActive(doc) {           // Edit ▸ Perspective Warp
                PerspectiveWarpOptionsView(doc: doc)
            } else if let doc, BlurGalleryWorkspace.isActive(doc) {               // Filter ▸ Blur Gallery
                BlurGalleryOptionsView(doc: doc)
            } else if let custom = Self.registered[t] {
                custom(session, doc)
            } else {
                options(t, doc)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .font(.system(size: 11))
        .disabled(doc == nil)
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    @ViewBuilder private func options(_ t: PSTool, _ doc: DocumentModel?) -> some View {
        switch t {
        case .move:
            MoveOptionsView(session: session)
            divider
            PSBarButton(title: "Free Transform", symbol: "skew", help: psKeys("edit.freeTransform") ?? "Free Transform") { doc?.beginFreeTransform() }
        case .brush, .pencil, .eraser:
            brushControls(flow: true)
            if let l = doc?.activeLayer {
                hint(l.mask == nil ? "Paints “\(l.name)”'s mask (adds one)" : "Painting “\(l.name)”'s mask")
            }
        case .spotHealing, .remove:
            brushControls(flow: false, hardness: t == .spotHealing)
            if t == .remove, let doc {
                TextField("Prompt (optional)", text: Binding(get: { doc.retouchState.removePrompt }, set: { doc.retouchState.removePrompt = $0 }))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 200)
                    .help("What to fill with, for engines that take a prompt")
            }
            hint("Sample: All Layers")
        case .healing, .cloneStamp:
            brushControls(flow: false)
            if doc != nil {
                Toggle("Aligned", isOn: Binding(get: { CloneSources.shared.aligned }, set: { CloneSources.shared.aligned = $0 }))
                    .toggleStyle(.checkbox).controlSize(.small)
                    .help("Keep the same source offset for every stroke")
                Button { WorkspaceController.shared.toggle(PanelID.cloneSource) } label: { Image(systemName: "seal") }
                    .buttonStyle(.borderless).help("Toggle the Clone Source panel")
                hint(CloneSources.shared.slot.point == nil ? "⌥-click where to copy from" : "Source set. ⌥-click to change")
            }
            hint("Sample: All Layers")
        case .gradient, .paintBucket:
            if let doc {
                Picker("", selection: Binding(get: { doc.maskToolState.gradientStyle }, set: { doc.maskToolState.gradientStyle = $0 })) {
                    ForEach(MaskGradientStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Gradient style (⌥ while dragging for radial)")
            }
            hint("Drag on the canvas to fade the active layer's mask. ⇧ keeps it straight.")
        case .crop:
            if let doc { CropOptionsView(doc: doc) }
        case .perspectiveCrop:
            if let doc { PerspectiveCropOptionsView(doc: doc) }
        case .ruler:
            if let doc { RulerOptionsView(doc: doc) }
        case .frame:
            if let doc { FrameOptionsView(doc: doc) }
        case .note:
            if let doc { NoteOptionsView(doc: doc) }
        case .count:
            if let doc { CountOptionsView(doc: doc) }
        case .eyedropper:
            Text("Sample:").foregroundStyle(.secondary)
            Text("Point · All Layers")
            divider
            Rectangle().fill(Color(.sRGB, red: session.foreground.r, green: session.foreground.g, blue: session.foreground.b))
                .frame(width: 16, height: 16).overlay(Rectangle().stroke(Color.white.opacity(0.5), lineWidth: 1))
            Text(hex(session.foreground)).font(.system(size: 11).monospaced()).foregroundStyle(.secondary)
        case .objectSelection:
            hint("Drag a box around an object: it becomes the active layer's mask.")
        case .hand, .zoom, .rotateView:
            if let doc {
                Text(doc.zoomLabel).monospacedDigit().frame(width: 46, alignment: .leading)
                PSBarButton(title: "100%", help: psKeys("view.actualPixels") ?? "Actual pixels") { doc.actualPixels() }
                PSBarButton(title: "Fit Screen", help: psKeys("view.fit") ?? "Fit the image on screen") { doc.fitOnScreen() }
                if t == .hand {
                    Toggle("Scroll All Windows", isOn: $session.scrollAll).toggleStyle(.checkbox).controlSize(.small).help("Dragging moves the windows beside this one too. ⇧ does it for one drag")
                } else if t == .zoom {
                    Toggle("Zoom All Windows", isOn: $session.zoomAll).toggleStyle(.checkbox).controlSize(.small).help("The windows beside this one zoom too. ⇧ does it for one click")
                }
                if t == .rotateView || doc.viewRotation != 0 {
                    divider
                    Text("Rotation \(doc.viewRotationDegrees)°").monospacedDigit().foregroundStyle(.secondary)
                    PSBarButton(title: "Reset View", disabled: doc.viewRotation == 0) { doc.resetViewRotation() }
                }
                hint(t == .rotateView ? "Drag to turn the canvas. ⇧ snaps to 15°."
                     : t == .zoom ? "Click in, ⌥-click out, drag to scrub." : "Drag to move. Space works with any tool.")
            }
        default:
            hint(t.isAvailable ? t.blurb : "\(t.label) comes in phase \(t.phase).")
        }
    }

    private func hint(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).lineLimit(1)
    }

    private func hex(_ c: RGB) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    @ViewBuilder private func brushControls(flow: Bool, hardness: Bool = true) -> some View {
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp("⌃⌥-drag on the canvas"))
        if hardness { PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%") }
        PSValueField(title: "Opacity", value: $session.brushOpacity, range: 1...100, unit: "%")
        if flow { PSValueField(title: "Flow", value: $session.brushFlow, range: 1...100, unit: "%") }
    }
}

/// A Photoshop-style value: label, a number you can type into (↑ / ↓ step it, ⇧ by 10) and a
/// pop-up slider.
struct PSValueField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var help = ""
    @State private var open = false
    @State private var text = ""
    @FocusState private var focused: Bool

    /// Small ranges (Curve Fit's 0.5…10) take a decimal; the rest are whole numbers.
    private var decimals: Int { range.upperBound <= 10 ? 1 : 0 }
    private func format(_ v: Double) -> String { FieldStepping.format(v, decimals: decimals, trim: true) }
    private var textWidth: CGFloat {
        let digits = String(Int(max(abs(range.upperBound), abs(range.lowerBound)))).count + (decimals > 0 ? 2 : 0)
        return CGFloat(max(digits, 2)) * 7 + 4
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title + ":").foregroundStyle(.secondary)
            HStack(spacing: 3) {
                TextField("", text: $text)
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit()
                    .focused($focused)
                    .frame(width: textWidth)
                    .onSubmit { submit(); focused = false }
                    .onExitCommand { text = format(value); focused = false }
                    .onChange(of: focused) { _, f in if !f { submit() } }
                    .psArrowSteps(focused: focused) { up, shift in
                        let base = text == format(value) ? value : FieldStepping.parse(text) ?? value
                        let v = FieldStepping.arrow(base, up: up, shift: shift, in: range)
                        text = format(v)
                        if v != value { value = v }
                    }
                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).padding(.leading, unit == "%" ? -3 : 0) }
                Button { open.toggle() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 10, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6).frame(height: 20)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .popover(isPresented: $open, arrowEdge: .bottom) {
                Slider(value: $value, in: range).frame(width: 180).padding(10)
            }
        }
        .help(help)
        .onAppear { text = format(value) }
        .onChange(of: value) { _, v in if !focused { text = format(v) } }
    }

    private func submit() {
        guard text != format(value) else { return }
        guard let typed = FieldStepping.parse(text) else { text = format(value); return }
        let v = FieldStepping.clamp(FieldStepping.snap(typed, to: FieldStepping.naturalStep(decimals: decimals)), range)
        text = format(v)
        if v != value { value = v }
    }
}

// MARK: - Status bar

/// Bottom of the document window: zoom, canvas size and resolution, colour space.
struct PSStatusBar: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        let c = doc.document.canvas
        HStack(spacing: 14) {
            Text(doc.zoomLabel).monospacedDigit().frame(width: 52, alignment: .leading)
                .help(psZoomHelp)
            sep
            Text(verbatim: "\(c.width) px × \(c.height) px (\(formatPPI(c.ppi)) ppi)").monospacedDigit()
            sep
            Text(c.profileStatusLabel).help("Document Profile")
            if c.isFloat { sep; FloatExposureSlider(doc: doc) }
            if doc.viewRotation != 0 { sep; Text("View rotated \(doc.viewRotationDegrees)°").foregroundStyle(.secondary) }
            Spacer()
            if let n = DocumentSession.shared.notice {
                Label(n, systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon)
                    .foregroundStyle(.yellow).lineLimit(1).truncationMode(.middle)
                    .help(n)
                    .onTapGesture { DocumentSession.shared.clearNotice() }
                sep
            }
            if let l = doc.activeLayer {
                Text("\(l.name) · \(l.kindLabel)").foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 10)
        .frame(height: PSLook.statusHeight)
        .frame(maxWidth: .infinity)
        .background(PSLook.bar)
    }

    private var sep: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 12) }

    private func formatPPI(_ p: Double) -> String { p.rounded() == p ? String(Int(p)) : String(format: "%.1f", p) }
}
