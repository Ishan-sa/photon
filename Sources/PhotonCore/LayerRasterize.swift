import CoreGraphics
import Foundation

// Layer ▸ Rasterize (owner: track 3): Photoshop's submenu as it applies to Photon's layer kinds.
//
// - Type, Shape, Smart Object, Fill Content: that kind's content becomes pixels (a canvas-sized pixel
//   layer, as Photoshop's rasterized layers). The layer keeps its name, opacity, Fill, blending,
//   masks and styles; smart filters are baked into the pixels with their filter mask.
// - Vector Mask: the vector mask becomes a layer mask (PathEditing.rasterizedVectorMask).
// - Layer Style: the layer's effects (and its Fill opacity and masks) are baked into its pixels;
//   a type, shape, fill or smart object layer becomes pixels too, as in Photoshop.
// - Layer: the active layer's content, whatever kind it is. All Layers: every layer that has
//   something to rasterize (type, shapes, fills, smart objects; groups are entered).
// Adjustment layers and groups have nothing to rasterize (Photoshop greys the items out).

public enum LayerRasterize {
    /// The submenu's items, in Photoshop's order (Video and 3D aren't in Photon).
    public enum Kind: String, CaseIterable, Sendable {
        case type, shape, fillContent, vectorMask, smartObject, layerStyle, layer, allLayers

        public var label: String {
            switch self {
            case .type: "Type"
            case .shape: "Shape"
            case .fillContent: "Fill Content"
            case .vectorMask: "Vector Mask"
            case .smartObject: "Smart Object"
            case .layerStyle: "Layer Style"
            case .layer: "Layer"
            case .allLayers: "All Layers"
            }
        }

        /// The History step Photoshop records.
        public var historyLabel: String {
            switch self {
            case .type: "Rasterize Type Layer"
            case .shape: "Rasterize Shape"
            case .fillContent: "Rasterize Fill Content"
            case .vectorMask: "Rasterize Vector Mask"
            case .smartObject: "Rasterize Smart Object"
            case .layerStyle: "Rasterize Layer Style"
            case .layer: "Rasterize Layer"
            case .allLayers: "Rasterize All Layers"
            }
        }

        /// The CLI's spelling (fill-content, layer-style…).
        public var cliName: String {
            rawValue.reduce(into: "") { s, c in if c.isUppercase { s += "-" + c.lowercased() } else { s.append(c) } }
        }

        public static func named(_ s: String) -> Kind? {
            let k = s.lowercased().filter { $0.isLetter }
            if k == "style" || k == "styles" || k == "effects" { return .layerStyle }
            if k == "text" { return .type }
            if k == "fill" { return .fillContent }
            if k == "smart" || k == "image" { return .smartObject }
            if k == "all" { return .allLayers }
            return allCases.first { $0.rawValue.lowercased() == k }
        }
    }

    // MARK: What applies

    /// Whether the item applies to `l` (Photoshop greys the others out).
    public static func applies(_ kind: Kind, to l: DocLayer) -> Bool {
        if l.locks.all { return false }
        switch kind {
        case .type: if case .text = l.content { return true }; return false
        case .shape: if case .shape = l.content { return true }; return false
        case .fillContent: if case .fill = l.content { return true }; return false
        case .vectorMask: return l.vectorMask != nil
        case .smartObject: if case .image = l.content { return true }; return false
        case .layerStyle: return !l.styles.isEmpty && !l.isGroup && !isAdjustment(l)
        case .layer: return hasContentToRasterize(l) || (!l.filters.isEmpty && !l.isGroup && !isAdjustment(l))   // a pixel layer's filters bake in
        case .allLayers: return true
        }
    }

    /// True for the kinds whose content becomes pixels (type, shape, fill, smart object).
    public static func hasContentToRasterize(_ l: DocLayer) -> Bool {
        switch l.content {
        case .text, .shape, .fill, .image: true
        case .paint: l.isGenerative              // its variations go, the one that shows stays
        default: false
        }
    }

    static func isAdjustment(_ l: DocLayer) -> Bool { if case .adjustment = l.content { return true }; return false }

    /// Whether `kind` does anything in `doc` for the layer `id`.
    public static func canRasterize(_ kind: Kind, _ id: UUID?, in doc: PhotonDocument) -> Bool {
        if kind == .allLayers { return doc.allLayers.contains { !$0.locks.all && hasContentToRasterize($0) } }
        guard let id, let l = doc.layer(id) else { return false }
        return applies(kind, to: l)
    }

    // MARK: Doing it

    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Runs one item on layer `id` (all layers for `.allLayers`). Returns the layers changed.
    @discardableResult
    public static func run(_ kind: Kind, _ id: UUID?, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> [UUID] {
        switch kind {
        case .allLayers:
            var done: [UUID] = []
            for l in doc.allLayers where !l.locks.all && hasContentToRasterize(l) {
                try content(l.id, in: &doc, renderer: renderer)
                done.append(l.id)
            }
            return done
        case .vectorMask:
            guard let id, let l = doc.layer(id), l.vectorMask != nil else { return [] }
            let lm = try PathEditing.rasterizedVectorMask(l, in: doc, package: renderer.package)
            doc.update(id) { $0.mask = lm; $0.vectorMask = nil }
            return [id]
        case .layerStyle:
            guard let id, let l = doc.layer(id), applies(.layerStyle, to: l) else { return [] }
            try layerStyle(id, in: &doc, renderer: renderer)
            return [id]
        default:
            guard let id, let l = doc.layer(id), applies(kind, to: l) else { return [] }
            try content(id, in: &doc, renderer: renderer)
            return [id]
        }
    }

    /// The layer's content (with its smart filters and filter mask) as pixels: a bitmap covering the
    /// canvas and what the layer has past it. Everything else about the layer stays.
    public static func content(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id), hasContentToRasterize(l) || !l.filters.isEmpty else { return }
        try bake(id, in: &doc, renderer: renderer)
    }

    /// The same for a layer of any kind, a pixel layer's strokes too.
    static func bake(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { return }
        let solo = l.ownPixels(filters: true)
        let frame = LayerBaking.frame(of: [solo], in: doc)
        let asset = try LayerBaking.asset(doc.holding([solo]), frame: frame, renderer: renderer)
        var out = l
        out.content = LayerBaking.content(asset, frame)
        out.filters = []; out.filterMask = nil; out.generative = nil
        ShapeGeometry.keepMasks(from: l, to: &out, in: doc, package: renderer.package)
        doc.update(id) { $0 = out }
    }

    /// Rasterize ▸ Layer Style: the layer as it shows on its own (content, Fill, effects, masks) in
    /// its pixels. Its effects, masks and Fill go (they're in the pixels now); Opacity, blending,
    /// Blend If and clipping stay.
    public static func layerStyle(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id), !l.isGroup, !isAdjustment(l) else { return }
        var solo = l
        solo.blendIf = nil; solo.advancedBlending = nil
        solo.opacity = 1; solo.blend = .normal; solo.visible = true; solo.clipped = false
        solo.link = nil
        let asset = try DocumentLayerOps.renderAsset(doc.holding([solo]), ids: nil, renderer: renderer)
        var out = l
        out.content = DocumentLayerOps.bitmapLayer(asset: asset, name: l.name, canvas: doc.canvas).content
        out.styles = []; out.fill = 1; out.mask = nil; out.vectorMask = nil; out.filters = []; out.filterMask = nil; out.generative = nil
        doc.update(id) { $0 = out }
    }
}
