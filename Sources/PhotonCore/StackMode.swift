import Accelerate
import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// Layer ▸ Smart Objects ▸ Stack Mode: a smart object made of several layers shows a statistic of them,
// pixel by pixel and channel by channel, instead of the layers on top of each other. Only layers that
// aren't transparent at a pixel count there.
//
// - What counts as a layer: each visible top-level layer of the smart object's document, drawn on its
//   own. A clipping group and a group count as one picture; an adjustment or hidden layer isn't one.
// - The statistic is worked out at full size on the document's own numbers (a smaller picture's median
//   isn't the median made smaller), then scaled to what the view needs.
// - Layers are kept in a memory-mapped temporary file and read a row at a time, so a deep stack needs
//   disk space rather than memory.
//
// Values are 0…1. Maximum, Minimum, Mean, Median, Range and Summation (cut off at white) are written as
// they are. Photoshop shows the other five, cut to 0…1, through sRGB's curve: variance and standard
// deviation of (n − 1), skewness Σ(v−m)³ / ((n−1)·s³), kurtosis Σ(v−m)⁴ / ((n−1)·s⁴), entropy −Σ p·log₂ p
// in bits; all five are 0 where the layers are the same. A 32 Bits/Channel document keeps the plain number.

public enum StackMode: String, Codable, CaseIterable, Sendable {
    case entropy, kurtosis, maximum, mean, median, minimum, range, skewness, standardDeviation, summation, variance

    public var label: String { self == .standardDeviation ? "Standard Deviation" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The commands' spelling: standard-deviation.
    public var cliName: String { self == .standardDeviation ? "standard-deviation" : rawValue }

    /// The five Photoshop writes through sRGB's curve.
    var isStatistic: Bool { [.entropy, .kurtosis, .skewness, .standardDeviation, .variance].contains(self) }

    /// From a command's words: "median", "standard deviation", "standard-deviation".
    public static func named(_ s: String) -> StackMode? {
        func plain(_ t: String) -> String { t.lowercased().filter(\.isLetter) }
        let k = plain(s)
        return allCases.first { plain($0.rawValue) == k } ?? (k == "stddev" ? .standardDeviation : nil)
    }
}

// MARK: - Working it out

enum StackMath {
    /// One channel of one pixel in the layers, bottom first; nil where a layer is transparent.
    static func value(_ mode: StackMode, _ v: [Double?], bits: Int = 32) -> Double {
        let px = v.map { x in [Float](repeating: Float(x ?? 0), count: 3) + [x == nil ? 0 : 1] }
        let store = px.map { p in p.withUnsafeBytes { Data($0) as NSData } }
        var out = [Float](repeating: 0, count: 4)
        out.withUnsafeMutableBytes { run(mode, layers: store.map(\.bytes), width: 1, height: 1, bits: 32, plain: bits == 32, out: $0.baseAddress!) }
        withExtendedLifetime(store) {}
        return Double(out[0])
    }

    /// The pairs to put in order, one after another, to sort `n` values (Batcher's odd-even merge).
    static func network(_ n: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = [], p = 1
        while p < n {
            var k = p
            while k >= 1 {
                for j in stride(from: k % p, to: n - k, by: 2 * k) {
                    for i in 0..<min(k, n - j - k) where (i + j) / (2 * p) == (i + j + k) / (2 * p) { out.append((i + j, i + j + k)) }
                }
                k /= 2
            }
            p *= 2
        }
        return out
    }

    /// `layers`: unpremultiplied RGBA rasters at `bits` (32: floats), rows top first. `out` gets a
    /// premultiplied one, as opaque as the most opaque layer. `plain`: no curve and nothing cut off.
    static func run(_ mode: StackMode, layers: [UnsafeRawPointer], width w: Int, height h: Int, bits: Int, plain: Bool, out: UnsafeMutableRawPointer) {
        let n = layers.count
        guard n > 0, w > 0, h > 0 else { return }
        let row = w * 4 * bits / 8, band = max(1, min(32, 1 + 200_000 / w))
        let sorts = mode == .median || mode == .entropy ? network(n) : []
        // what a value's k-th appearance adds to Σ k·log₂k
        func klog(_ k: Int) -> Double { k < 2 ? 0 : Double(k) * log2(Double(k)) }
        let steps: [Float] = (0...n).map { k in k < 2 ? 0 : Float(klog(k) - klog(k - 1)) }
        struct Job: @unchecked Sendable { let layers: [UnsafeRawPointer], out: UnsafeMutableRawPointer }
        let job = Job(layers: layers, out: out)
        DispatchQueue.concurrentPerform(iterations: (h + band - 1) / band) { b in
            let s = Scratch(width: w, layers: n)
            for y in (b * band)..<min(h, (b + 1) * band) {
                s.row(mode, job.layers.map { $0 + y * row }, bits: bits, plain: plain, network: sorts, steps: steps, out: job.out + y * row)
            }
        }
    }

