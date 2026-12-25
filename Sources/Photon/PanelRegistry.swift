import PhotonCore
import SwiftUI

/// Every workspace panel: its title, and when it has something to show.
enum PanelRegistry {
    static func title(_ id: String) -> String {
        switch id {
        case PanelID.histogram: "Histogram"
        case PanelID.navigator: "Navigator"
        case PanelID.toolStrip: "Tools"
        case PanelID.layers: "Layers"
        case PanelID.layerProperties: "Layer Properties"
        case PanelID.properties: "Properties"
        case PanelID.adjustments: "Adjustments"
        case PanelID.presets: "Presets"
        case PanelID.basic: "Basic"
        case PanelID.toneCurve: "Tone Curve"
        case PanelID.hsl: "HSL / Color"
        case PanelID.pointColor: "Point Color"
        case PanelID.colorGrading: "Color Grading"
        case PanelID.detail: "Detail"
        case PanelID.lens: "Lens Corrections"
        case PanelID.transform: "Transform"
        case PanelID.lensBlur: "Lens Blur"
        case PanelID.effects: "Effects"
        case PanelID.calibration: "Calibration"
        case PanelID.crop: "Crop"
        case PanelID.snapshots: "Snapshots"
        case PanelID.history: "History"
        case PanelID.paths: "Paths"
        case PanelID.character: "Character"
        case PanelID.paragraph: "Paragraph"
        case PanelID.characterStyles: "Character Styles"
        case PanelID.paragraphStyles: "Paragraph Styles"
        case PanelID.glyphs: "Glyphs"
        case PanelID.colorPicker: "Color"
        case PanelID.swatches: "Swatches"
        case PanelID.gradients: "Gradients"
        case PanelID.brushes: "Brushes"
        case PanelID.brushSettings: "Brush Settings"
        case PanelID.cloneSource: "Clone Source"
        case PanelID.toolPresets: "Tool Presets"
        case PanelID.patterns: "Patterns"
        case PanelID.info: "Info"
        case PanelID.actions: "Actions"
        case PanelID.styles: "Styles"
        case PanelID.layerComps: "Layer Comps"
        case PanelID.channels: "Channels"
        case PanelID.notes: "Notes"
        default: id
        }
    }

    /// The panels a mode offers (docks, Window menu, workspaces).
    @MainActor static var ids: [String] { PanelID.panels(for: WorkspaceController.shared.mode) }

    /// Develop panels edit the photo itself, so they step aside while a layer is selected (and
    /// Layer Properties shows only then). In Photoshop mode only its own panels apply.
    @MainActor static func applies(_ id: String, _ model: LibraryModel) -> Bool {
        if WorkspaceController.shared.mode == .photoshop { return PanelID.photoshop.contains(id) }
        if PanelID.develop.contains(id) { return model.selectedLayer == nil }
        if id == PanelID.layerProperties { return model.selectedLayer != nil }
        return true
    }

    @MainActor static func unavailableNote(_ id: String, _ model: LibraryModel) -> String {
        id == PanelID.layerProperties
            ? "Select a layer to see its settings."
            : "Select Develop in Layers to adjust the photo."
    }
}

/// A panel's contents, by id. Shown in a dock, a floating window, or (for Develop panels)
/// nested inside Properties.
struct PanelContent: View {
    let id: String
    @Bindable var model: LibraryModel
    /// The Camera Raw window shows Photos' own panels (the Develop sliders, presets and its photo's
    /// histogram) while the app is in Compose, whose panels are the document's.
    var cameraRaw = false

    var body: some View {
        if WorkspaceController.shared.mode == .photoshop, !cameraRaw { photoshop } else { lightroom }
    }

