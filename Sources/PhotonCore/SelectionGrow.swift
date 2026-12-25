import Foundation

// Select ▸ Grow and Select ▸ Similar: more pixels like the ones already selected, within the Magic
// Wand's Tolerance. Grow takes the ones connected to the selection, Similar the whole picture's.

public enum SelectionGrow {
    /// Which colours are near a selected one: the selected colours, spread by the tolerance on each
    /// channel, inside the box they need.
    struct Near {
        private var lo = SIMD3<Int>(0, 0, 0), n = SIMD3<Int>(0, 0, 0)
        private var set: [Bool] = []
        private var alpha = 0...0

        /// Nil when nothing is selected.
        init?(_ img: RGBABitmap, _ sel: SelectionMatte, tolerance tol: Int) {
            var a = SIMD3<Int>(255, 255, 255), b = SIMD3<Int>(0, 0, 0), a0 = 255, a1 = 0
            let count = img.width * img.height
            img.pixels.withUnsafeBufferPointer { p in
                for i in 0..<count where sel.values[i] >= 0.5 {
                    let j = i * 4
                    for c in 0..<3 { a[c] = min(a[c], Int(p[j + c])); b[c] = max(b[c], Int(p[j + c])) }
                    a0 = min(a0, Int(p[j + 3])); a1 = max(a1, Int(p[j + 3]))
                }
            }
            guard a0 <= a1 else { return nil }
            alpha = (a0 - tol)...(a1 + tol)
            for c in 0..<3 { lo[c] = max(0, a[c] - tol); n[c] = min(255, b[c] + tol) - lo[c] + 1 }
            set = [Bool](repeating: false, count: n[0] * n[1] * n[2])
            let lo = self.lo, n = self.n
            img.pixels.withUnsafeBufferPointer { p in
                set.withUnsafeMutableBufferPointer { s in
                    for i in 0..<count where sel.values[i] >= 0.5 {
                        let j = i * 4
                        s[((Int(p[j]) - lo[0]) * n[1] + Int(p[j + 1]) - lo[1]) * n[2] + Int(p[j + 2]) - lo[2]] = true
                    }
                    guard tol > 0 else { return }
                    // spread along one channel after the other: a box of ± tol round every colour
                    for c in 0..<3 {
                        let step = c == 0 ? n[1] * n[2] : c == 1 ? n[2] : 1, len = n[c]
                        let line = UnsafeMutablePointer<Bool>.allocate(capacity: len)
                        defer { line.deallocate() }
                        for start in 0..<s.count where (start / step) % len == 0 {
                            var last = -1_000
                            for k in 0..<len { if s[start + k * step] { last = k }; line[k] = k - last <= tol }
                            last = 1_000
                            for k in stride(from: len - 1, through: 0, by: -1) {
                                if s[start + k * step] { last = k }
                                if last - k <= tol { line[k] = true }
                            }
                            for k in 0..<len { s[start + k * step] = line[k] }
                        }
                    }
                }
            }
        }

        @inline(__always) func has(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
            let j = i * 4, r = Int(p[j]) - lo[0], g = Int(p[j + 1]) - lo[1], b = Int(p[j + 2]) - lo[2]
            guard r >= 0, g >= 0, b >= 0, r < n[0], g < n[1], b < n[2], alpha.contains(Int(p[j + 3])) else { return false }
            return set[(r * n[1] + g) * n[2] + b]
        }
    }

    /// The pixels to add to `sel` (the same size as `img`); `contiguous`: Grow, else Similar.
    public static func pixels(_ img: RGBABitmap, _ sel: SelectionMatte, tolerance: Int, contiguous: Bool) -> SelectionMatte {
        let w = img.width, h = img.height
        var out = SelectionMatte(width: w, height: h)
        guard sel.width == w, sel.height == h, let near = Near(img, sel, tolerance: min(max(tolerance, 0), 255)) else { return out }
        img.pixels.withUnsafeBufferPointer { p in
            out.values.withUnsafeMutableBufferPointer { o in
                if !contiguous {
                    for i in 0..<(w * h) where near.has(p, i) { o[i] = 1 }
                    return
                }
                var stack: [Int] = []
                for i in 0..<(w * h) where sel.values[i] >= 0.5 { o[i] = 1; stack.append(i) }
                while let i = stack.popLast() {
                    let x = i % w, y = i / w
                    @inline(__always) func take(_ j: Int) { if o[j] == 0, near.has(p, j) { o[j] = 1; stack.append(j) } }
                    if x > 0 { take(i - 1) }
                    if x < w - 1 { take(i + 1) }
                    if y > 0 { take(i - w) }
                    if y < h - 1 { take(i + w) }
                }
            }
        }
        return out
    }
}

extension SmartSelectionEngine {
    /// Select ▸ Grow or Similar: `sel` with the pixels of `src` like the selected ones added. Its own
    /// soft edges stay.
    public static func grown(_ sel: Mask, contiguous: Bool, on src: RGBABitmap, tolerance: Double, antiAlias: Bool,
                             doc: PhotonDocument, renderer: DocumentRenderer) -> SelectionMatte {
        let old = bitmap(sel, doc: doc, renderer: renderer, width: src.width, height: src.height)
        var new = SelectionGrow.pixels(src, old, tolerance: Int(tolerance.rounded()), contiguous: contiguous)
        if antiAlias { new = new.antialiased() }
        for i in new.values.indices { new.values[i] = max(new.values[i], old.values[i]) }
        return new
    }
}