    /// One thread's rows of floats.
    private final class Scratch {
        let w: Int, n: Int
        private let block: UnsafeMutablePointer<Float>
        private let len: vDSP_Length
        /// Each layer's channel, and one row to spare for sorting.
        private var v: [UnsafeMutablePointer<Float>]
        /// 1 where the layer counts.
        private let m: [UnsafeMutablePointer<Float>]
        private let count, alpha, low, high, sum, mean, sd, acc, t, u: UnsafeMutablePointer<Float>
        /// Bigger than any value: where a transparent layer goes when sorted.
        private static let far: Float = 1e30

        init(width: Int, layers: Int) {
            w = width; n = layers; len = vDSP_Length(width)
            let rows = 2 * layers + 11
            block = .allocate(capacity: rows * width)
            block.initialize(repeating: 0, count: rows * width)
            let all = (0..<rows).map { [block] in block + $0 * width }
            v = Array(all[0...layers]); m = Array(all[(layers + 1)...(2 * layers)])
            let r = 2 * layers + 1
            count = all[r]; alpha = all[r + 1]; low = all[r + 2]; high = all[r + 3]; sum = all[r + 4]
            mean = all[r + 5]; sd = all[r + 6]; acc = all[r + 7]; t = all[r + 8]; u = all[r + 9]
        }
        deinit { block.deallocate() }

        private func load(_ p: UnsafeRawPointer, _ c: Int, bits: Int, _ to: UnsafeMutablePointer<Float>) {
            switch bits {
            case 8:
                var k = Float(1) / 255
                vDSP_vfltu8(p.assumingMemoryBound(to: UInt8.self) + c, 4, to, 1, len); vDSP_vsmul(to, 1, &k, to, 1, len)
            case 16:
                var k = Float(1) / 65535
                vDSP_vfltu16(p.assumingMemoryBound(to: UInt16.self) + c, 4, to, 1, len); vDSP_vsmul(to, 1, &k, to, 1, len)
            default:
                var k = Float(1)
                vDSP_vsmul(p.assumingMemoryBound(to: Float.self) + c, 4, &k, to, 1, len)
            }
        }

        private func store(_ from: UnsafeMutablePointer<Float>, _ c: Int, bits: Int, _ p: UnsafeMutableRawPointer) {
            var lo = Float(0), hi = Float(1)
            switch bits {
            case 8:
                var k = Float(255)
                vDSP_vclip(from, 1, &lo, &hi, t, 1, len); vDSP_vsmul(t, 1, &k, t, 1, len)
                vDSP_vfixru8(t, 1, p.assumingMemoryBound(to: UInt8.self) + c, 4, len)
            case 16:
                var k = Float(65535)
                vDSP_vclip(from, 1, &lo, &hi, t, 1, len); vDSP_vsmul(t, 1, &k, t, 1, len)
                vDSP_vfixru16(t, 1, p.assumingMemoryBound(to: UInt16.self) + c, 4, len)
            default:
                vDSP_vsmul(from, 1, &hi, p.assumingMemoryBound(to: Float.self) + c, 4, len)
            }
        }

        /// The layers' values with the transparent ones moved out to `far` × `side`.
        private func pushOut(_ l: Int, _ side: Float, _ to: UnsafeMutablePointer<Float>) {
            var f = -side * Self.far, g = side * Self.far
            vDSP_vsmsa(m[l], 1, &f, &g, t, 1, len)                    // 0 where it counts
            vDSP_vadd(v[l], 1, t, 1, to, 1, len)
        }

