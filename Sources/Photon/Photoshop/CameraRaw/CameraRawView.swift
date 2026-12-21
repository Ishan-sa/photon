import PhotonCore
import SwiftUI

/// What the Camera Raw window shows besides the photo session itself.
@MainActor @Observable
final class CameraRawState {
    enum Tab: String { case edit, presets }
    var tab: Tab = .edit
    /// A panel to scroll the Edit column to (harness).
    var scrollTarget: String?
    let layerName: String
    init(layerName: String) { self.layerName = layerName }
}

/// Photoshop's Camera Raw window: the photo (zoomable, Before/After) on the left, the Develop
/// panels on the right, a slim tool column at the far right, Cancel / OK at the bottom.
struct CameraRawView: View {
    @Bindable var model: LibraryModel
    @Bindable var state: CameraRawState
    let onCancel: () -> Void
    let onOK: () -> Void

    /// The Develop panels, in Lightroom's order. Crop stays out of this window until phase 4.
    static let panels = PanelID.develop.filter { $0 != PanelID.crop }
    static let sidebarWidth: CGFloat = 340

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PreviewArea(model: model)
                Divider()
                bottomBar
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            Divider()
            CameraRawSidebar(model: model, state: state)
                .frame(width: Self.sidebarWidth)
            Divider()
            toolColumn
        }
        .background(Color(white: 0.13))
        .preferredColorScheme(.dark)
        .alert("Camera Raw", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
    }

    // MARK: Bottom bar: zoom, Before/After, Cancel, OK

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Fit in View  (⌘0)") { model.fitOnScreen() }
                Button("100%  (⌘1)") { model.actualPixels() }
                Divider()
                ForEach([0.25, 0.5, 2, 4] as [CGFloat], id: \.self) { z in
                    Button("\(Int(z * 100))%") { model.setZoom(z) }
                }
            } label: {
                Text(zoomLabel).font(.callout.monospacedDigit()).frame(minWidth: 70, alignment: .leading)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Zoom level. ⌘+ / ⌘− zoom, pinch or ⌥-scroll; double-click the photo for Fit / 100%")
            Button { model.zoomStep(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.borderless).help("Zoom out (⌘−)")
            Button { model.zoomStep(1) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.borderless).help("Zoom in (⌘+)")
            Button("Fit") { model.fitOnScreen() }.controlSize(.small).help("Fit in view (⌘0)")
            Button("100%") { model.actualPixels() }.controlSize(.small).help("Actual pixels (⌘1)")
            Spacer(minLength: 8)
            Toggle(isOn: $model.showOriginal) {
                Label("Before", systemImage: "rectangle.split.2x1")
            }
            .toggleStyle(.button).controlSize(.small)
            .help("Show the layer before these Camera Raw edits (\\ or P)")
            Divider().frame(height: 18)
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .help("Close without changing the layer (Esc)")
            Button("OK", action: onOK)
                .keyboardShortcut(.defaultAction)
                .help("Put these settings on the layer, as one History step (Return)")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color(white: 0.16))
    }

    private var zoomLabel: String {
        guard model.source != nil else { return "—" }
        let z = model.effectiveZoom * 100
        return model.zoom == nil ? String(format: "Fit (%.0f%%)", z) : String(format: z >= 10 ? "%.0f%%" : "%.1f%%", z)
    }

    // MARK: Tool column (far right, like Camera Raw)

    private var toolColumn: some View {
        VStack(spacing: 6) {
            tabButton(.edit, symbol: "slider.horizontal.3", help: "Edit: the Develop panels")
            tabButton(.presets, symbol: "circle.grid.2x2", help: "Presets")
            Divider().padding(.vertical, 4)
            toolButton(.hand, symbol: "hand.raised", help: "Hand (H, or hold Space): drag to move around the photo")
            toolButton(.zoom, symbol: "magnifyingglass", help: "Zoom (Z): click to zoom in, ⌥-click out, drag to scrub")
            toolButton(.eyedropper, symbol: "eyedropper.halffull", help: "White Balance (I): click something that should be neutral grey")
            Spacer()
        }
        .padding(.vertical, 10)
        .frame(width: 44)
        .background(Color(white: 0.15))
    }

    private func cell(_ symbol: String, active: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .frame(width: 32, height: 30)
            .foregroundStyle(active ? Color.white : .primary)
            .background(active ? Color.accentColor.opacity(0.85) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }

    private func tabButton(_ t: CameraRawState.Tab, symbol: String, help: String) -> some View {
        Button { state.tab = t } label: { cell(symbol, active: state.tab == t) }
            .buttonStyle(.plain).help(help)
            .accessibilityLabel(t == .edit ? "Edit" : "Presets")
    }

    private func toolButton(_ t: Tool, symbol: String, help: String) -> some View {
        Button { model.tool = t } label: { cell(symbol, active: model.tool == t) }
            .buttonStyle(.plain).help(help)
            .accessibilityLabel(t.label)
    }
}

/// The right column: the histogram over the Develop panels (Edit), or the presets.
private struct CameraRawSidebar: View {
    @Bindable var model: LibraryModel
    @Bindable var state: CameraRawState
    @State private var contentWidth: CGFloat = 0
    private static let padding: CGFloat = 10

    var body: some View {
        let inner = max(0, (contentWidth > 0 ? min(contentWidth, CameraRawView.sidebarWidth) : CameraRawView.sidebarWidth) - Self.padding * 2)
        VStack(spacing: 0) {
            HStack {
                Text(state.tab == .edit ? "Edit" : "Presets").font(.headline)
                Spacer()
                if state.tab == .edit {
                    Button("Reset All") { model.change(label: "Reset All") { $0 = EditSettings() } }
                        .buttonStyle(.link).font(.caption)
                        .disabled(model.edit.isDefault)
                        .help("Set every Camera Raw setting of this layer back to its default")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if state.tab == .edit {
                        PanelContent(id: PanelID.histogram, model: model, cameraRaw: true)
                        ForEach(CameraRawView.panels, id: \.self) { id in
                            PanelContent(id: id, model: model, cameraRaw: true).id(id)
                        }
                    } else {
                        PanelContent(id: PanelID.presets, model: model, cameraRaw: true)
                    }
                }
                .environment(\.panelWidth, inner)
                .padding(Self.padding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
            }
            .scrollIndicators(.automatic)
            .onChange(of: state.scrollTarget) { _, t in if let t { proxy.scrollTo(t, anchor: .top) } }
            }
        }
        .background(Color(white: 0.15))
        .disabled(model.source == nil)
    }
}