    /// Photoshop mode's docks: the document panels.
    @ViewBuilder private var photoshop: some View {
        let session = DocumentSession.shared
        switch id {
        case PanelID.navigator: DocNavigatorPanel(session: session)
        case PanelID.histogram: PanelSection(title: "Histogram") { DocHistogramView(session: session) }
        case PanelID.properties: DocPropertiesPanel(session: session)
        case PanelID.layers: DocLayersPanel(session: session)
        case PanelID.adjustments: DocAdjustmentsPanel(session: session)
        case PanelID.history: DocHistoryPanel(session: session)
        case PanelID.paths: DocPathsPanel(session: session)
        case PanelID.character: CharacterPanel(session: session)
        case PanelID.paragraph: ParagraphPanel(session: session)
        case PanelID.characterStyles: TypeStylesPanel(session: session, kind: .character)
        case PanelID.paragraphStyles: TypeStylesPanel(session: session, kind: .paragraph)
        case PanelID.glyphs: GlyphsPanel(session: session)
        case PanelID.colorPicker: ColorPanel(session: session)
        case PanelID.swatches: SwatchesPanel(session: session)
        case PanelID.gradients: GradientsPanel(session: session)
        case PanelID.brushes: BrushesPanel(session: session)
        case PanelID.brushSettings: BrushSettingsPanel(session: session)
        case PanelID.cloneSource: CloneSourcePanel(session: session)
        case PanelID.toolPresets: ToolPresetsPanel(session: session)
        case PanelID.patterns: PatternsPanel(session: session)
        case PanelID.info: DocInfoPanel(session: session)
        case PanelID.actions: DocActionsPanel(session: session)
        case PanelID.styles: StylesPanel(session: session)
        case PanelID.layerComps: LayerCompsPanel(session: session)
        case PanelID.channels: DocChannelsPanel(session: session)
        case PanelID.notes: NotesPanel(session: session)
        default: EmptyView()
        }
    }

    @ViewBuilder private var lightroom: some View {
        switch id {
        case PanelID.navigator: NavigatorPanel(model: model)
        case PanelID.histogram:
            PanelSection(title: "Histogram") { HistogramPanel(model: model) }
        case PanelID.toolStrip: ToolStripPanel(model: model)
        case PanelID.layers: LayersPanel(model: model)
        case PanelID.layerProperties:
            if let layer = model.selectedLayer {
                PanelSection(title: "Layer Properties", accessory: AnyView(LayerSwitcher(model: model))) {
                    LayerProperties(model: model, layer: layer)
                }
            }
        case PanelID.properties: PropertiesPanel(model: model)
        case PanelID.adjustments: AdjustmentsPanel(model: model)
        case PanelID.presets: PresetsSection(model: model)
        case PanelID.basic: BasicSection(model: model)
        case PanelID.toneCurve: ToneCurveSection(model: model)
        case PanelID.hsl: HSLSection(model: model)
        case PanelID.pointColor: PointColorSection(model: model)
        case PanelID.colorGrading: ColorGradingSection(model: model)
        case PanelID.detail: DetailSection(model: model)
        case PanelID.lens: LensSection(model: model)
        case PanelID.transform: TransformSection(model: model)
        case PanelID.lensBlur: LensBlurSection(model: model)
        case PanelID.effects: EffectsSection(model: model)
        case PanelID.calibration: CalibrationSection(model: model)
        case PanelID.crop: CropSection(model: model)
        case PanelID.snapshots: SnapshotsSection(model: model)
        case PanelID.history: HistorySection(model: model)
        default: EmptyView()
        }
    }
}

/// In Layer Properties' header: pick another layer, or Done to go back to the Develop panels
/// (Lightroom mode keeps Layers closed, like Lightroom's mask list).
private struct LayerSwitcher: View {
    @Bindable var model: LibraryModel

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(model.edit.layers.reversed()) { l in
                    Toggle(l.name, isOn: Binding(get: { model.selectedLayerID == l.id }, set: { _ in model.selectedLayerID = l.id }))
                }
                Divider()
                Button("Develop") { model.selectedLayerID = nil }
            } label: {
                Image(systemName: "square.3.layers.3d")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Switch to another layer")
            Button("Done") { model.selectedLayerID = nil }
                .controlSize(.mini)
                .help("Back to the Develop panels")
        }
        .fixedSize()
    }
}

/// Photoshop's Properties: the selected layer's settings, or with Develop selected the Develop
/// panels in one Camera Raw-style stack (those not already showing as panels of their own).
struct PropertiesPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        let ws = WorkspaceController.shared
        let subtitle = model.selectedLayer?.name ?? "Develop"
        PanelSection(title: "Properties", accessory: AnyView(
            Text(subtitle).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        )) {
            if let layer = model.selectedLayer {
                LayerProperties(model: model, layer: layer)
            } else {
                let ids = PanelID.develop.filter { !ws.layout.isShowing($0) }
                if ids.isEmpty {
                    Text("Every Develop panel is open on its own.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                    if i > 0 { Divider() }
                    PanelContent(id: id, model: model)
                }
            }
        }
    }
}