        func row(_ mode: StackMode, _ src: [UnsafeRawPointer], bits: Int, plain: Bool, network: [(Int, Int)], steps: [Float], out: UnsafeMutableRawPointer) {
            var zero = Float(0), one = Float(1), much = Float(1e9)
            vDSP_vclr(count, 1, len); vDSP_vclr(alpha, 1, len)
            for l in 0..<n {
                load(src[l], 3, bits: bits, m[l])
                vDSP_vmax(alpha, 1, m[l], 1, alpha, 1, len)
                vDSP_vsmul(m[l], 1, &much, m[l], 1, len); vDSP_vclip(m[l], 1, &zero, &one, m[l], 1, len)
                vDSP_vadd(count, 1, m[l], 1, count, 1, len)
            }
            for c in 0..<3 {
                for l in 0..<n { load(src[l], c, bits: bits, v[l]); vDSP_vmul(v[l], 1, m[l], 1, v[l], 1, len) }
                channel(mode, network, steps)
                if mode.isStatistic, !plain {
                    vDSP_vclip(acc, 1, &zero, &one, acc, 1, len)
                    curve(acc)
                }
                if mode == .summation, !plain { vDSP_vclip(acc, 1, &zero, &one, acc, 1, len) }
                vDSP_vmul(acc, 1, alpha, 1, acc, 1, len)
                store(acc, c, bits: bits, out)
            }
            store(alpha, 3, bits: bits, out)
        }

        /// Light to sRGB's numbers.
        private func curve(_ x: UnsafeMutablePointer<Float>) {
            var e = [Float](repeating: 1 / 2.4, count: w), k = Int32(w)
            vvpowf(t, &e, x, &k)
            for i in 0..<w { x[i] = x[i] <= 0.0031308 ? 12.92 * x[i] : 1.055 * t[i] - 0.055 }
        }

        /// The channel's statistic, in `acc`; 0 where no layer counts.
        private func channel(_ mode: StackMode, _ network: [(Int, Int)], _ steps: [Float]) {
            var one = Float(1), most = Float.greatestFiniteMagnitude
            switch mode {
            case .summation, .mean:
                total()
                if mode == .summation { vDSP_vsmul(sum, 1, &one, acc, 1, len) } else { vDSP_vsmul(mean, 1, &one, acc, 1, len) }
            case .maximum, .minimum, .range:
                ends()
                switch mode {
                case .maximum: vDSP_vsmul(high, 1, &one, acc, 1, len)
                case .minimum: vDSP_vsmul(low, 1, &one, acc, 1, len)
                default: vDSP_vsub(low, 1, high, 1, acc, 1, len)
                }
                blank()
            case .median, .entropy:
                for l in 0..<n { pushOut(l, 1, v[l]) }
                for (a, b) in network {                                // the smaller into the spare row, which takes a's place
                    vDSP_vmin(v[a], 1, v[b], 1, v[n], 1, len); vDSP_vmax(v[a], 1, v[b], 1, v[b], 1, len)
                    v.swapAt(a, n)
                }
                if mode == .median {
                    for x in 0..<w {
                        let k = Int(count[x])
                        acc[x] = k == 0 ? 0 : (v[(k - 1) / 2][x] + v[k / 2][x]) / 2
                    }
                } else {
                    for x in 0..<w {
                        let k = Int(count[x])
                        guard k > 1 else { acc[x] = 0; continue }
                        var run = 1, e: Float = 0, last = v[0][x]
                        for l in 1..<k {
                            let here = v[l][x]
                            run = here == last ? run + 1 : 1
                            e += steps[run]; last = here
                        }
                        acc[x] = max(0, log2f(Float(k)) - e / Float(k))
                    }
                }
            case .variance, .standardDeviation, .skewness, .kurtosis:
                ends(); total()
                spread()                                                // Σ(v−m)² in acc
                var lo = Float(1)
                var minus = Float(-1)
                vDSP_vsadd(count, 1, &minus, u, 1, len); vDSP_vclip(u, 1, &lo, &most, u, 1, len)      // n − 1, never 0
                vDSP_vdiv(u, 1, acc, 1, acc, 1, len)
                if mode != .variance { var k = Int32(w); vvsqrtf(sd, acc, &k) }
                if mode == .standardDeviation { vDSP_vsmul(sd, 1, &one, acc, 1, len) }
                if mode == .skewness || mode == .kurtosis {
                    // on (v−m)/s, so that small differences don't vanish in the powers
                    for x in 0..<w where sd[x] == 0 { sd[x] = 1 }
                    vDSP_vclr(acc, 1, len)
                    for l in 0..<n {
                        vDSP_vsub(mean, 1, v[l], 1, t, 1, len); vDSP_vmul(t, 1, m[l], 1, t, 1, len); vDSP_vdiv(sd, 1, t, 1, t, 1, len)
                        vDSP_vsq(t, 1, v[l], 1, len)
                        if mode == .skewness { vDSP_vma(v[l], 1, t, 1, acc, 1, acc, 1, len) } else { vDSP_vma(v[l], 1, v[l], 1, acc, 1, acc, 1, len) }
                    }
                    vDSP_vdiv(u, 1, acc, 1, acc, 1, len)
                }
                // the same everywhere is exactly 0, whatever the mean's last digit
                for x in 0..<w where !(high[x] > low[x]) { acc[x] = 0 }
            }
        }

