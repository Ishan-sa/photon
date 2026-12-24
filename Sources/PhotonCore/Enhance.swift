import Accelerate
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Lightroom Classic's Photo ▸ Enhance… (⌃⌥I): Denoise, Raw Details and Super Resolution make a new
/// photo beside the original, which keeps its develop settings and can be stacked with it.
///
/// RAWs (Bayer and X-Trans alike: Apple's decoder demosaics both) are decoded to scene-referred
/// linear RGB with the decoder's own noise reduction and sharpening off. Denoise runs a network
/// trained on real camera noise (SCUNet) on that linear picture, through a curve that turns it
/// into the display-like values the network was trained on and back; Super Resolution runs SwinIR
/// ×2 the same way. The result is a linear DNG ("…-Enhanced-NR.dng") that opens as a RAW again.
/// Raw Details alone is Apple's demosaic with nothing else: a linear DNG Photon's own Detail
/// sliders then work on. JPEG / TIFF / HEIC / PNG photos take only Super Resolution and become a
/// 16-bit TIFF.
public struct EnhanceOptions: Codable, Equatable, Hashable, Sendable {
    public var denoise: Bool
    /// Denoise's Amount, 0…100 (Lightroom's default 50).
    public var amount: Double
    public var rawDetails: Bool
    public var superResolution: Bool
    public var createStack: Bool

    public init(denoise: Bool = true, amount: Double = 50, rawDetails: Bool = false, superResolution: Bool = false, createStack: Bool = true) {
        self.denoise = denoise; self.amount = min(max(amount, 0), 100); self.rawDetails = rawDetails
        self.superResolution = superResolution; self.createStack = createStack
    }

    /// Something is ticked that changes the photo.
    public var isEmpty: Bool { !denoise && !rawDetails && !superResolution }

    /// The name's suffix, as Lightroom names its files: Enhanced-NR (Denoise, which includes Raw
    /// Details), Enhanced-RD, Enhanced-SR, and Enhanced-NR-SR / Enhanced-RD-SR together.
    public var suffix: String {
        var parts = ["Enhanced"]
        if denoise { parts.append("NR") } else if rawDetails { parts.append("RD") }
        if superResolution { parts.append("SR") }
        return parts.joined(separator: "-")
    }

    /// The options a photo of this kind takes: Denoise and Raw Details need a RAW.
    public func fitted(isRAW: Bool) -> EnhanceOptions {
        var o = self
        if !isRAW { o.denoise = false; o.rawDetails = false }
        if o.denoise { o.rawDetails = true }          // Denoise includes Raw Details, as in Lightroom
        return o
    }
}

public enum EnhanceError: Error, LocalizedError {
    case nothingChosen
    case alreadyEnhanced(String)
    case unsupported(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .nothingChosen: "Choose Denoise, Raw Details or Super Resolution."
        case .alreadyEnhanced(let n): "“\(n)” is already enhanced; enhance the original instead."
        case .unsupported(let s): s
        case .failed(let s): s
        }
    }
}

/// What Enhance can do with a photo.
public struct EnhanceAvailability: Equatable, Sendable {
    public var denoise: Bool
    public var rawDetails: Bool
    public var superResolution: Bool
    /// Why something is off (an enhanced photo, a raster photo), for the dialog.
    public var note: String?

    public var any: Bool { denoise || rawDetails || superResolution }

    public init(denoise: Bool, rawDetails: Bool, superResolution: Bool, note: String?) {
        self.denoise = denoise; self.rawDetails = rawDetails; self.superResolution = superResolution; self.note = note
    }
}

public enum Enhance {
    // MARK: What applies

    /// A file Enhance made (its name says so, or it's a DNG Photon wrote).
    public static func isEnhanced(_ url: URL) -> Bool {
        if url.deletingPathExtension().lastPathComponent.range(of: "-Enhanced(-(NR|RD|SR))+(-\\d+)?$", options: .regularExpression) != nil { return true }
        guard url.pathExtension.lowercased() == "dng",
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
              let sw = tiff[kCGImagePropertyTIFFSoftware] as? String else { return false }
        return sw.hasPrefix(EnhanceDNGWriter.Metadata().software)
    }

    public static func availability(_ url: URL, isRAW: Bool) -> EnhanceAvailability {
        if PhotoScanner.isVideo(url) {
            return EnhanceAvailability(denoise: false, rawDetails: false, superResolution: false, note: "Enhance is for photos, not video.")
        }
        if isEnhanced(url) {
            return EnhanceAvailability(denoise: false, rawDetails: false, superResolution: false,
                                       note: "This photo was made by Enhance; enhance the original instead.")
        }
        if isRAW, LinearDNG.isMerged(url) {
            return EnhanceAvailability(denoise: true, rawDetails: false, superResolution: true,
                                       note: "Raw Details doesn't apply to a merged photo: it has no camera data left to demosaic.")
        }
        if isRAW { return EnhanceAvailability(denoise: true, rawDetails: true, superResolution: true, note: nil) }
        return EnhanceAvailability(denoise: false, rawDetails: false, superResolution: true,
                                   note: "Denoise and Raw Details need a RAW photo; Super Resolution works on any photo.")
    }

    // MARK: Names

    /// Where the new photo goes: beside the original, "<name>-Enhanced-NR.dng" (a raster photo's
    /// Super Resolution: ".tif"), with "-2", "-3"… when that's taken.
    public static func outputURL(for photo: URL, options o: EnhanceOptions, isRAW: Bool, exists: (URL) -> Bool = Sidecar.isNameTaken) -> URL {
        let dir = photo.deletingLastPathComponent()
        let stem = photo.deletingPathExtension().lastPathComponent + "-" + o.fitted(isRAW: isRAW).suffix
        let ext = isRAW ? "dng" : "tif"
        var u = dir.appendingPathComponent(stem + "." + ext)
        var n = 2
        while exists(u) { u = dir.appendingPathComponent("\(stem)-\(n).\(ext)"); n += 1 }
        return u
    }

