import AppKit
import PhotonCore
import SwiftUI

// Owner: styles agent. Layer ▸ Layer Style dialog (Blending Options + every style), fx menu,
// copy/paste/clear styles, global light.

/// Layer Style dialog for one layer.
struct LayerStyleSheet: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Layer Style").padding().frame(width: 720, height: 520) }   // stub
}

extension PSHarness {
    /// --ps-style dropShadow|innerShadow|outerGlow|innerGlow|stroke|colorOverlay|gradientOverlay|bevel[:k=v,…] · --ps-style-sheet
    static func styles(_ a: [String], session: DocumentSession) async {}   // stub
}
