import AppKit
import PhotonCore
import SwiftUI

// MARK: - Document tabs

/// Photoshop's document tabs: title @ zoom, a dot for unsaved changes, close ×. ⌃Tab cycles.
struct PSTabBar: View {
    @Bindable var session: DocumentSession

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                ForEach(session.documents) { d in
                    PSTab(doc: d, active: d.id == session.active?.id, session: session)
                }
            }
        }
        .frame(height: PSLook.tabHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PSLook.deep)
    }
}

private struct PSTab: View {
    @Bindable var doc: DocumentModel
    let active: Bool
    @Bindable var session: DocumentSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button { session.close(doc) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(hovering ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .opacity(hovering || active ? 1 : 0.35)
            .help("Close (⌘W)")
            Text(doc.title).font(.system(size: 11, weight: active ? .medium : .regular)).lineLimit(1)
            Text("@ \(doc.zoomLabel)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            if let l = doc.activeLayer {
                Text("(\(l.name), \(doc.document.canvas.colorSpace.label)/8)").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            if doc.isDirty {
                Circle().fill(Color.primary.opacity(0.75)).frame(width: 6, height: 6).help("Unsaved changes")
            }
        }
        .padding(.leading, 8).padding(.trailing, 12)
        .frame(height: PSLook.tabHeight)
        .frame(maxWidth: 380)
        .background(active ? PSLook.tabActive : hovering ? Color(white: 0.11) : Color(white: 0.09))
        .overlay(alignment: .top) { if active { Rectangle().fill(PSLook.accent).frame(height: 2) } }
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .contentShape(Rectangle())
        .onTapGesture { session.activate(doc) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close") { session.close(doc) }
            Button("Close Others") { for d in session.documents where d.id != doc.id { if !session.close(d) { break } } }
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
            HStack(spacing: 4) {
                Image(systemName: t.symbol).font(.system(size: 13))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
            }
            .frame(width: 34, height: 24)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            .help(t.label)
            divider
            if let custom = Self.registered[t] {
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
            Toggle("Auto-Select", isOn: $session.autoSelect).toggleStyle(.checkbox).controlSize(.small)
                .help("Clicking picks the layer under the pointer")
            Text("Layer").foregroundStyle(.secondary)
            divider
            let n = doc?.selectedLayerIDs.count ?? 0
            HStack(spacing: 0) {
                alignButton("align.horizontal.left", "Align left edges", .left, doc, enabled: n >= 1)
                alignButton("align.horizontal.center", "Align horizontal centres", .horizontalCenter, doc, enabled: n >= 1)
                alignButton("align.horizontal.right", "Align right edges", .right, doc, enabled: n >= 1)
                Spacer().frame(width: 6)
                alignButton("align.vertical.top", "Align top edges", .top, doc, enabled: n >= 1)
                alignButton("align.vertical.center", "Align vertical centres", .verticalCenter, doc, enabled: n >= 1)
                alignButton("align.vertical.bottom", "Align bottom edges", .bottom, doc, enabled: n >= 1)
            }
            divider
            HStack(spacing: 0) {
                distributeButton("distribute.horizontal.left", "Distribute left edges", .left, doc, enabled: n >= 3)
                distributeButton("distribute.horizontal.center", "Distribute horizontal centres", .horizontalCenter, doc, enabled: n >= 3)
                distributeButton("distribute.horizontal.right", "Distribute right edges", .right, doc, enabled: n >= 3)
                Spacer().frame(width: 6)
                distributeButton("distribute.vertical.top", "Distribute top edges", .top, doc, enabled: n >= 3)
                distributeButton("distribute.vertical.center", "Distribute vertical centres", .verticalCenter, doc, enabled: n >= 3)
                distributeButton("distribute.vertical.bottom", "Distribute bottom edges", .bottom, doc, enabled: n >= 3)
            }
            divider
            PSBarButton(title: "Free Transform", symbol: "skew", help: "⌘T") { doc?.beginFreeTransform() }
        case .brush, .pencil, .eraser:
            brushControls(flow: true)
            if let l = doc?.activeLayer {
                hint(l.mask == nil ? "Paints “\(l.name)”'s mask (adds one)" : "Painting “\(l.name)”'s mask")
            }
        case .spotHealing, .remove:
            brushControls(flow: false, hardness: t == .spotHealing)
            hint("Sample: All Layers")
        case .healing, .cloneStamp:
            brushControls(flow: false)
            if let doc {
                Toggle("Aligned", isOn: Binding(get: { doc.retouchState.aligned }, set: { doc.retouchState.aligned = $0 }))
                    .toggleStyle(.checkbox).controlSize(.small)
                    .help("Keep the same source offset for every stroke")
                hint(doc.retouchState.source == nil ? "⌥-click where to copy from" : "Source set. ⌥-click to change")
            }
            hint("Sample: All Layers")
        case .gradient, .paintBucket:
            hint("Drag on the canvas to fade the active layer's mask. ⇧ keeps it straight.")
        case .crop:
            hint("Drag the box or its handles to crop the canvas. Return commits, Esc cancels.")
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
                PSBarButton(title: "100%", help: "⌘1") { doc.actualPixels() }
                PSBarButton(title: "Fit Screen", help: "⌘0") { doc.fitOnScreen() }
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

    private func alignButton(_ symbol: String, _ help: String, _ e: AlignEdge, _ doc: DocumentModel?, enabled: Bool) -> some View {
        PSBarButton(title: "", symbol: symbol, help: help, disabled: !enabled) { doc?.align(e) }
    }

    private func distributeButton(_ symbol: String, _ help: String, _ e: AlignEdge, _ doc: DocumentModel?, enabled: Bool) -> some View {
        PSBarButton(title: "", symbol: symbol, help: help, disabled: !enabled) { doc?.distribute(e) }
    }

    @ViewBuilder private func brushControls(flow: Bool, hardness: Bool = true) -> some View {
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it; ⌃⌥-drag on the canvas")
        if hardness { PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%") }
        PSValueField(title: "Opacity", value: $session.brushOpacity, range: 1...100, unit: "%")
        if flow { PSValueField(title: "Flow", value: $session.brushFlow, range: 1...100, unit: "%") }
    }
}

/// A Photoshop-style value: label, number and a pop-up slider.
struct PSValueField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var help = ""
    @State private var open = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title + ":").foregroundStyle(.secondary)
            Button { open.toggle() } label: {
                HStack(spacing: 3) {
                    Text("\(Int(value.rounded()))\(unit == "%" ? "%" : " " + unit)").monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6).frame(height: 20)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                Slider(value: $value, in: range).frame(width: 180).padding(10)
            }
        }
        .help(help)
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
                .help("Zoom. ⌘+ / ⌘− step, ⌘0 fits, ⌘1 is 100%")
            sep
            Text(verbatim: "\(c.width) px × \(c.height) px (\(formatPPI(c.ppi)) ppi)").monospacedDigit()
            sep
            Text(c.colorSpace.label + "/8")
            if doc.viewRotation != 0 { sep; Text("View rotated \(doc.viewRotationDegrees)°").foregroundStyle(.secondary) }
            Spacer()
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
