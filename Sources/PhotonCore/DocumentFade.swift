import CoreGraphics
import CoreImage
import Foundation

// Edit ▸ Fade… (⇧⌘F): right after a filter, a paint stroke, a fill or an Image ▸ Adjustments
// command, blends its result over the state before it at an Opacity and in a Mode, as Photoshop.
//
// Photon keeps those edits as separate things, so the fade is stored on them rather than baked:
// - a stroke, fill or gradient on a pixel layer (a `PaintItem`) gets a `PaintFade`: the item is
//   drawn, then blended over the layer as it was just before it (Normal mixes the two, so a faded
//   eraser stroke half-erases; the other modes blend the result onto the earlier pixels);
// - a filter (a smart filter on the layer) gets its own Blending Options (Mode, Opacity), which is
//   exactly the fade of the filtered pixels over the unfiltered ones;
// - an Image ▸ Adjustments command (a new adjustment layer) gets the layer's Opacity and Mode.

/// A faded paint item's Opacity (0…1) and Mode.
public struct PaintFade: Codable, Equatable, Hashable, Sendable {
    public var opacity: Double
    public var mode: BlendMode
    public init(opacity: Double, mode: BlendMode = .normal) { self.opacity = opacity; self.mode = mode }
}

extension PaintItem {
    /// The item's Edit ▸ Fade, if any.
    public var fade: PaintFade? {
        get {
            switch self {
            case .stroke(let s): s.fade
            case .fill(let f): f.fade
            case .gradient(let g): g.fade
            }
        }
        set {
            switch self {
            case .stroke(var s): s.fade = newValue; self = .stroke(s)
            case .fill(var f): f.fade = newValue; self = .fill(f)
            case .gradient(var g): g.fade = newValue; self = .gradient(g)
            }
        }
    }
}

public enum DocumentFade {
    /// What Fade would act on.
    public enum Target: Equatable, Sendable {
        /// The last paint item (stroke, fill, gradient) of a pixel layer.
        case paint(layer: UUID, item: Int)
        /// The last smart filter of a layer.
        case filter(layer: UUID, index: Int)
        /// A new adjustment layer (Image ▸ Adjustments).
        case adjustment(layer: UUID)

        public var layer: UUID {
            switch self {
            case .paint(let l, _), .filter(let l, _), .adjustment(let l): l
            }
        }
    }

    /// What the change from `before` to `after` (the last History step) can fade, if anything:
    /// exactly one layer gained a paint item or a smart filter, or one adjustment layer was added
    /// (`adjustmentLayers`: when it came from Image ▸ Adjustments). A Fade itself can't be faded.
    public static func target(before: PhotonDocument, after: PhotonDocument, adjustmentLayers: Bool = true) -> Target? {
        let old = Dictionary(before.allLayers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let new = after.allLayers
        let added = new.filter { old[$0.id] == nil }
        let changed = new.filter { l in old[l.id].map { $0 != l } ?? false }
        guard before.canvas == after.canvas else { return nil }
        if added.isEmpty, changed.count == 1, let a = changed.first, let b = old[a.id] {
            // a pixel layer with one more item and nothing else different
            if case .paint(let pa) = a.content, case .paint(let pb) = b.content, pa.items.count == pb.items.count + 1,
               Array(pa.items.prefix(pb.items.count)) == pb.items, pa.bitmapAssetID == pb.bitmapAssetID,
               pa.width == pb.width, pa.height == pb.height, pa.transform == pb.transform, pa.items.last?.fade == nil {
                var x = a; x.content = b.content
                if x == b { return .paint(layer: a.id, item: pa.items.count - 1) }
            }
            // one more smart filter
            if a.filters.count == b.filters.count + 1, Array(a.filters.prefix(b.filters.count)) == b.filters,
               let f = a.filters.last, f.opacity >= 1, f.blend == .normal {
                var x = a; x.filters = b.filters; x.filterMask = b.filterMask
                if x == b { return .filter(layer: a.id, index: a.filters.count - 1) }
            }
            return nil
        }
        // a fill or stroke that made its own pixel layer (on the Background, a smart object…)
        if added.count == 1, changed.isEmpty, let a = added.first {
            if case .paint(let p) = a.content, p.items.count == 1, p.bitmapAssetID == nil, p.items[0].fade == nil {
                return .paint(layer: a.id, item: 0)
            }
            if adjustmentLayers, case .adjustment = a.content, a.opacity >= 1, a.blend == .normal {
                return .adjustment(layer: a.id)
            }
        }
        return nil
    }

    /// Fades `target` to `opacity` (0…1) in `mode`.
    public static func apply(_ target: Target, opacity: Double, mode: BlendMode, to doc: inout PhotonDocument) {
        let o = min(max(opacity, 0), 1)
        switch target {
        case .paint(let id, let i):
            doc.update(id) { l in
                guard case .paint(var p) = l.content, p.items.indices.contains(i) else { return }
                p.items[i].fade = o >= 1 && mode == .normal ? nil : PaintFade(opacity: o, mode: mode)
                l.content = .paint(p)
            }
        case .filter(let id, let i):
            doc.update(id) { l in
                guard l.filters.indices.contains(i) else { return }
                l.filters[i].opacity = o
                l.filters[i].blend = mode
            }
        case .adjustment(let id):
            doc.update(id) { l in l.opacity = o; l.blend = mode }
        }
    }

    // MARK: Drawing a faded paint item

    /// `ctx` (holding a paint item just drawn over `before`) becomes the item faded: Normal mixes
    /// the two at the opacity; any other mode blends the result onto `before` at the opacity.
    /// Works on the bitmap's own (gamma-encoded, premultiplied) numbers, as the compositor does.
    static func fade(_ ctx: CGContext, before: CGImage, _ f: PaintFade, lab: Bool = false) {
        guard let after = ctx.makeImage() else { return }
        let w = ctx.width, h = ctx.height
        let ext = CGRect(x: 0, y: 0, width: w, height: h)
        let b = CIImage(cgImage: before, options: [.colorSpace: NSNull()])
        let a = CIImage(cgImage: after, options: [.colorSpace: NSNull()])
        let o = min(max(f.opacity, 0), 1)
        write(f.mode == .normal ? DocKernels.mix(b, a, mask: nil, opacity: o, extent: ext)
            : DocKernels.blend(a, onto: b, mode: f.mode, opacity: o, lab: lab, extent: ext), into: ctx)
    }

    /// `out` (numbers, premultiplied) as `ctx`'s pixels.
    static func write(_ out: CIImage, into ctx: CGContext) {
        guard let data = ctx.data else { return }
        let w = ctx.width, h = ctx.height
        let ext = CGRect(x: 0, y: 0, width: w, height: h)
        if DocumentPixels.isHalfFloat(ctx) {          // 16-bit / wide documents (DocumentPixels.swift)
            DocumentRenderer.context.render(out.cropped(to: ext), toBitmap: data, rowBytes: ctx.bytesPerRow, bounds: ext,
                                            format: .RGBAh, colorSpace: nil)
            return
        }
        guard ctx.bitsPerComponent == 8, ctx.bitsPerPixel == 32 else { return }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(out.cropped(to: ext), toBitmap: &buf, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: nil)
        let dst = data.assumingMemoryBound(to: UInt8.self)
        buf.withUnsafeBufferPointer { src in
            for y in 0..<h { memcpy(dst + y * ctx.bytesPerRow, src.baseAddress! + y * w * 4, w * 4) }
        }
    }
}