    // MARK: Settings and the library

    /// The original's develop settings for the new photo. Denoise's result is already clean, so its
    /// manual Noise Reduction (Luminance and Color) starts at 0; everything else is kept as it was
    /// (crop and masks are in fractions of the photo, so Super Resolution's doubled size keeps them).
    public static func settings(from e: EditSettings, options o: EnhanceOptions) -> EditSettings {
        var s = e
        if o.denoise {
            s.detail.noiseLuminance = 0
            s.detail.noiseColor = 0
        }
        return s
    }

    /// The new photo's library metadata: the original's rating, flag, label, keywords and location, and the
    /// stack (the new photo on top, the original's stack joined when it's in one).
    public static func metadata(original m: LibraryMetadata?, stack: Bool, stackID: String) -> (original: LibraryMetadata, enhanced: LibraryMetadata) {
        var orig = m ?? LibraryMetadata()
        var new = LibraryMetadata(rating: orig.rating, flag: orig.flag, label: orig.label, keywords: orig.keywords, location: orig.location, texts: orig.texts)
        if stack {
            let id = orig.stack?.id ?? stackID
            let collapsed = orig.stack?.collapsed ?? false
            orig.stack = PhotoStack(id: id, top: false, collapsed: collapsed)
            new.stack = PhotoStack(id: id, top: true, collapsed: collapsed)
        }
        return (orig, new)
    }

    // MARK: Estimated time

    /// Seconds per source megapixel this Mac took last time (starting guesses for an M3 Pro).
    public static func rate(_ step: Step) -> Double {
        let d = EngineScope.current?.store ?? .standard
        let v = d.double(forKey: "enhance.rate." + step.rawValue)
        return v > 0 ? v : step.defaultRate
    }

    static func learn(_ step: Step, seconds: Double, megapixels: Double) {
        if ProcessInfo.processInfo.environment["PHOTON_ENHANCE_LOG"] != nil {
            FileHandle.standardError.write("enhance \(step.rawValue): \(String(format: "%.2f", seconds)) s for \(String(format: "%.1f", megapixels)) MP\n".data(using: .utf8)!)
        }
        // harness runs save no settings
        guard megapixels > 0.5, seconds > 0, !ProcessInfo.processInfo.arguments.contains("--harness") else { return }
        let d = EngineScope.current?.store ?? .standard
        let r = seconds / megapixels
        let old = d.double(forKey: "enhance.rate." + step.rawValue)
        d.set(old > 0 ? old * 0.5 + r * 0.5 : r, forKey: "enhance.rate." + step.rawValue)
    }

    public enum Step: String, Sendable {
        case decode, denoise, superResolution, write
        var defaultRate: Double {
            switch self {
            case .decode: 0.08
            case .denoise: 0.7
            case .superResolution: 2.4
            case .write: 0.05
            }
        }
    }

    /// How long Enhance should take for photos of these sizes (megapixels).
    public static func estimatedSeconds(megapixels: [Double], options o: EnhanceOptions) -> Double {
        megapixels.reduce(0) { t, mp in
            var s = rate(.decode) * mp + rate(.write) * mp * (o.superResolution ? 4 : 1)
            if o.denoise { s += rate(.denoise) * mp }
            if o.superResolution { s += rate(.superResolution) * mp }
            return t + s
        }
    }

    /// "Estimated time: 12 seconds", as the dialog shows it.
    public static func estimatedTimeText(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        if s < 60 { return "Estimated time: \(max(1, s)) second\(s == 1 ? "" : "s")" }
        let m = Int((seconds / 60).rounded())
        return "Estimated time: \(max(1, m)) minute\(m == 1 ? "" : "s")"
    }

    // MARK: The display-like curve the networks see

    /// Linear → what the networks were trained on (display-encoded 0…1): a gain that puts the
    /// photo's middle grey near 0.18, a soft shoulder that keeps highlights above 1 under 1, then
    /// the sRGB curve. `inverse` undoes it exactly.
    public struct ToneCurve: Sendable {
        public var gain: Float
        public static let knee: Float = 0.8

        public init(gain: Float) { self.gain = gain }

        /// The gain for a linear picture: its median luminance to 0.18, but never so much that
        /// more than a few highlights (the brightest channel of the top 0.5 % of pixels) reach the
        /// curve's shoulder, where the network's small errors would grow into colour casts.
        public init(forLinear img: PlanarImage) {
            let n = img.width * img.height
            let step = max(1, n / 40_000)
            var lum: [Float] = [], peak: [Float] = []
            lum.reserveCapacity(n / step + 1); peak.reserveCapacity(n / step + 1)
            img.data.withUnsafeBufferPointer { d in
                var i = 0
                while i < n {
                    let r = d[i], g = d[n + i], b = d[2 * n + i]
                    lum.append(0.2627 * r + 0.678 * g + 0.0593 * b)
                    peak.append(max(r, g, b))
                    i += step
                }
            }
            lum.sort(); peak.sort()
            let median = lum.isEmpty ? 0.18 : max(lum[lum.count / 2], 1e-4)
            let high = peak.isEmpty ? 1 : max(peak[min(peak.count - 1, peak.count * 995 / 1000)], 1e-4)
            gain = min(max(min(0.18 / median, 0.6 / high), 0.25), 16)
        }