        /// `sum` and `mean`.
        private func total() {
            var one = Float(1), most = Float.greatestFiniteMagnitude
            vDSP_vclr(sum, 1, len)
            for l in 0..<n { vDSP_vadd(sum, 1, v[l], 1, sum, 1, len) }
            vDSP_vclip(count, 1, &one, &most, t, 1, len)
            vDSP_vdiv(t, 1, sum, 1, mean, 1, len)
        }

        /// `low` and `high`.
        private func ends() {
            pushOut(0, 1, low); pushOut(0, -1, high)
            for l in 1..<max(n, 1) {
                pushOut(l, 1, u); vDSP_vmin(low, 1, u, 1, low, 1, len)
                pushOut(l, -1, u); vDSP_vmax(high, 1, u, 1, high, 1, len)
            }
        }

        private func spread() {
            vDSP_vclr(acc, 1, len)
            for l in 0..<n {
                vDSP_vsub(mean, 1, v[l], 1, t, 1, len); vDSP_vmul(t, 1, m[l], 1, t, 1, len)
                vDSP_vma(t, 1, t, 1, acc, 1, acc, 1, len)
            }
        }

        private func blank() { for x in 0..<w where count[x] == 0 { acc[x] = 0 } }
    }
}

// MARK: - Rasters on disk

/// Bytes in a memory-mapped file: the system writes them out when memory is short and drops them when it
/// wants them back.
final class MappedFile: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
    let count: Int

    private init(_ fd: Int32, count: Int, write: Bool) throws {
        guard count > 0, let p = mmap(nil, count, write ? PROT_READ | PROT_WRITE : PROT_READ, MAP_SHARED, fd, 0), p != MAP_FAILED else { throw CocoaError(.fileReadUnknown) }
        base = p; self.count = count
    }
    deinit { munmap(base, count) }

    /// A new file of `count` zero bytes. Without a name it's gone when the mapping is.
    static func make(_ count: Int, at url: URL? = nil) throws -> MappedFile {
        let u = url ?? FileManager.default.temporaryDirectory.appendingPathComponent("photon-stack-\(UUID().uuidString)")
        let fd = Darwin.open(u.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd); if url == nil { unlink(u.path) } }
        // the room has to be there now: running out while writing to a mapping would end the app
        var want = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(count), fst_bytesalloc: 0)
        guard fcntl(fd, F_PREALLOCATE, &want) != -1, ftruncate(fd, off_t(count)) == 0 else {
            if url != nil { unlink(u.path) }
            throw CocoaError(.fileWriteOutOfSpace)
        }
        return try MappedFile(fd, count: count, write: true)
    }

    /// An existing file of exactly `count` bytes.
    static func open(_ url: URL, count: Int) -> MappedFile? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size == off_t(count) else { return nil }
        return try? MappedFile(fd, count: count, write: false)
    }

    /// Part of it as data that keeps the mapping alive.
    func data(_ from: Int, _ n: Int) -> CFData {
        Data(bytesNoCopy: base + from, count: n, deallocator: .custom { _, _ in withExtendedLifetime(self) {} }) as CFData
    }
}

// MARK: - A document's layers as a stack

public enum LayerStack {
    /// The pictures a document's stack is made of, bottom first: each a layer with what is clipped to it.
    public static func pictures(_ doc: PhotonDocument) -> [Set<UUID>] {
        var out: [Set<UUID>] = [], base: Bool? = nil
        for l in doc.layers {
            if l.clipped, let shown = base {
                if shown { out[out.count - 1].insert(l.id) }
                continue
            }
            var picture = l.visible
            if case .adjustment = l.content { picture = false }
            base = picture
            if picture { out.append([l.id]) }
        }
        return out
    }

