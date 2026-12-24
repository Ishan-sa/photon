import PhotonCore
import SwiftUI

/// Lightroom's tool strip under the histogram: Crop, Remove, Heal / Clone, Masking and the
/// white balance eyedropper. Sets the same tool as the tool bar; clicking the active tool puts
/// the hand back.
struct ToolStripPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Tools") {
            HStack(spacing: 4) {
                toolButton(.crop, help: "Crop (R)")
                toolButton(.remove, help: "Remove (Q): paint over something to make it disappear")
                healClone
                masking
                toolButton(.eyedropper, symbol: "eyedropper.halffull", help: "White balance (W): click something neutral grey")
            }
            .frame(maxWidth: .infinity)
            if model.tool == .remove { DistractionRemovalView(model: model) }
        }
    }

    private func pick(_ t: Tool) { model.tool = model.tool == t ? .hand : t }

    private func cell(_ symbol: String, active: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .frame(maxWidth: .infinity, minHeight: 28)
            .foregroundStyle(active ? Color.white : .primary)
            .background(active ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }

    private func toolButton(_ t: Tool, symbol: String? = nil, help: String) -> some View {
        Button { pick(t) } label: { cell(symbol ?? t.symbol, active: model.tool == t) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(t.label)
    }

    /// One button for Healing and Clone: click toggles Healing, the menu picks either.
    private var healClone: some View {
        let active = model.tool == .heal || model.tool == .clone
        return Menu {
            Button("Healing Brush  (J)") { model.tool = .heal }
            Button("Clone Stamp  (S)") { model.tool = .clone }
        } label: {
            cell(model.tool == .clone ? Tool.clone.symbol : Tool.heal.symbol, active: active)
        } primaryAction: {
            model.tool = active ? .hand : .heal
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Heal / Clone (Q is Remove). Click for Healing; hold for the choice.")
        .accessibilityLabel("Heal or Clone")
    }

    /// Masking: paint, gradients, or start from an AI selection. Each AI pick makes a new
    /// Light & Color layer, like a new mask in Lightroom.
    private var masking: some View {
        let active = model.tool.paintsMask
        return Menu {
            Button("Brush  (B)") { model.tool = .brush }
            Button("Linear Gradient  (G)") { model.tool = .gradient }
            Button("Radial Gradient  (M)") { model.tool = .radial }
            Divider()
            Button("Select Subject") { newMask { model.selectSubject(nil, layer: $0) } }
            Button("Select Sky") { newMask { model.selectSky(nil, layer: $0) } }
            Button("Select Background") { newMask { model.selectBackground(nil, layer: $0) } }
            Button("Select People…") { newMask { model.peopleSheetJoin = .replace; model.peopleSheetLayer = $0 } }
            Button("Select Object…") { newMask { model.beginSelectObject(nil, layer: $0) } }
        } label: {
            cell("circle.dashed.rectangle", active: active)
        } primaryAction: {
            model.tool = active ? .hand : .brush
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Masking: click for the brush (K); hold for gradients (M, ⇧M) and AI selections")
        .accessibilityLabel("Masking")
    }

    private func newMask(_ select: (UUID) -> Void) {
        model.addLayer(.develop)
        if let id = model.selectedLayerID { select(id) }
    }
}

/// Photoshop's Adjustments panel: one small icon per adjustment layer; a click adds it.
struct AdjustmentsPanel: View {
    @Bindable var model: LibraryModel
    @State private var hovered: Adjustment.Kind?

    private let columns = [GridItem(.adaptive(minimum: 30, maximum: 40), spacing: 4)]

    var body: some View {
        PanelSection(title: "Adjustments") {
            Text(hovered?.label ?? "Add an adjustment")
                .font(.caption).foregroundStyle(hovered == nil ? .secondary : .primary)
                .lineLimit(1)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(Adjustment.Kind.groups.flatMap { $0 }, id: \.self) { k in
                    Button { model.addLayer(k) } label: {
                        Image(systemName: k.symbol)
                            .font(.system(size: 13))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(hovered == k ? Color.white.opacity(0.14) : Color.white.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(k.label)
                    .accessibilityLabel(k.label)
                    .onHover { hovered = $0 ? k : (hovered == k ? nil : hovered) }
                }
            }
        }
    }
}
