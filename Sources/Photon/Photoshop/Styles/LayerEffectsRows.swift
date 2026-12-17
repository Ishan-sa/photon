import AppKit
import PhotonCore
import SwiftUI

/// Which layers have their effects folded in the Layers panel (view state, not in the file).
@MainActor @Observable final class LayerFXDisclosure {
    static let shared = LayerFXDisclosure()
    var collapsed: Set<UUID> = []
    func isOpen(_ id: UUID) -> Bool { !collapsed.contains(id) }
    func toggle(_ id: UUID) { if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } }
}

/// The fx badge on a layer row: click opens the Layer Style dialog, the triangle folds the
/// effect rows.
struct LayerFXBadge: View {
    let doc: DocumentModel
    let layer: DocLayer

    var body: some View {
        let open = LayerFXDisclosure.shared.isOpen(layer.id)
        HStack(spacing: 2) {
            Text("fx").font(.system(size: 10, weight: .semibold).italic())
                .foregroundStyle(layer.hasActiveStyles ? Color(white: 0.8) : Color(white: 0.45))
                .onTapGesture { doc.openLayerStyle(layer: layer.id) }
                .help("Layer styles: open the Layer Style dialog")
            Image(systemName: "chevron.right")
                .font(.system(size: 7, weight: .bold))
                .rotationEffect(.degrees(open ? 90 : 0))
                .foregroundStyle(Color(white: 0.7))
                .frame(width: 10, height: 14)
                .contentShape(Rectangle())
                .onTapGesture { LayerFXDisclosure.shared.toggle(layer.id) }
                .help(open ? "Hide the effects" : "Show the effects")
        }
    }
}

/// Under a layer with styles: "Effects" and one row per style, each with its own eye
/// (Photoshop's effect rows). Double-click a style to edit it in the Layer Style dialog.
struct LayerEffectsRows: View {
    let doc: DocumentModel
    let layer: DocLayer
    let depth: Int

    static let height: CGFloat = 20

    var body: some View {
        if !layer.styles.isEmpty, LayerFXDisclosure.shared.isOpen(layer.id) {
            VStack(spacing: 0) {
                row(eyeOn: layer.hasActiveStyles, indent: 0, action: { doc.toggleEffects(layer.id) }) {
                    HStack(spacing: 4) {
                        Image(systemName: "fx").font(.system(size: 9))
                        Text("Effects")
                    }
                } open: { doc.openLayerStyle(layer: layer.id) }
                ForEach(Array(layer.styles.enumerated()), id: \.offset) { i, st in
                    row(eyeOn: st.enabled, dim: !st.enabled, indent: 16, action: { doc.toggleStyle(layer.id, index: i) }) {
                        Text(st.kind.label)
                    } open: { doc.openLayerStyle(st.kind, layer: layer.id) }
                }
            }
        }
    }

    private func row(eyeOn: Bool, dim: Bool = false, indent: CGFloat, action: @escaping () -> Void,
                     @ViewBuilder _ label: () -> some View, open: @escaping () -> Void) -> some View {
        let selected = doc.selectedLayerIDs.contains(layer.id)
        return HStack(spacing: 0) {
            Image(systemName: eyeOn ? "eye" : "eye.slash")
                .font(.system(size: 10))
                .foregroundStyle(eyeOn ? Color(white: 0.8) : Color(white: 0.4))
                .opacity(eyeOn ? 1 : 0.0001)
                .frame(width: 28, height: Self.height)
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .help("Show / hide")
            Rectangle().fill(Color(white: 0.1)).frame(width: 1)
            HStack(spacing: 4) {
                Color.clear.frame(width: CGFloat(depth) * 16 + 48 + indent, height: 1)
                label()
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .foregroundStyle(dim ? Color(white: 0.5) : Color(white: 0.82))
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: open)
            .simultaneousGesture(TapGesture().onEnded { if !selected { doc.select([layer.id]) } })
        }
        .frame(height: Self.height)
        .background(selected ? DocLayerRow.selection.opacity(0.55) : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.1)).frame(height: 1) }
    }
}