        public func forward(_ x: Float) -> Float {
            var v = x * gain
            let k = Self.knee
            if v > k { v = k + (1 - k) * (1 - exp(-(v - k) / (1 - k))) }
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }

        public func inverse(_ t: Float) -> Float {
            var v = t <= 0.04045 ? t / 12.92 : pow((min(t, 0.99995) + 0.055) / 1.055, 2.4)
            let k = Self.knee
            if v > k { v = k - (1 - k) * log(max(1e-6, 1 - (v - k) / (1 - k))) }
            return v / gain
        }

        public func forward(_ img: inout PlanarImage) { img.data.withUnsafeMutableBufferPointer { forward($0) } }
        public func inverse(_ img: inout PlanarImage) { img.data.withUnsafeMutableBufferPointer { inverse($0) } }

        /// `forward` on many values at once (Accelerate, in chunks).
        public func forward(_ d: UnsafeMutableBufferPointer<Float>) {
            let k = Self.knee, thr: Float = 0.0031308
            Self.chunks(d) { p, n, a, b in
                var g = gain, negK = -k, zero: Float = 0, k1 = 1 - k, nInvK1 = -1 / (1 - k), big = Float.greatestFiniteMagnitude
                var lo = -big, kk = k
                vDSP_vsmul(p, 1, &g, p, 1, vDSP_Length(n))                          // v = x · gain
                vDSP_vsadd(p, 1, &negK, a, 1, vDSP_Length(n))                       // a = v − k
                vDSP_vthr(a, 1, &zero, a, 1, vDSP_Length(n))                        // over = max(a, 0)
                vDSP_vsmul(a, 1, &nInvK1, a, 1, vDSP_Length(n))
                var cnt = Int32(n)
                vvexpf(a, a, &cnt)                                                  // e = exp(−over / (1 − k))
                var nk1 = -k1
                vDSP_vsmsa(a, 1, &nk1, &k1, a, 1, vDSP_Length(n))                   // shoulder part (1 − k)(1 − e)
                vDSP_vclip(p, 1, &lo, &kk, p, 1, vDSP_Length(n))                    // min(v, k)
                vDSP_vadd(p, 1, a, 1, p, 1, vDSP_Length(n))                         // v'
                // sRGB: min(12.92 v', 1.055 · max(v', thr)^(1/2.4) − 0.055)
                var t = thr, hi = big
                vDSP_vclip(p, 1, &t, &hi, b, 1, vDSP_Length(n))
                var e = Float(1 / 2.4)
                vvpowsf(b, &e, b, &cnt)
                var m: Float = 1.055, c: Float = -0.055
                vDSP_vsmsa(b, 1, &m, &c, b, 1, vDSP_Length(n))
                var s: Float = 12.92
                vDSP_vsmul(p, 1, &s, p, 1, vDSP_Length(n))
                vDSP_vmin(p, 1, b, 1, p, 1, vDSP_Length(n))
            }
        }

        /// `inverse` on many values at once.
        public func inverse(_ d: UnsafeMutableBufferPointer<Float>) {
            let k = Self.knee, thrT: Float = 0.04045
            Self.chunks(d) { p, n, a, b in
                let N = vDSP_Length(n)
                var cnt = Int32(n)
                var top: Float = 0.99995, big = Float.greatestFiniteMagnitude, lo = -big
                vDSP_vclip(p, 1, &lo, &top, p, 1, N)
                // sRGB decode: min(t, thr)/12.92 + (((max(t, thr) + 0.055)/1.055)^2.4 − thr/12.92)
                var t = thrT
                vDSP_vclip(p, 1, &t, &big, b, 1, N)
                var m: Float = 1 / 1.055, c: Float = 0.055 / 1.055
                vDSP_vsmsa(b, 1, &m, &c, b, 1, N)
                var e: Float = 2.4
                vvpowsf(b, &e, b, &cnt)
                var off = -thrT / 12.92
                vDSP_vsadd(b, 1, &off, b, 1, N)
                vDSP_vclip(p, 1, &lo, &t, p, 1, N)
                var s: Float = 1 / 12.92
                vDSP_vsmul(p, 1, &s, p, 1, N)
                vDSP_vadd(p, 1, b, 1, p, 1, N)                                   // v'
                // knee: min(v', k) − (1 − k) · ln(1 − max(v' − k, 0)/(1 − k))
                var negK = -k, zero: Float = 0, kk = k
                vDSP_vsadd(p, 1, &negK, a, 1, N)
                vDSP_vthr(a, 1, &zero, a, 1, N)
                var sc = -1 / (1 - k), one: Float = 1
                vDSP_vsmsa(a, 1, &sc, &one, a, 1, N)
                var floor: Float = 1e-6
                vDSP_vthr(a, 1, &floor, a, 1, N)
                vvlogf(a, a, &cnt)
                var k1 = -(1 - k)
                vDSP_vsmul(a, 1, &k1, a, 1, N)
                vDSP_vclip(p, 1, &lo, &kk, p, 1, N)
                vDSP_vadd(p, 1, a, 1, p, 1, N)
                var ig = 1 / gain
                vDSP_vsmul(p, 1, &ig, p, 1, N)
            }
        }

        /// Runs `body` over `d` in chunks, with two scratch buffers of the chunk's size.
        static func chunks(_ d: UnsafeMutableBufferPointer<Float>, _ body: (UnsafeMutablePointer<Float>, Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) {
            guard let base = d.baseAddress, d.count > 0 else { return }
            let chunk = 1 << 16
            let count = (d.count + chunk - 1) / chunk
            DispatchQueue.concurrentPerform(iterations: count) { i in
                let a = UnsafeMutablePointer<Float>.allocate(capacity: chunk), b = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
                defer { a.deallocate(); b.deallocate() }
                let start = i * chunk
                body(base + start, min(chunk, d.count - start), a, b)
            }
        }
    }

