import Foundation

/// File ▸ Scripts ▸ Delete All Empty Layers, Flatten All Layer Effects and Flatten All Masks: each goes
/// through every layer of the document, the ones in groups and the hidden ones too. A layer whose locks
/// are all on is left as it is.
public enum LayerScript: String, CaseIterable, Sendable {
    case deleteEmptyLayers, flattenEffects, flattenMasks

    /// The menu's name, which is the History step's too.
    public var label: String {
        switch self {
        case .deleteEmptyLayers: "Delete All Empty Layers"
        case .flattenEffects: "Flatten All Layer Effects"
        case .flattenMasks: "Flatten All Masks"
        }
    }

    public struct Result: Sendable, Equatable {
        /// The names of the layers it deleted or changed.
        public var layers: [String] = []
        /// Layers that have what the script flattens, where Photoshop can't flatten it either: a group's, an adjustment layer's.
        public var left: [String] = []
    }

    /// Whether the document has a layer the script might work on (cheap: nothing is drawn).
    public func applies(to doc: PhotonDocument) -> Bool {
        switch self {
        case .deleteEmptyLayers: doc.allLayers.count > 1
        case .flattenEffects: doc.allLayers.contains { !$0.locks.all && LayerRasterize.applies(.layerStyle, to: $0) }
        case .flattenMasks: doc.allLayers.contains { Self.flattens($0) }
        }
    }

    public func run(on doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Result {
        var r = Result()
        switch self {
        case .deleteEmptyLayers: Self.deleteEmpty(&doc, renderer, &r)
        case .flattenEffects:
            for l in doc.allLayers where !l.styles.isEmpty {
                guard LayerRasterize.applies(.layerStyle, to: l) else { r.left.append(l.name); continue }
                try LayerRasterize.layerStyle(l.id, in: &doc, renderer: renderer)
                r.layers.append(l.name)
            }
        case .flattenMasks:
            for l in doc.allLayers where l.mask != nil || l.vectorMask != nil && !l.isFrame {
                guard Self.flattens(l) else { r.left.append(l.name); continue }
                try Self.flattenMask(l, &doc, renderer)
                r.layers.append(l.name)
            }
        }
        if !r.layers.isEmpty { doc.pruneLinks() }
        return r
    }

    // MARK: Empty layers

    /// Nothing painted on it, no characters, no layers left in it. Fills, adjustments, photos and the
    /// Background always count as something.
    private static func isEmpty(_ l: DocLayer, _ doc: PhotonDocument, _ renderer: DocumentRenderer) -> Bool {
        if l.isBackground || l.locks.all || l.isFrame || l.isGenerative || l.isArtboard { return false }
        switch l.content {
        case .paint: return renderer.visibleContent(of: l, in: doc) == nil
        case .text(let t): return t.runs.allSatisfy { $0.text.isEmpty }
        case .group: return l.children.isEmpty
        default: return false
        }
    }

    private static func deleteEmpty(_ doc: inout PhotonDocument, _ renderer: DocumentRenderer, _ r: inout Result) {
        // the ones inside a group first, so a group they leave empty goes too
        func order(_ ls: [DocLayer]) -> [UUID] { ls.flatMap { order($0.children) + [$0.id] } }
        for id in order(doc.layers) {
            guard let l = doc.layer(id), isEmpty(l, doc, renderer), DocumentLayerOps.canDelete([id], in: doc) else { continue }     // a document keeps one layer
            // what was clipped to it goes with nothing under it to clip to: `delete` settles that
            DocumentLayerOps.delete([id], in: &doc)
            r.layers.append(l.name)
        }
    }

    // MARK: Masks

    private static func flattens(_ l: DocLayer) -> Bool {
        guard !l.locks.all, !l.isFrame, l.mask != nil || l.vectorMask != nil else { return false }
        switch l.content {
        case .image, .paint, .text, .shape, .fill: return true
        default: return false
        }
    }

    /// The layer's masks go into its pixels, and what it's made of becomes pixels where it wasn't.
    private static func flattenMask(_ layer: DocLayer, _ doc: inout PhotonDocument, _ renderer: DocumentRenderer) throws {
        let id = layer.id
        // a mask that's turned off hides nothing: Photoshop's Delete Layer Mask ▸ Apply does the same
        doc.update(id) { l in
            if l.mask?.enabled == false { l.mask = nil }
            if l.vectorMask?.enabled == false { l.vectorMask = nil }
        }
        if case .fill = layer.content, doc.layer(id)?.mask != nil || doc.layer(id)?.vectorMask != nil { try LayerRasterize.content(id, in: &doc, renderer: renderer) }
        if doc.layer(id)?.mask != nil { try DocumentMasks.apply(id, in: &doc, renderer: renderer) }
        if doc.layer(id)?.vectorMask != nil {
            try LayerRasterize.run(.vectorMask, id, in: &doc, renderer: renderer)
            try DocumentMasks.apply(id, in: &doc, renderer: renderer)
        }
    }
}
