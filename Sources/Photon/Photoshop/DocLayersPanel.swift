import PhotonCore
import SwiftUI

// Owner: layers agent. Photoshop's Layers, Properties, Adjustments and History panels for documents.

struct DocLayersPanel: View {
    @Bindable var session: DocumentSession
    var body: some View { Text("Layers").foregroundStyle(.secondary) }   // stub
}

struct DocPropertiesPanel: View {
    @Bindable var session: DocumentSession
    var body: some View { Text("Properties").foregroundStyle(.secondary) }   // stub
}

struct DocAdjustmentsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View { Text("Adjustments").foregroundStyle(.secondary) }   // stub
}

struct DocHistoryPanel: View {
    @Bindable var session: DocumentSession
    var body: some View { Text("History").foregroundStyle(.secondary) }   // stub
}