    /// Denoise's Amount as the share of the network's answer that's used: 50 → 75 %, 100 → all.
    public static func strength(amount: Double) -> Float {
        let a = Float(min(max(amount, 0), 100) / 100)
        return 1 - (1 - a) * (1 - a)
    }

    // MARK: Running a model over a picture

    /// Overlap between tiles, at the model's input scale.
    public static func overlap(forTile t: Int) -> Int { max(8, min(32, t / 16)) }

    /// Runs `model` over `img` tile by tile, on every worker at once. `progress` gets 0…1;
    /// `cancelled` is checked between tiles.
    public static func run(_ model: EnhanceTileModel, on img: PlanarImage, overlap: Int? = nil,
                           progress: (@Sendable (Double) -> Void)? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> PlanarImage {
        let plan = EnhanceTilePlan(width: img.width, height: img.height, tile: model.tile, overlap: overlap ?? Self.overlap(forTile: model.tile))
        final class State: @unchecked Sendable {
            var next = 0, done = 0
            var perWorker: [Int: Int] = [:]
            var error: Error?
            var stitcher: TileStitcher
            let lock = NSLock()
            init(_ s: TileStitcher) { stitcher = s }
        }
        let st = State(TileStitcher(plan: plan, scale: model.scale))
        let count = plan.origins.count
        let inN = 3 * model.tile * model.tile, outN = 3 * model.tile * model.scale * model.tile * model.scale
        OwnThread.perform(iterations: max(1, model.workers)) { w in
            let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: inN)
            let outBuf = UnsafeMutablePointer<Float>.allocate(capacity: outN)
            defer { inBuf.deallocate(); outBuf.deallocate() }
            while true {
                // a worker whose model is still loading waits, unless the tiles run out first
                switch model.state(worker: w) {
                case .failed: return
                case .loading:
                    if st.lock.withLock({ st.error != nil || st.next >= count }) { return }
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                case .ready: break
                }
                let i: Int? = st.lock.withLock {
                    guard st.error == nil, st.next < count else { return nil }
                    if cancelled?() == true { st.error = CancellationError(); return nil }
                    defer { st.next += 1 }
                    return st.next
                }
                guard let i else { return }
                let o = plan.origins[i]
                img.tile(x: o.x, y: o.y, size: model.tile, into: inBuf)
                do { try model.run(worker: w, input: inBuf, output: outBuf) } catch {
                    st.lock.withLock { if st.error == nil { st.error = error } }
                    return
                }
                let done: Int = st.lock.withLock {
                    st.stitcher.add(i, outBuf)
                    st.done += 1
                    st.perWorker[w, default: 0] += 1
                    return st.done
                }
                progress?(Double(done) / Double(count))
            }
        }
        if let e = st.error { throw e }
        if ProcessInfo.processInfo.environment["PHOTON_ENHANCE_LOG"] != nil {
            FileHandle.standardError.write("enhance tiles per worker: \(st.perWorker.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")) of \(count) (\(model.tile) px)\n".data(using: .utf8)!)
        }
        return st.stitcher.finished()
    }

