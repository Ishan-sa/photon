import CoreGraphics
import Foundation

/// Where a layer has something to see. A pixel layer is as big as the canvas whatever is painted
/// on it; Photoshop goes by its pixels, so Free Transform, Align, Smart Guides and Auto-Select do too.
/// Every other kind of layer is as big as its content.
extension DocumentRenderer {
    /// The part of the layer's content (content px) that isn't fully transparent. nil: nothing is.
    public func visibleContent(of l: DocLayer, in doc: PhotonDocument) -> CGRect? {
        guard case .paint(let p) = l.content else { return CGRect(origin: .zero, size: Self.contentSize(of: l, in: doc)) }
        guard let (cg, key) = pixels(p, doc) else { return nil }
        if let hit = cache.visible(key) { return hit.isNull ? nil : hit }
        let kx = CGFloat(max(p.width, 1)) / CGFloat(cg.width), ky = CGFloat(max(p.height, 1)) / CGFloat(cg.height)
        let r = LayerRaster.visibleRect(cg).map { CGRect(x: $0.minX * kx, y: $0.minY * ky, width: $0.width * kx, height: $0.height * ky) }
        cache.setVisible(r ?? .null, key)
        return r
    }

    /// The layer's box as Free Transform shows it, turned with the layer: round its pixels; round
    /// all of its content when it's distorted or warped. nil: nothing to see, or nothing placed.
    public func transformBox(of l: DocLayer, in doc: PhotonDocument) -> TransformBox? {
        guard let t = l.content.transform else { return nil }
        let size = Self.contentSize(of: l, in: doc), full = TransformBox(layer: t, content: size)
        guard case .paint = l.content, size.width > 0, size.height > 0 else { return full }
        guard let r = visibleContent(of: l, in: doc) else { return nil }
        guard !t.isDistorted, l.content.effectiveWarp == nil else { return full }
        return TransformBox(center: full.point(CGPoint(x: r.midX / size.width - 0.5, y: r.midY / size.height - 0.5)),
                            width: full.width * Double(r.width / size.width), height: full.height * Double(r.height / size.height), rotation: full.rotation)
    }

    /// The layer's upright box on the canvas; a group's is round everything in it.
    public func visibleBounds(of l: DocLayer, in doc: PhotonDocument) -> CGRect? {
        if l.isGroup { return Self.union(l.children.compactMap { visibleBounds(of: $0, in: doc) }) }
        guard case .paint(let p) = l.content else { return doc.bounds(of: l) }
        guard let b = transformBox(of: l, in: doc) else { return nil }
        guard !p.transform.isDistorted, l.content.effectiveWarp == nil else { return doc.bounds(of: l) }
        let c = b.corners, xs = c.map(\.x), ys = c.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    public func visibleBounds(of ids: [UUID], in doc: PhotonDocument) -> CGRect? {
        Self.union(ids.compactMap { doc.layer($0).flatMap { visibleBounds(of: $0, in: doc) } })
    }

    /// Whether the layer shows anything at a point of its content (Auto-Select).
    public func isVisible(_ l: DocLayer, at q: CGPoint, in doc: PhotonDocument) -> Bool {
        guard case .paint(let p) = l.content else { return true }
        guard let (cg, _) = pixels(p, doc) else { return false }
        let x = Int(q.x / CGFloat(max(p.width, 1)) * CGFloat(cg.width)), y = Int(q.y / CGFloat(max(p.height, 1)) * CGFloat(cg.height))
        guard let one = cg.cropping(to: CGRect(x: min(max(x, 0), cg.width - 1), y: min(max(y, 0), cg.height - 1), width: 1, height: 1)) else { return false }
        return LayerRaster.visibleRect(one) != nil
    }

    private static func union(_ rs: [CGRect]) -> CGRect? { rs.dropFirst().reduce(rs.first) { $0?.union($1) } }

    /// A pixel layer's picture at full size (smaller past 64 megapixels). nil while it's empty.
    private func pixels(_ p: PaintContent, _ doc: PhotonDocument) -> (CGImage, Int)? {
        guard !p.items.isEmpty || p.bitmapAssetID != nil else { return nil }
        let w = Double(max(p.width, 1)), h = Double(max(p.height, 1)), k = min(1, (64_000_000 / (w * h)).squareRoot())
        let pw = max(1, Int((w * k).rounded(.up))), ph = max(1, Int((h * k).rounded(.up))), format = doc.canvas.pixelFormat
        guard let cg = paintPicture(p, w: pw, h: ph, format: format) else { return nil }
        return (cg, Self.paintKey("visible", p, p.items[...], pw, ph, format))
    }
}

extension LayerRaster {
    /// The pixels (top-left origin) that aren't fully transparent.
    static func visibleRect(_ cg: CGImage) -> CGRect? {
        let w = cg.width, h = cg.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: gray, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        c.setBlendMode(.copy)
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = c.data else { return nil }
        let row = c.bytesPerRow, px = data.assumingMemoryBound(to: UInt8.self)
        // memory row 0 is the top one
        func first(_ y: Int, _ end: Int) -> Int? { let p = px + y * row; var x = 0; while x < end { if p[x] != 0 { return x }; x += 1 }; return nil }
        func last(_ y: Int, _ from: Int) -> Int? { let p = px + y * row; var x = w - 1; while x > from { if p[x] != 0 { return x }; x -= 1 }; return nil }
        guard let top = (0..<h).first(where: { first($0, w) != nil }), let bottom = (top..<h).last(where: { first($0, w) != nil }) else { return nil }
        var minX = w, maxX = -1
        for y in top...bottom {
            if let x = first(y, minX) { minX = x }
            if let x = last(y, maxX) { maxX = x }
        }
        return CGRect(x: minX, y: top, width: maxX - minX + 1, height: bottom - top + 1)
    }
}
