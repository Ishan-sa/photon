import CoreGraphics
import Foundation

// Paint through a 16-bit selection (a 16 bits/channel document's). Core Graphics clips with 8-bit
// masks only: it ignores a 16-bit one and paints everywhere. So the item is drawn whole, and what
// was there before comes back as much as the mask leaves out, which is the same sum.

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

    /// Draws `item` through its 16-bit mask `m`. false: this can't, clip with 8 bits of it.
    /// `paint` draws an item on `ctx`, given the picture of any mask it has.
    static func through(_ m: CGImage, _ item: PaintItem, in ctx: CGContext, w: Int, h: Int, paint: (PaintItem, @escaping (Mask) -> CGImage?) -> Void) -> Bool {
        guard !item.dissolves, let px = WorkingPixels(ctx), px.half, px.width == w, px.height == h,
              m.width == w, m.height == h, m.bitsPerPixel == 16, m.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little,
              let held = m.dataProvider?.data, let bytes = CFDataGetBytePtr(held), CFDataGetLength(held) >= m.bytesPerRow * h,
              let white = LayerRaster.grayContext(1, 1) else { return false }
        white.setFillColor(gray: 1, alpha: 1)
        white.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let everywhere = white.makeImage() else { return false }
        func row(_ y: Int) -> UnsafePointer<UInt16> { UnsafeRawPointer(bytes + y * m.bytesPerRow).assumingMemoryBound(to: UInt16.self) }

        // the pointers below are into these
        let before = MappedBytes()
        defer { withExtendedLifetime((held, before)) {} }
        // the rows it can change, top first
        var top = 0, bottom = h
        if case .stroke(let s) = item {
            let b = box(s, W: CGFloat(w), H: CGFloat(h)).intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard !b.isEmpty else { return true }
            top = h - Int(b.maxY); bottom = h - Int(b.minY)
        }
        func empty(_ y: Int) -> Bool { let r = row(y); return !(0..<w).contains { r[$0] > 0 } }
        while top < bottom, empty(top) { top += 1 }
        while bottom > top, empty(bottom - 1) { bottom -= 1 }
        guard top < bottom else { return true }

        let length = px.row * (bottom - top)
        before.resize(to: length)
        guard let was = before.base else { return false }
        ctx.flush()
        memcpy(was, px.base + top * px.row, length)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: h - bottom, width: w, height: bottom - top))
        paint(item.everywhere) { _ in everywhere }
        ctx.restoreGState()
        ctx.flush()

        nonisolated(unsafe) let to = px.base, from = UnsafeMutableRawPointer(was), mask = bytes
        let stride = px.row, maskRow = m.bytesPerRow, first = top, n = bottom - top, step = 32
        DispatchQueue.concurrentPerform(iterations: (n + step - 1) / step) { i in
            for k in (i * step)..<min((i + 1) * step, n) {
                let y = first + k
                let new = (to + y * stride).assumingMemoryBound(to: Float16.self), old = (from + k * stride).assumingMemoryBound(to: Float16.self)
                let r = UnsafeRawPointer(mask + y * maskRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w where r[x] < 65535 {
                    let a = Float(r[x]) / 65535
                    for c in (x * 4)..<(x * 4 + 4) {
                        let o = Float(old[c])
                        new[c] = r[x] == 0 ? old[c] : Float16(o + (Float(new[c]) - o) * a)
                    }
                }
            }
        }
        return true
    }
}