    /// Denoise on a linear picture: through the curve, the network, back, then mixed with the
    /// original by Amount.
    public static func denoise(_ lin: PlanarImage, model: EnhanceTileModel, amount: Double, curve: ToneCurve? = nil,
                               progress: (@Sendable (Double) -> Void)? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> PlanarImage {
        let c = curve ?? ToneCurve(forLinear: lin)
        var x = lin
        c.forward(&x)
        let y = try run(model, on: x, progress: progress, cancelled: cancelled)
        var y2 = y
        c.inverse(&y2)
        var out = lin
        let weights = blendWeights(display: x, strength: strength(amount: amount))
        let n = lin.width * lin.height
        out.data.withUnsafeMutableBufferPointer { o in
            y2.data.withUnsafeMutableBufferPointer { d in
                weights.withUnsafeBufferPointer { w in
                    for ch in 0..<lin.channels {
                        let op = o.baseAddress! + ch * n, dp = d.baseAddress! + ch * n
                        vDSP_vsub(op, 1, dp, 1, dp, 1, vDSP_Length(n))                        // d − o
                        vDSP_vma(dp, 1, w.baseAddress!, 1, op, 1, op, 1, vDSP_Length(n))      // o + (d − o)·w
                    }
                }
            }
        }
        return out
    }

    /// Each pixel's share of the network's answer: Amount's strength, faded out over the curve's
    /// top (a channel at 0.85…0.97 of the display range): highlights carry little noise, and there
    /// the curve's shoulder turns the network's small errors into colour casts.
    static func blendWeights(display x: PlanarImage, strength: Float) -> [Float] {
        let n = x.width * x.height
        var m = [Float](repeating: 0, count: n)
        x.data.withUnsafeBufferPointer { d in
            let b = d.baseAddress!
            vDSP_vmax(b, 1, b + n, 1, &m, 1, vDSP_Length(n))
            vDSP_vmax(m, 1, b + 2 * n, 1, &m, 1, vDSP_Length(n))
        }
        // w = strength · (1 − clamp((m − 0.85) / 0.12, 0, 1))
        var sc: Float = -strength / 0.12, off: Float = strength * (1 + 0.85 / 0.12)
        vDSP_vsmsa(m, 1, &sc, &off, &m, 1, vDSP_Length(n))
        var lo: Float = 0, hi = strength
        vDSP_vclip(m, 1, &lo, &hi, &m, 1, vDSP_Length(n))
        return m
    }

    /// Super Resolution on a linear picture (2× each side).
    public static func superResolve(_ lin: PlanarImage, model: EnhanceTileModel, curve: ToneCurve? = nil,
                                    progress: (@Sendable (Double) -> Void)? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> PlanarImage {
        let c = curve ?? ToneCurve(forLinear: lin)
        var x = lin
        c.forward(&x)
        var y = try run(model, on: x, progress: progress, cancelled: cancelled)
        c.inverse(&y)
        return y
    }

    // MARK: Decoding

    /// A RAW decoded for Enhance: linear Rec. 2020, white balanced as shot, no noise reduction or
    /// sharpening; with the photo's lens profile correction when its settings use it.
    public struct LinearRAW {
        public var image: PlanarImage
        public var whiteXY: SIMD2<Double>
        public var make: String?, model: String?
        public var exif: EnhanceDNGWriter.EXIF
        /// The decoder's shadow bias for the original (see `EnhanceDNGWriter.Metadata.shadowBias`).
        public var shadowBias: Double
        public var owner = DNGOwner()
        /// A merged HDR or panorama: what its DNG says, so the new photo is one too (with its range,
        /// and its empty edges: `alpha`, 0…1 per pixel, when it has any).
        public var merged: Merged?
        public struct Merged {
            public var info: LinearDNG.Info
            public var exif: LinearDNG.Exif
            public var alpha: [Float]?
        }
    }

    static let linear2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    static func rawFilter(_ url: URL, lensProfile: Bool, shading: Double = 0) throws -> CIRAWFilter {
        guard let f = CIRAWFilter(imageURL: url) else { throw EnhanceError.unsupported("Can't read \(url.lastPathComponent) as a RAW.") }
        f.boostAmount = 0
        f.luminanceNoiseReductionAmount = 0
        f.colorNoiseReductionAmount = 0
        f.sharpnessAmount = 0
        f.detailAmount = 0
        f.contrastAmount = 0
        f.exposure = 0
        if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = lensProfile }
        if shading > 0 { f.linearSpaceFilter = LensShading(raw: url)?.filter(amount: shading) }
        return f
    }

    /// The RAW's pixel size (upright) as Enhance decodes it.
    public static func rawSize(_ url: URL) -> CGSize? {
        if let m = LinearDNG.merged(url) { return CGSize(width: m.width, height: m.height) }
        return (try? rawFilter(url, lensProfile: false))?.outputImage?.extent.size
    }

    /// A merged HDR or panorama for Enhance: its own pixels (Core Image's decoder would clip their
    /// range), at the merge's exposure.
    static func decodeMerged(_ url: URL, region: CGRect?) throws -> LinearRAW {
        var m = try LinearDNG.read(url)
        m.exif.owner = DNGOwner(photo: url, properties: CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:])
        let r = (region ?? CGRect(x: 0, y: 0, width: m.width, height: m.height))
            .intersection(CGRect(x: 0, y: 0, width: m.width, height: m.height)).integral
        let w = Int(r.width), h = Int(r.height), n = w * h
        guard n > 0 else { throw EnhanceError.failed("Nothing to decode in \(url.lastPathComponent).") }
        let gain = Float(exp2(m.baselineExposure))
        var img = PlanarImage(width: w, height: h)
        var alpha = [Float](repeating: 1, count: n)
        m.rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let p = b.bindMemory(to: Float16.self)
            img.data.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        let s = ((y + Int(r.minY)) * m.width + x + Int(r.minX)) * 4, d = y * w + x
                        for c in 0..<3 { o[c * n + d] = Float(p[s + c]) * gain }
                        alpha[d] = Float(p[s + 3])
                    }
                }
            }
        }
        return LinearRAW(image: img, whiteXY: EnhanceDNGWriter.d65, make: nil, model: nil, exif: EnhanceDNGWriter.EXIF(), shadowBias: 0,
                         merged: .init(info: m.info ?? LinearDNG.Info(), exif: m.exif, alpha: alpha.contains { $0 < 0.998 } ? alpha : nil))
    }

    /// Writes an enhanced merge as the merge was written: Photo Merge's DNG, with a preview made as
    /// the photo will develop. `scale`: Super Resolution's, for the empty edges.
    static func writeMerged(_ img: PlanarImage, _ m: LinearRAW.Merged, scale: Int, settings: EditSettings, to url: URL) throws {
        let w = img.width, h = img.height, n = w * h
        var d = Data(count: n * 8)
        d.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
            let o = b.bindMemory(to: Float16.self)
            img.data.withUnsafeBufferPointer { p in
                for y in 0..<h { for x in 0..<w {
                    let i = y * w + x
                    for c in 0..<3 { o[i * 4 + c] = Float16(min(max(p[c * n + i], 0), 65000)) }
                    o[i * 4 + 3] = m.alpha.map { Float16($0[(y / scale) * (w / scale) + x / scale]) } ?? 1
                } }
            }
        }
        let k = max(1, max(w, h) / 1024)
        let (sd, sw, sh) = PhotoMerge.boxDownsample(d, w, h, k)
        let small = CIImage(bitmapData: sd, bytesPerRow: sw * 8, size: CGSize(width: sw, height: sh), format: .RGBAh, colorSpace: HDRSource.space)
        var look = EditSettings()
        look.light = settings.light
        let preview = try? PhotoMerge.develop(small, info: m.info, exif: m.exif, autoSettings: false, crop: nil, edge: 1024, look: look).1
        try LinearDNG.write(rgba: d, width: w, height: h, to: url, info: m.info, exif: m.exif, preview: preview)
    }

    /// Decodes `url`; `region` (in upright full-size pixels, top-left origin) decodes just that part.
    public static func decodeRAW(_ url: URL, lensProfile: Bool, shading: Double = 0, region: CGRect? = nil, context: CIContext? = nil) throws -> LinearRAW {
        if LinearDNG.isMerged(url) { return try decodeMerged(url, region: region) }
        let f = try rawFilter(url, lensProfile: lensProfile, shading: shading)
        // the decoder's shadow bias stays out of the pixels (and the gamut mapping that follows it):
        // the new file says what it was, and it's applied when that is developed. Left on, the
        // shadows were darkened twice.
        let props = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let bias = EnhanceDNGWriter.note(inDescription: tiff[kCGImagePropertyTIFFImageDescription] as? String)?.shadowBias ?? Double(f.shadowBias)
        f.shadowBias = 0
        f.isGamutMappingEnabled = false
        guard var img = f.outputImage else { throw EnhanceError.unsupported("Can't decode \(url.lastPathComponent).") }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        var bounds = img.extent
        if let r = region {
            // Core Image's origin is bottom-left
            bounds = CGRect(x: r.minX, y: img.extent.height - r.maxY, width: r.width, height: r.height).intersection(img.extent).integral
        }
        let w = Int(bounds.width), h = Int(bounds.height)
        guard w > 0, h > 0 else { throw EnhanceError.failed("Nothing to decode in \(url.lastPathComponent).") }
        let ctx = context ?? CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .cacheIntermediates: false])
        var px = [Float](repeating: 0, count: w * h * 4)
        ctx.render(img, toBitmap: &px, rowBytes: w * 16, bounds: bounds, format: .RGBAf, colorSpace: linear2020)
        let planar = px.withUnsafeBufferPointer { PlanarImage(interleaved: $0, width: w, height: h, stride: 4) }
        let xy = SIMD2(Double(f.neutralChromaticity.x), Double(f.neutralChromaticity.y))
        return LinearRAW(image: planar, whiteXY: xy.x > 0 && xy.y > 0 ? xy : EnhanceDNGWriter.d65,
                         make: tiff[kCGImagePropertyTIFFMake] as? String, model: tiff[kCGImagePropertyTIFFModel] as? String,
                         exif: EnhanceDNGWriter.EXIF(imageIO: props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]),
                         shadowBias: bias, owner: DNGOwner(photo: url, properties: props))
    }

    /// A raster photo as display-encoded 0…1 floats in its own colour space (upright).
    static func decodeRaster(_ url: URL) throws -> (PlanarImage, CGColorSpace, [CFString: Any]) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 1 << 16] as CFDictionary) else {
            throw EnhanceError.unsupported("Can't read \(url.lastPathComponent).")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let space = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let w = cg.width, h = cg.height
        var px = [Float](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (px.withUnsafeBufferPointer { PlanarImage(interleaved: $0, width: w, height: h, stride: 4) }, space, props)
    }

    /// Writes a display-encoded picture as a 16-bit TIFF in `space`, with the original's metadata.
    static func writeTIFF(_ img: PlanarImage, space: CGColorSpace, properties: [CFString: Any], to url: URL) throws {
        let w = img.width, h = img.height, n = w * h
        var px = [UInt16](repeating: 0, count: n * 3)
        img.data.withUnsafeBufferPointer { d in
            for i in 0..<n { for c in 0..<3 { px[i * 3 + c] = UInt16(max(0, min(1, d[c * n + i])) * 65535 + 0.5) } }
        }
        let data = px.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: w * 6, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
            throw EnhanceError.failed("Couldn't write \(url.lastPathComponent).")
        }
        var p = properties
        p[kCGImagePropertyOrientation] = 1
        p[kCGImagePropertyPixelWidth] = w; p[kCGImagePropertyPixelHeight] = h
        if var t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = 1; p[kCGImagePropertyTIFFDictionary] = t }
        CGImageDestinationAddImage(dest, cg, p as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw EnhanceError.failed("Couldn't write \(url.lastPathComponent).") }
    }

    // MARK: One photo

    public struct Progress: Sendable {
        public var stage: String
        public var fraction: Double
    }

    public struct Result: Sendable {
        public var output: URL
        public var width: Int, height: Int
        public var seconds: Double
        public var options: EnhanceOptions
    }

    /// Makes the enhanced photo for `photo` (the master file) and writes it beside it. The
    /// sidecar (settings, library metadata, stack) is the caller's: see `finish`.
    public static func enhance(photo: URL, isRAW: Bool, settings e: EditSettings, options requested: EnhanceOptions,
                               denoiser: EnhanceTileModel? = nil, upscaler: EnhanceTileModel? = nil, output: URL? = nil,
                               progress: (@Sendable (Progress) -> Void)? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> Result {
        let o = requested.fitted(isRAW: isRAW)
        guard !o.isEmpty else { throw EnhanceError.nothingChosen }
        guard !isEnhanced(photo) else { throw EnhanceError.alreadyEnhanced(photo.lastPathComponent) }
        if !o.denoise, !o.superResolution, LinearDNG.isMerged(photo) {
            throw EnhanceError.unsupported("Raw Details doesn't apply to a merged photo; use Denoise or Super Resolution.")
        }
        let start = Date()
        let out = output ?? outputURL(for: photo, options: o, isRAW: isRAW)
        try SafeFiles.checkOutput(out, madeFrom: [photo])
        // weights for one progress bar over the steps
        let steps: [(String, Double)] = [("Decoding", 0.1)] + (o.denoise ? [("Denoising", 1)] : []) + (o.superResolution ? [("Super Resolution", 2)] : []) + [("Writing", 0.1)]
        let tracker = ProgressTracker(steps: steps, progress: progress)
        let report: @Sendable (Int, Double) -> Void = { tracker.report($0, $1) }
        let advance: (Int) -> Void = { tracker.advance($0) }
        var step = 0
        if isRAW {
            report(step, 0)
            let t0 = Date()
            var raw = try decodeRAW(photo, lensProfile: e.lens.profile, shading: e.lens.shading)
            let mp = Double(raw.image.width * raw.image.height) / 1e6
            learn(.decode, seconds: Date().timeIntervalSince(t0), megapixels: mp)
            advance(step); step += 1
            let curve = ToneCurve(forLinear: raw.image)
            if o.denoise {
                let m = try denoiser ?? EnhanceModels.model(.denoise)
                let t = Date(), s = step
                raw.image = try denoise(raw.image, model: m, amount: o.amount, curve: curve,
                                        progress: { f in report(s, f) }, cancelled: cancelled)
                if denoiser == nil { learn(.denoise, seconds: Date().timeIntervalSince(t), megapixels: mp) }
                advance(step); step += 1
            }
            if o.superResolution {
                let m = try upscaler ?? EnhanceModels.model(.superResolution)
                let t = Date(), s = step
                raw.image = try superResolve(raw.image, model: m, curve: curve, progress: { f in report(s, f) }, cancelled: cancelled)
                if upscaler == nil { learn(.superResolution, seconds: Date().timeIntervalSince(t), megapixels: mp) }
                advance(step); step += 1
            }
            if cancelled?() == true { throw CancellationError() }
            report(step, 0)
            var md = EnhanceDNGWriter.Metadata(make: raw.make, model: raw.model, whiteXY: raw.whiteXY, exif: raw.exif)
            md.shadowBias = raw.shadowBias
            md.source = photo.lastPathComponent
            md.owner = raw.owner
            let tw = Date()
            try write(atomically: out) {
                if let m = raw.merged { try writeMerged(raw.image, m, scale: o.superResolution ? 2 : 1, settings: e, to: $0) }
                else { try EnhanceDNGWriter.write(raw.image, metadata: md, to: $0) }
            }
            learn(.write, seconds: Date().timeIntervalSince(tw), megapixels: mp)
            return Result(output: out, width: raw.image.width, height: raw.image.height, seconds: Date().timeIntervalSince(start), options: o)
        }
        // a raster photo: Super Resolution on its display-encoded pixels
        report(step, 0)
        var (img, space, props) = try decodeRaster(photo)
        let mp = Double(img.width * img.height) / 1e6
        advance(step); step += 1
        let m = try upscaler ?? EnhanceModels.model(.superResolution)
        let t = Date(), s = step
        img = try run(m, on: img, progress: { f in report(s, f) }, cancelled: cancelled)
        if upscaler == nil { learn(.superResolution, seconds: Date().timeIntervalSince(t), megapixels: mp) }
        advance(step); step += 1
        if cancelled?() == true { throw CancellationError() }
        report(step, 0)
        try write(atomically: out) { try writeTIFF(img, space: space, properties: PhotoLocation.applied(photo: photo, to: props), to: $0) }
        return Result(output: out, width: img.width, height: img.height, seconds: Date().timeIntervalSince(start), options: o)
    }

    /// One progress bar over Enhance's steps, each weighted by how long it takes.
    final class ProgressTracker: @unchecked Sendable {
        let steps: [(String, Double)]
        let total: Double
        let progress: (@Sendable (Progress) -> Void)?
        private var before = 0.0
        private let lock = NSLock()

        init(steps: [(String, Double)], progress: (@Sendable (Progress) -> Void)?) {
            self.steps = steps; self.progress = progress
            total = steps.map(\.1).reduce(0, +)
        }

        func report(_ i: Int, _ f: Double) {
            let b = lock.withLock { before }
            progress?(Progress(stage: steps[i].0, fraction: min(1, (b + steps[i].1 * f) / total)))
        }

        func advance(_ i: Int) { lock.withLock { before += steps[i].1 } }
    }

    /// Writes to a temporary name beside `url`, then moves it into place (no half-written photo
    /// ever appears in the folder).
    static func write(atomically url: URL, _ body: (URL) throws -> Void) throws {
        try SafeFiles.replacing(url, body)
    }

    /// Saves the new photo's sidecar (the original's settings, metadata and the stack) and stacks
    /// the original with it. `id` is what the original's edits belong to (a virtual copy's id, or
    /// the photo).
    public static func finish(_ r: Result, original id: URL, settings e: EditSettings) throws {
        let orig = try finish(output: r.output, options: r.options, original: id, settings: e, marks: LibraryMetadataXMP.shown(for: id)).original
        if r.options.createStack { try Sidecar.saveMetadata(orig, for: id) }
    }

    /// The same for the new photo only, from the marks the library shows for the original. Gives
    /// back both photos' marks (the original's, with its stack, are the caller's to save).
    @discardableResult
    public static func finish(output: URL, options: EnhanceOptions, original id: URL, settings e: EditSettings,
                              marks: LibraryMetadata) throws -> (original: LibraryMetadata, enhanced: LibraryMetadata) {
        try FillStore.copyFills(of: e, from: id, to: output)            // the Remove fills are files beside the photo
        try Sidecar.save(settings(from: e, options: options), snapshots: [], for: output)
        let (orig, new) = metadata(original: marks, stack: options.createStack, stackID: UUID().uuidString)
        try Sidecar.saveMetadata(new.isEmpty ? nil : new, for: output)
        return (orig, new)
    }

    // MARK: The dialog's preview

    /// The preview loupe: the area of `photo` centred on `center` (0…1, upright), `size` pixels at
    /// 100 %, before and after, both through the same simple display curve so they compare.
    public static func preview(photo: URL, isRAW: Bool, settings e: EditSettings, options requested: EnhanceOptions,
                               center: CGPoint, size: CGSize, denoiser: EnhanceTileModel? = nil, upscaler: EnhanceTileModel? = nil) throws -> (before: CGImage, after: CGImage) {
        let o = requested.fitted(isRAW: isRAW)
        // with Super Resolution the loupe shows half as many source pixels, doubled
        let srcSize = o.superResolution ? CGSize(width: ceil(size.width / 2), height: ceil(size.height / 2)) : size
        let margin: CGFloat = 32
        if isRAW {
            guard let full = rawSize(photo) else { throw EnhanceError.unsupported("Can't read \(photo.lastPathComponent).") }
            var r = CGRect(x: center.x * full.width - srcSize.width / 2, y: center.y * full.height - srcSize.height / 2, width: srcSize.width, height: srcSize.height)
            r.origin.x = min(max(0, r.minX), max(0, full.width - r.width)); r.origin.y = min(max(0, r.minY), max(0, full.height - r.height))
            let padded = r.insetBy(dx: -margin, dy: -margin).intersection(CGRect(origin: .zero, size: full)).integral
            // the curve's gain comes from this area (close enough for a preview)
            let raw = try decodeRAW(photo, lensProfile: e.lens.profile, shading: e.lens.shading, region: padded)
            let curve = ToneCurve(forLinear: raw.image)
            var img = raw.image
            let beforeImg = img
            if o.denoise { img = try denoise(img, model: try denoiser ?? EnhanceModels.model(.denoise), amount: o.amount, curve: curve) }
            if o.superResolution { img = try superResolve(img, model: try upscaler ?? EnhanceModels.model(.superResolution), curve: curve) }
            let k = o.superResolution ? 2 : 1
            let inner = CGRect(x: (r.minX - padded.minX), y: (r.minY - padded.minY), width: r.width, height: r.height)
            let exposure = Float(pow(2, e.light.exposure))
            let display: (Float) -> Float = { v in
                let x = max(0, v * exposure * curve.gain)
                let t = x / (1 + x) * 1.25                      // a gentle shoulder, like a RAW's default look
                return t <= 0.0031308 ? 12.92 * t : 1.055 * pow(min(t, 1), 1 / 2.4) - 0.055
            }
            let before = cgImage(beforeImg, rect: inner, scale: k, map: display)
            let after = cgImage(img, rect: CGRect(x: inner.minX * CGFloat(k), y: inner.minY * CGFloat(k), width: inner.width * CGFloat(k), height: inner.height * CGFloat(k)), scale: 1, map: display)
            return (before, after)
        }
        let (full, _, _) = try decodeRaster(photo)
        let W = CGFloat(full.width), H = CGFloat(full.height)
        var r = CGRect(x: center.x * W - srcSize.width / 2, y: center.y * H - srcSize.height / 2, width: srcSize.width, height: srcSize.height)
        r.origin.x = min(max(0, r.minX), max(0, W - r.width)); r.origin.y = min(max(0, r.minY), max(0, H - r.height))
        let padded = r.insetBy(dx: -margin, dy: -margin).intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
        let crop = full.cropped(to: padded)
        var img = crop
        if o.superResolution { img = try run(try upscaler ?? EnhanceModels.model(.superResolution), on: crop) }
        let k = o.superResolution ? 2 : 1
        let inner = CGRect(x: r.minX - padded.minX, y: r.minY - padded.minY, width: r.width, height: r.height)
        return (cgImage(crop, rect: inner, scale: k, map: { $0 }),
                cgImage(img, rect: CGRect(x: inner.minX * CGFloat(k), y: inner.minY * CGFloat(k), width: inner.width * CGFloat(k), height: inner.height * CGFloat(k)), scale: 1, map: { $0 }))
    }

    /// Part of a planar picture as an 8-bit sRGB image, each pixel repeated `scale` times.
    static func cgImage(_ img: PlanarImage, rect: CGRect, scale: Int, map: (Float) -> Float) -> CGImage {
        let x0 = Int(rect.minX), y0 = Int(rect.minY)
        let w = max(1, Int(rect.width)) * scale, h = max(1, Int(rect.height)) * scale
        let n = img.width * img.height
        var px = [UInt8](repeating: 255, count: w * h * 4)
        img.data.withUnsafeBufferPointer { d in
            for y in 0..<h { for x in 0..<w {
                let sx = min(img.width - 1, x0 + x / scale), sy = min(img.height - 1, y0 + y / scale)
                let p = sy * img.width + sx
                for c in 0..<3 { px[(y * w + x) * 4 + c] = UInt8(max(0, min(1, map(d[c * n + p]))) * 255 + 0.5) }
            } }
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

extension PlanarImage {
    /// The part of the picture inside `r` (pixels, top-left origin).
    public func cropped(to r: CGRect) -> PlanarImage {
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var out = PlanarImage(width: w, height: h, channels: channels)
        let n = width * height, m = w * h
        data.withUnsafeBufferPointer { d in
            out.data.withUnsafeMutableBufferPointer { o in
                for c in 0..<channels { for y in 0..<h { for x in 0..<w { o[c * m + y * w + x] = d[c * n + (y0 + y) * width + x0 + x] } } }
            }
        }
        return out
    }
}
