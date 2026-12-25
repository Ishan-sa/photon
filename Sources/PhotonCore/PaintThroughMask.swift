import CoreGraphics
import Foundation

// Paint through a 16-bit selection, or a stroke's own 16-bit coverage (in a 16 bits/channel
// document). Core Graphics clips with 8-bit masks only: it ignores a 16-bit one and paints
// everywhere. So the item is drawn whole, and what was there before comes back as much as the mask
// leaves out, which is the same sum.

extension PaintItem {
    /// The same item everywhere, with nothing done to it afterwards.
    fileprivate var everywhere: PaintItem {
        var i = self
        i.fade = nil; i.setExact(nil)
        switch i {
        case .stroke(var s): s.clip = nil; return .stroke(s)
        case .fill(var f): f.area = Mask(base: 1); return .fill(f)
        case .gradient(var g): g.area = nil; return .gradient(g)
        }
    }
    /// Dissolve picks whole pixels by their coverage, so the mask has to be part of it.
    fileprivate var dissolves: Bool {
        switch self {
        case .stroke(let s): s.mode == .dissolve
        case .fill(let f): f.how == .blend(.dissolve)
        case .gradient(let g): g.how == .blend(.dissolve)
        }
    }
}

extension PaintRaster {
    /// A 16-bit mask as Core Graphics can clip with it.
    static func eightBit(_ m: CGImage) -> CGImage? {
        guard m.bitsPerComponent > 8 else { return m }
        guard let c = LayerRaster.grayContext(m.width, m.height) else { return nil }
        c.interpolationQuality = .none
        c.draw(m, in: CGRect(x: 0, y: 0, width: m.width, height: m.height))
        return c.makeImage()
    }

    /// One white pixel: a mask that lets everything through.
    static let white: CGImage? = {
        guard let c = LayerRaster.grayContext(1, 1) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return c.makeImage()
    }()

    /// Draws `item` through its 16-bit mask `m`. false: this can't, clip with 8 bits of it.
    /// `paint` draws an item on `ctx`, given the picture of any mask it has.
    static func through(_ m: CGImage, _ item: PaintItem, in ctx: CGContext, w: Int, h: Int, paint: (PaintItem, @escaping (Mask) -> CGImage?) -> Void) -> Bool {
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        guard !item.dissolves, ctx.width == w, ctx.height == h, let white else { return false }
        // what it can change
        var part = full
        if case .stroke(let s) = item { part = box(s, W: CGFloat(w), H: CGFloat(h)).intersection(full) }
        return mix(full, m, part: part, in: ctx) { paint(item.everywhere) { _ in white } }
    }

    /// Runs `paint`, which draws on `ctx` as if nothing held it back, then brings back what was there as much
    /// as `m`, a 16-bit grey picture lying on `box`, leaves out. Only `part` of the box changes (whole px, y up).
    /// false: this can't, and nothing was drawn.
    static func mix(_ box: CGRect, _ m: CGImage, part: CGRect? = nil, in ctx: CGContext, paint: () -> Void) -> Bool {
        let part = (part ?? box).intersection(box)
        guard let px = WorkingPixels(ctx), px.half, box.minX >= 0, box.minY >= 0, box.maxX <= CGFloat(px.width), box.maxY <= CGFloat(px.height),
              m.width == Int(box.width), m.height == Int(box.height), m.bitsPerPixel == 16, m.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little,
              let held = m.dataProvider?.data, let bytes = CFDataGetBytePtr(held), CFDataGetLength(held) >= m.bytesPerRow * (m.height - 1) + m.width * 2 else { return false }
        guard !part.isEmpty else { return true }
        // the pointers below are into these
        let before = MappedBytes()
        defer { withExtendedLifetime((held, before)) {} }
        // px of `ctx` from its top left; the mask's own are `left` and `above` less
        let left = Int(box.minX), above = px.height - Int(box.maxY), x0 = Int(part.minX), x1 = Int(part.maxX)
        var top = px.height - Int(part.maxY), bottom = px.height - Int(part.minY)
        nonisolated(unsafe) let mask = UnsafeRawPointer(bytes)
        let maskRow = m.bytesPerRow
        @Sendable func row(_ y: Int) -> UnsafePointer<UInt16> { (mask + (y - above) * maskRow).assumingMemoryBound(to: UInt16.self) - left }
        func empty(_ y: Int) -> Bool { let r = row(y); return !(x0..<x1).contains { r[$0] > 0 } }
        while top < bottom, empty(top) { top += 1 }
        while bottom > top, empty(bottom - 1) { bottom -= 1 }
        guard top < bottom else { return true }

        let wide = (x1 - x0) * 8, first = top, n = bottom - top, step = 32, stride = px.row, bands = (n + step - 1) / step
        before.resize(to: wide * n)
        guard let was = before.base else { return false }
        nonisolated(unsafe) let to = px.base + x0 * 8, from = UnsafeMutableRawPointer(was)
        ctx.flush()
        DispatchQueue.concurrentPerform(iterations: bands) { i in
            for k in (i * step)..<min((i + 1) * step, n) { memcpy(from + k * wide, to + (first + k) * stride, wide) }
        }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: x0, y: px.height - bottom, width: x1 - x0, height: n))
        paint()
        ctx.restoreGState()
        ctx.flush()

        DispatchQueue.concurrentPerform(iterations: bands) { i in
            for k in (i * step)..<min((i + 1) * step, n) {
                let new = (to + (first + k) * stride).assumingMemoryBound(to: SIMD4<Float16>.self), old = (from + k * wide).assumingMemoryBound(to: SIMD4<Float16>.self)
                let r = row(first + k) + x0
                for x in 0..<(x1 - x0) where r[x] < 65535 {
                    if r[x] == 0 { new[x] = old[x]; continue }
                    let o = SIMD4<Float>(old[x])
                    new[x] = SIMD4<Float16>(o + (SIMD4<Float>(new[x]) - o) * (Float(r[x]) / 65535))
                }
            }
        }
        return true
    }
}
