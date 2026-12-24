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
                            .disabled(session.active?.has(k) == false)
                            .opacity(session.active?.has(k) == false ? 0.35 : 1)
                            .help(k.label)
                        }
                    }
                }
            }
            .disabled(session.active == nil || session.active?.document.canvas.isFlat == true)
        }
    }
}

// The History panel (DocHistoryPanel) lives in History/HistoryPanel.swift.
