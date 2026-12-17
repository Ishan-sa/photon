import PhotonCore
import SwiftUI

// Owner: layers agent. Photoshop's Layers, Properties, Adjustments and History panels for documents.
// The pieces live in Photoshop/Layers/.

struct DocLayersPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Layers") {
            if let doc = session.active {
                LayersPanelBody(doc: doc, session: session)
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct DocPropertiesPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Properties") {
            if let doc = session.active, let layer = doc.activeLayer {
                DocLayerProperties(doc: doc, layer: layer)
            } else {
                Text(session.active == nil ? "No document open." : "Select a layer to see its properties.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Photoshop's Adjustments panel: one click adds that adjustment layer above the active layer.
struct DocAdjustmentsPanel: View {
    @Bindable var session: DocumentSession
    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 6), count: 6)

    var body: some View {
        PanelSection(title: "Adjustments") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add an adjustment").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(DocAdjustmentKinds.groups.enumerated()), id: \.offset) { _, group in
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                        ForEach(group, id: \.self) { k in
                            Button { session.active?.newAdjustmentLayer(k) } label: {
                                Image(systemName: k.symbol)
                                    .font(.system(size: 14))
                                    .frame(width: 30, height: 26)
                                    .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                            .help(k.label)
                        }
                    }
                }
            }
            .disabled(session.active == nil)
        }
    }
}

/// Photoshop's History panel: the opening state, then every step; click one to go back to it.
struct DocHistoryPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "History") {
            if let doc = session.active {
                let labels = doc.historyLabels
                let current = doc.historyPosition
                VStack(spacing: 0) {
                    ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                        HStack(spacing: 8) {
                            Image(systemName: i == 0 ? "doc" : "square.stack.3d.up")
                                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                            Text(i == 0 ? doc.title : label).font(.system(size: 12)).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 8).frame(height: 22)
                        .foregroundStyle(i > current ? Color(white: 0.45) : Color(white: 0.9))
                        .background(i == current ? DocLayerRow.selection : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { doc.goToHistory(i) }
                    }
                }
                .background(Color(white: 0.15))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                HStack {
                    Button { doc.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!doc.canUndo).help("Undo (⌘Z)")
                    Button { doc.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!doc.canRedo).help("Redo (⇧⌘Z)")
                    Spacer()
                    Text("\(labels.count - 1) of \(DocumentModel.historyLimit) steps").font(.caption2).foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