    /// How many bytes a result takes: one raster, or a CMYK document's two.
    private static func size(_ c: DocCanvas) -> (plane: Int, planes: Int) { (c.width * c.height * 4 * c.bitDepth / 8, c.isCMYK ? 2 : 1) }

    /// The statistic of `doc`'s layers at full size, as raw rasters one after another.
    static func compute(_ mode: StackMode, _ doc: PhotonDocument, renderer: DocumentRenderer, into out: MappedFile) throws {
        let c = doc.canvas, w = c.width, h = c.height, (bytes, planes) = size(c), pics = pictures(doc)
        guard !pics.isEmpty else { return }                              // nothing visible: transparent
        let store = try MappedFile.make(bytes * planes * pics.count)
        for (i, ids) in pics.enumerated() {
            try autoreleasepool {
                let img = renderer.render(doc, layers: ids, scale: 1)
                let rasters: [CGImage?]
                if c.hasPlanes {
                    let inks = img.carriedInk ?? img.ink(as: c.colorSpace.ink ?? .working)
                    let b = inks.bitmap(bits: 16)
                    rasters = planes == 2 ? [b?.cmy, b?.k] : [b?.cmy]
                } else {
                    rasters = [DocumentPixels.cgImage(img, DocPixelFormat(space: c.colorSpace, bits: c.bitDepth == 32 ? 32 : 16))]
                }
                for (p, cg) in rasters.enumerated() {
                    guard let cg, cg.width == w, cg.height == h, keep(cg, bits: c.bitDepth, to: store.base + (i * planes + p) * bytes) else {
                        throw DocumentError.unreadable(renderer.package.directory, "a layer of the stack couldn't be drawn")
                    }
                }
            }
            renderer.invalidate()                                        // one developed photo at a time
        }
        for p in 0..<planes {
            StackMath.run(mode, layers: pics.indices.map { UnsafeRawPointer(store.base + ($0 * planes + p) * bytes) }, width: w, height: h,
                          bits: c.bitDepth, plain: c.bitDepth == 32, out: out.base + p * bytes)
        }
    }

