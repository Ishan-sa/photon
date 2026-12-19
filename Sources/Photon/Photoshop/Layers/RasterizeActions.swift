import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Layer ▸ Rasterize: Photoshop's submenu (Type, Shape, Fill Content, Vector Mask,
// Smart Object, Layer Style, Layer, All Layers) and the Layers panel's Rasterize Layer /
// Rasterize Layer Style. The work is in PhotonCore/LayerRasterize.swift.

extension DocumentModel {
    func canRasterize(_ kind: LayerRasterize.Kind) -> Bool {
        LayerRasterize.canRasterize(kind, activeLayerID, in: document)
    }

    /// One Rasterize item on the active layer (every layer for All Layers), one History step.
    func rasterize(_ kind: LayerRasterize.Kind, layer: UUID? = nil) {
        let id = layer ?? activeLayerID
        // the kinds that had their own commands keep them (their checks, their History names)
        if layer == nil {
            switch kind {
            case .type: rasterizeTypeLayer(); return
            case .shape: rasterizeShape(); return
            case .vectorMask: rasterizeVectorMask(); return
            default: break
            }
        }
        guard LayerRasterize.canRasterize(kind, id, in: document) else { NSSound.beep(); return }
        var failure: Error?
        change(label: kind.historyLabel) { d in
            do { try LayerRasterize.run(kind, id, in: &d, renderer: renderer) } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = "Couldn't rasterize: \(failure.localizedDescription)" }
    }
}

/// Layer ▸ Rasterize's items.
struct RasterizeMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        ForEach([LayerRasterize.Kind.type, .shape, .fillContent, .vectorMask, .smartObject], id: \.self) { k in item(k) }
        Divider()
        item(.layerStyle)
        Divider()
        item(.layer)
        item(.allLayers)
    }

    private func item(_ k: LayerRasterize.Kind) -> some View {
        Button(k.label) { doc?.rasterize(k) }.disabled(doc?.canRasterize(k) != true)
    }
}
