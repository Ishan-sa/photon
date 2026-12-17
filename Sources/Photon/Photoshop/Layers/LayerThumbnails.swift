import CoreImage
import Observation
import PhotonCore
import SwiftUI

/// Layers-panel thumbnails for one document, rendered off the main thread and kept until the
/// layer's content (or mask) actually changes, so renaming, hiding or reordering never re-renders.
@MainActor @Observable
final class LayerThumbnails {
    nonisolated static let maxEdge: CGFloat = 64
    private static var byDocument: [UUID: LayerThumbnails] = [:]

    static func of(_ doc: DocumentModel) -> LayerThumbnails {
        if let t = byDocument[doc.id] { return t }
        let t = LayerThumbnails()
        byDocument[doc.id] = t
        return t
    }

    private(set) var content: [UUID: CGImage] = [:]
    private(set) var masks: [UUID: CGImage] = [:]
    private(set) var vectors: [UUID: CGImage] = [:]

    /// What each cached picture was made from.
    @ObservationIgnored private var contentKey: [UUID: ContentKey] = [:]
    @ObservationIgnored private var maskKey: [UUID: MaskKey] = [:]
    @ObservationIgnored private var vectorKey: [UUID: VectorKey] = [:]

    private struct ContentKey: Equatable { var content: LayerContent; var canvas: DocCanvas }
    private struct MaskKey: Equatable { var mask: LayerMask; var transform: LayerTransform?; var canvas: DocCanvas }
    private struct VectorKey: Equatable { var mask: VectorMask; var transform: LayerTransform?; var canvas: DocCanvas }

    /// Kinds whose thumbnail is a picture of their pixels (the rest show an icon or a swatch).
    static func hasPixels(_ l: DocLayer) -> Bool {
        switch l.content {
        case .image, .paint, .text, .shape: true
        default: false
        }
    }

    /// Brings `layer`'s thumbnails up to date. Called from a `.task` keyed on the document's
    /// revision, so a newer edit cancels an older render (the short wait batches slider drags).
    func refresh(_ layer: DocLayer, in doc: DocumentModel) async {
        let d = doc.document, renderer = doc.renderer, id = layer.id
        if Self.hasPixels(layer) {
            let key = ContentKey(content: layer.content, canvas: d.canvas)
            if contentKey[id] != key {
                if content[id] != nil { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled else { return }
                let img = await Task.detached(priority: .utility) {
                    renderer.thumbnail(id, in: d, maxEdge: LayerThumbnails.maxEdge)
                }.value
                guard !Task.isCancelled else { return }
                contentKey[id] = key
                content[id] = img
            }
        }
        if let m = layer.mask {
            let key = MaskKey(mask: m, transform: layer.content.transform, canvas: d.canvas)
            if maskKey[id] != key {
                if masks[id] != nil { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled else { return }
                let scale = Self.maxEdge / CGFloat(max(d.canvas.width, d.canvas.height))
                let img = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let ci = renderer.maskImage(id, in: d, scale: scale), !ci.extent.isInfinite, !ci.extent.isEmpty else { return nil }
                    return DocumentRenderer.context.createCGImage(ci, from: ci.extent)
                }.value
                guard !Task.isCancelled else { return }
                maskKey[id] = key
                masks[id] = img
            }
        }
        if let v = layer.vectorMask {
            let key = VectorKey(mask: v, transform: layer.content.transform, canvas: d.canvas)
            if vectorKey[id] != key {
                if vectors[id] != nil { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled else { return }
                let scale = Self.maxEdge / CGFloat(max(d.canvas.width, d.canvas.height))
                let img = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let ci = renderer.vectorMaskImage(id, in: d, scale: scale), !ci.extent.isInfinite, !ci.extent.isEmpty else { return nil }
                    return DocumentRenderer.context.createCGImage(ci, from: ci.extent)
                }.value
                guard !Task.isCancelled else { return }
                vectorKey[id] = key
                vectors[id] = img
            }
        }
    }
}

/// The grey-and-white squares under transparent thumbnails.
struct Checkerboard: View {
    var cell: CGFloat = 4
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.92)))
            var p = Path()
            let cols = Int(ceil(size.width / cell)), rows = Int(ceil(size.height / cell))
            for r in 0..<rows { for c in 0..<cols where (r + c) % 2 == 1 {
                p.addRect(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell))
            } }
            ctx.fill(p, with: .color(Color(white: 0.75)))
        }
    }
}

extension RGB {
    var layerSwatch: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

extension LayerColorLabel {
    /// Photoshop's label colours (the tint behind the eye).
    var tint: Color? {
        switch self {
        case .none: nil
        case .red: Color(red: 0.78, green: 0.25, blue: 0.25)
        case .orange: Color(red: 0.85, green: 0.5, blue: 0.2)
        case .yellow: Color(red: 0.85, green: 0.75, blue: 0.25)
        case .green: Color(red: 0.35, green: 0.65, blue: 0.3)
        case .blue: Color(red: 0.3, green: 0.5, blue: 0.85)
        case .violet: Color(red: 0.6, green: 0.4, blue: 0.8)
        case .gray: Color(white: 0.55)
        }
    }
    var label: String { self == .none ? "No Color" : rawValue.capitalized }
}