    /// A drawn layer (premultiplied, 16-bit or float) as its own numbers at `bits`.
    private static func keep(_ cg: CGImage, bits: Int, to: UnsafeMutableRawPointer) -> Bool {
        guard let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return false }
        let w = cg.width, row = cg.bytesPerRow, solid = [.none, .noneSkipLast, .noneSkipFirst].contains(cg.alphaInfo)
        nonisolated(unsafe) let from = UnsafeRawPointer(p), to = to
        DocumentPixels.rows(cg.height, width: w) { y in
            if bits == 32 {
                let s = (from + y * row).assumingMemoryBound(to: Float.self), d = (to + y * w * 16).assumingMemoryBound(to: Float.self)
                for i in stride(from: 0, to: w * 4, by: 4) {
                    let a = solid ? 1 : s[i + 3], k = a > 0 ? 1 / a : 0
                    d[i] = s[i] * k; d[i + 1] = s[i + 1] * k; d[i + 2] = s[i + 2] * k; d[i + 3] = max(a, 0)
                }
                return
            }
            let s = (from + y * row).assumingMemoryBound(to: UInt16.self)
            if bits == 16 {
                let d = (to + y * w * 8).assumingMemoryBound(to: UInt16.self)
                for i in stride(from: 0, to: w * 4, by: 4) {
                    let a = solid ? 65535 : UInt32(s[i + 3])
                    for c in i..<(i + 3) { d[c] = a == 65535 ? s[c] : a == 0 ? 0 : UInt16(min((UInt32(s[c]) * 65535 + a / 2) / a, 65535)) }
                    d[i + 3] = UInt16(a)
                }
            } else {
                let d = (to + y * w * 4).assumingMemoryBound(to: UInt8.self)
                for i in stride(from: 0, to: w * 4, by: 4) {
                    let a = solid ? 65535 : UInt32(s[i + 3]), a8 = (a + 128) / 257
                    for c in i..<(i + 3) { d[c] = a8 == 0 ? 0 : UInt8(min((UInt32(s[c]) * 255 + a / 2) / a, 255)) }
                    d[i + 3] = UInt8(a8)
                }
            }
        }
        withExtendedLifetime(data) {}
        return true
    }

    /// The rasters `compute` wrote as the picture a document with this canvas would render to.
    static func picture(_ f: MappedFile, _ c: DocCanvas) -> CIImage? {
        let (bytes, planes) = size(c)
        func image(_ p: Int, _ space: CGColorSpace) -> CGImage? {
            var info = CGImageAlphaInfo.premultipliedLast.rawValue
            if c.bitDepth == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
            if c.bitDepth == 32 { info |= CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue }
            guard let provider = CGDataProvider(data: f.data(p * bytes, bytes)) else { return nil }
            return CGImage(width: c.width, height: c.height, bitsPerComponent: c.bitDepth, bitsPerPixel: c.bitDepth * 4, bytesPerRow: c.width * c.bitDepth / 2,
                           space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        if c.hasPlanes, let profile = c.colorSpace.ink {
            guard let a = image(0, DocumentPixels.srgb), let k = planes == 2 ? image(1, DocumentPixels.srgb) : a else { return nil }
            return (profile.isLab ? InkBitmap(lab: a) : InkBitmap(cmy: a, k: k)).picture(profile).look
        }
        return image(0, c.bitDepth == 32 ? DocumentPixels.linearSRGB : c.colorSpace.cgSpace).map { DocumentPixels.light($0) }
    }

    // MARK: Kept results

    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("photon-smart-objects", isDirectory: true) }
    /// Recursive: a layer of the stack may be a smart object with a stack mode of its own.
    private static let lock = NSRecursiveLock()
    /// Results kept for one smart object (each is as big as the picture).
    private static let kept = 3

    /// The stack picture of the document at `url`, worked out once until it changes.
    static func picture(_ mode: StackMode, of doc: PhotonDocument, at url: URL, modified: Date?, renderer: DocumentRenderer) -> CIImage? {
        func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
        let c = doc.canvas, (bytes, planes) = size(c), fm = FileManager.default
        let mine = hash(url.standardizedFileURL.path), name = "\(mine)-\(hash("\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(mode.rawValue)|\(c.width)x\(c.height)|\(c.bitDepth)|\(c.colorSpace.rawValue)")).stack"
        let file = folder.appendingPathComponent(name)
        lock.lock(); defer { lock.unlock() }
        if let f = MappedFile.open(file, count: bytes * planes) { return picture(f, c) }
        let part = folder.appendingPathComponent("\(UUID().uuidString).part")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = try MappedFile.make(bytes * planes, at: part)
            defer { try? fm.removeItem(at: part) }
            try compute(mode, doc, renderer: renderer, into: f)
            for old in earlier(mine).dropFirst(kept - 1) { try? fm.removeItem(at: old) }
            rename(part.path, file.path)
            return picture(f, c)
        } catch { return nil }
    }

    /// This smart object's kept results, newest first.
    private static func earlier(_ mine: String) -> [URL] {
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(mine) && $0.pathExtension == "stack" }.sorted { date($0) > date($1) }
    }
}

extension LayerStack {
    /// The layer is a smart object that holds layers, so Stack Mode works on it.
    public static func applies(to l: DocLayer?) -> Bool {
        guard case .image(let i)? = l?.content else { return false }
        return LinkedAssets.holdsDocument(i)
    }
}

extension DocumentRenderer {
    /// This renderer's document as a stack, at full size. It draws the layers with a renderer of its own,
    /// so it can let each go before the next.
    func stackPicture(_ mode: StackMode, _ doc: PhotonDocument, _ url: URL, _ modified: Date?) -> CIImage? {
        LayerStack.picture(mode, of: doc, at: url, modified: modified, renderer: DocumentRenderer(package: package, depth: depth))
    }
}

extension LayerStack {
    /// The whole picture at `k` of its size, its inks with it.
    static func scaled(_ img: CIImage, _ k: CGFloat) -> CIImage {
        guard abs(k - 1) > 1e-6 else { return img }
        let to = CGRect(x: 0, y: 0, width: max(1, (img.extent.width * k).rounded()), height: max(1, (img.extent.height * k).rounded()))
        let t = CGAffineTransform(scaleX: to.width / img.extent.width, y: to.height / img.extent.height)
        func small(_ i: CIImage) -> CIImage { i.clampedToExtent().transformed(by: t, highQualityDownsample: true).cropped(to: to) }
        if let ink = img.carriedInk { return ink.map(small).look }
        return small(img)
    }
}
