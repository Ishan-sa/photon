import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Layer ▸ Link Layers / Unlink Layers / Select Linked Layers, the chain button at
// the bottom of the Layers panel and the link icon on linked rows (Photoshop's). The model is in
// PhotonCore/LayerLinks.swift; moving and transforming carry linked layers along because
// `PhotonDocument.movableLayers` takes them in.

extension DocumentModel {
    /// The chain button and Layer ▸ Link Layers need two or more layers (or a linked one to unlink).
    var canLinkLayers: Bool { selectedLayerIDs.count >= 2 || selectedAreLinked }

    /// Every selected layer is in one link: the command reads Unlink Layers.
    var selectedAreLinked: Bool {
        guard !selectedLayerIDs.isEmpty else { return false }
        if selectedLayerIDs.count == 1 { return activeLayer?.link != nil }
        return document.areLinked(selectedLayerIDs)
    }

    var linkCommandTitle: String { selectedAreLinked ? "Unlink Layers" : "Link Layers" }

    /// The chain button / Layer ▸ Link Layers: link the selected layers, or unlink them when they
    /// already are.
    func toggleLinkLayers() {
        guard canLinkLayers else { NSSound.beep(); return }
        if selectedAreLinked {
            change(label: "Unlink Layers") { $0.unlink(selectedLayerIDs) }
        } else {
            let ids = selectedLayerIDs
            change(label: "Link Layers") { $0.link(ids) }
        }
    }

    func linkLayers() {
        let ids = selectedLayerIDs
        guard ids.count >= 2 else { NSSound.beep(); return }
        change(label: "Link Layers") { $0.link(ids) }
    }

    func unlinkLayers() {
        let ids = selectedLayerIDs
        change(label: "Unlink Layers") { $0.unlink(ids) }
    }

    /// Layer ▸ Select Linked Layers: the active layer's linked layers join the selection.
    var canSelectLinkedLayers: Bool { selectedLayers.contains { $0.link != nil } }

    func selectLinkedLayers() {
        var ids = selectedLayerIDs
        for l in selectedLayers where l.link != nil {
            for id in document.linkedLayers(of: l.id) where !ids.contains(id) { ids.append(id) }
        }
        guard ids != selectedLayerIDs else { return }
        select(ids, active: activeLayerID)
    }

    /// ⇧-click on a row's link icon: the link off for that layer (red X), or on again.
    func toggleLinkEnabled(_ id: UUID) {
        guard let l = document.layer(id), l.link != nil else { return }
        change(label: l.linkDisabled ? "Enable Link" : "Disable Link") { $0.toggleLinkEnabled(id) }
    }
}

/// The chain button at the bottom of the Layers panel.
struct LinkLayersButton: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        Button { doc.toggleLinkLayers() } label: { Image(systemName: "link") }
            .disabled(!doc.canLinkLayers)
            .help(doc.selectedAreLinked ? "Unlink layers" : "Link layers")
    }
}

/// The link icon right of a linked layer's name; a red X over it when the link is off.
/// ⇧-click turns this layer's link off or back on; a click selects the linked layers.
struct LayerLinkIcon: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer

    var body: some View {
        if layer.link != nil {
            ZStack {
                Image(systemName: "link").font(.system(size: 10)).foregroundStyle(Color(white: 0.75))
                if layer.linkDisabled { DisabledMaskX().frame(width: 11, height: 11) }
            }
            .frame(width: 14)
            .contentShape(Rectangle())
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.shift) { doc.toggleLinkEnabled(layer.id) }
            }
            .help(layer.linkDisabled ? "Link off (⇧-click to turn it back on)" : "Linked layer (⇧-click to turn the link off)")
        }
    }
}
